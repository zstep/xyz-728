// Shared pieces of the lightweight Pengbao shell: the model sheet, the message
// bubble, the edge-pulled drawer and its identity footer.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../pengbao/pengbao_service.dart';
import '../chat/model_sheet.dart' show ModelCardGrid, shortModelName;
import '../chat/render/markdown_body.dart';
import '../chat/widgets/message_actions.dart';
import '../chat/widgets/user_bubble.dart';
import '../common/app_dialog.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

/// Model picker for the cloud and Bot conversations.
Future<String?> showPengbaoModelSheet(BuildContext context, List<PengbaoModel> models, String? selected) =>
    showAppSheet<String>(
      context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const SheetTitleBar('选择模型'),
              if (models.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('当前账号没有可用的文本模型', textAlign: TextAlign.center),
                )
              else ...[
                const SheetSectionLabel('鹏宝 AI'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: SheetTitleBar.inset),
                  child: ModelCardGrid<PengbaoModel>(
                    entries: [
                      for (final model in models)
                        (
                          value: model,
                          key: ValueKey(model.id),
                          name: shortModelName(model.name.isEmpty ? model.id : model.name),
                          description: model.id == model.name ? null : model.id,
                        ),
                    ],
                    selected: selected == null ? null : ValueKey(selected),
                    onPick: (model) => Navigator.pop(sheet, model.id),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

String pengbaoModelLabel(List<PengbaoModel> models, String? id) {
  if (id == null) return '';
  final model = models.where((m) => m.id == id).firstOrNull;
  if (model == null) return '';
  return shortModelName(model.name.isEmpty ? model.id : model.name);
}

/// One message of a cloud or Bot thread.
Widget pengbaoMessageBubble(
  BuildContext context,
  CloudJson message, {
  bool streaming = false,
  VoidCallback? onReadAloud,
}) {
  final content = message['content'];
  final text = content is List
      ? content.whereType<Map>().map((part) => part['text'] ?? '').join('\n')
      : content as String? ?? '';
  final files = messageFiles(message);
  return Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final file in files)
          Text('📎 ${file["name"] ?? file["id"] ?? "附件"}', maxLines: 2, overflow: TextOverflow.ellipsis),
        if (message['role'] == 'user')
          UserBubble(text: text)
        else if (text.isNotEmpty) ...[
          MarkdownBody(text: text, streaming: streaming, replyTypography: true),
          ReplyActionRow(
            text: () => text,
            onReadAloud: onReadAloud == null ? null : () => onReadAloud(),
          ),
        ],
      ],
    ),
  );
}

/// A drawer pulled from a screen edge over the tab it belongs to.
class PengbaoDrawer extends StatelessWidget {
  const PengbaoDrawer({
    super.key,
    required this.open,
    required this.onClose,
    required this.child,
    this.right = false,
    this.width,
    this.drawerKey,
  });

  final bool open;
  final VoidCallback onClose;
  final Widget child;
  final bool right;
  final double? width;
  final Key? drawerKey;

  @override
  Widget build(BuildContext context) {
    if (!open) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final size = MediaQuery.sizeOf(context);
    final w = width ?? (size.width * 0.84).clamp(280.0, 360.0);
    final left = right ? size.width - w : 0.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          onTap: onClose,
          behavior: HitTestBehavior.opaque,
          child: const ColoredBox(color: Color(0x66000000)),
        ),
        AnimatedPositioned(
          duration: AppMotion.of(context, AppMotion.emphasized),
          curve: AppMotion.glide,
          top: 0,
          bottom: 0,
          width: w,
          left: left,
          child: Material(
            key: drawerKey,
            color: theme.colorScheme.surface,
            elevation: 12,
            borderRadius: BorderRadius.horizontal(
              left: right ? const Radius.circular(0) : const Radius.circular(22),
              right: right ? const Radius.circular(22) : const Radius.circular(0),
            ),
            clipBehavior: Clip.antiAlias,
            child: SafeArea(
              left: !right,
              right: right,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragEnd: (details) {
                  final velocity = details.primaryVelocity ?? 0;
                  if (right ? velocity > 180 : velocity < -180) onClose();
                },
                child: child,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// A narrow strip at one screen edge that reacts to a horizontal drag.
class PengbaoEdgeSwipe extends StatefulWidget {
  const PengbaoEdgeSwipe({
    super.key,
    required this.onOpen,
    this.right = false,
    this.distance = 28,
    this.threshold = 36,
  });

  final VoidCallback onOpen;
  final bool right;
  final double distance;
  final double threshold;

  @override
  State<PengbaoEdgeSwipe> createState() => _PengbaoEdgeSwipeState();
}

class _PengbaoEdgeSwipeState extends State<PengbaoEdgeSwipe> {
  double _dx = 0;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 0,
      bottom: 0,
      width: widget.distance,
      left: widget.right ? null : 0,
      right: widget.right ? 0 : null,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: (_) => _dx = 0,
        onHorizontalDragUpdate: (details) => _dx += details.primaryDelta ?? 0,
        onHorizontalDragEnd: (details) {
          final velocity = details.primaryVelocity ?? 0;
          final farEnough = widget.right ? _dx <= -widget.threshold : _dx >= widget.threshold;
          final flung = widget.right ? velocity < -120 : velocity > 120;
          _dx = 0;
          if (farEnough || flung) widget.onOpen();
        },
        onHorizontalDragCancel: () => _dx = 0,
      ),
    );
  }
}

/// The footer at the bottom of both left drawers: who is talking, and the two
/// ways out (全部功能 and 设置).
class PengbaoDrawerFooter extends StatelessWidget {
  const PengbaoDrawerFooter({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.online,
    required this.onAllFeatures,
    required this.onSettings,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool online;
  final VoidCallback onAllFeatures;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.textTertiary.withValues(alpha: 0.16))),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: theme.colorScheme.primaryContainer,
              child: Icon(icon, size: 19, color: theme.colorScheme.onPrimaryContainer),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
                  Row(
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: online ? Colors.green : colors.textTertiary,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              key: const ValueKey('pengbao-all-features'),
              tooltip: '全部功能',
              onPressed: onAllFeatures,
              icon: const Icon(AppIcons.allFeatures, size: 21),
            ),
            IconButton(
              key: const ValueKey('pengbao-settings'),
              tooltip: '设置',
              onPressed: onSettings,
              icon: const Icon(AppIcons.settings, size: 21),
            ),
          ],
        ),
      ),
    );
  }
}

/// A quiet row in a shell drawer.
class PengbaoSideRow extends StatelessWidget {
  const PengbaoSideRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.selected = false,
    this.muted = false,
    this.leading,
    this.trailing,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool selected;
  final bool muted;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final fg = muted ? colors.textTertiary : theme.colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: Material(
        color: selected ? theme.colorScheme.primary.withValues(alpha: 0.14) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(
              children: [
                leading ??
                    SizedBox(
                      width: 34,
                      height: 34,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: theme.colorScheme.onSurface.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(icon, size: 18, color: fg),
                      ),
                    ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: fg,
                          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                      if (subtitle != null && subtitle!.isNotEmpty)
                        Text(
                          subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                        ),
                    ],
                  ),
                ),
                trailing ?? Icon(AppIcons.disclosure, size: 16, color: colors.textTertiary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

void showPengbaoBrief(BuildContext context, String text) {
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));
}

/// A small confirmation dialog for leaving unsent work.
Future<bool> confirmPengbao(BuildContext context, String title) async =>
    await showAppDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('确认')),
        ],
      ),
    ) ??
    false;

/// A counter/approval held by the shell; the actions are supplied by whoever
/// feeds real approvals (desktop Host in the next stage).
class PengbaoApproval {
  const PengbaoApproval({
    required this.id,
    required this.title,
    required this.detail,
    this.onDecide,
  });

  final String id;
  final String title;
  final String detail;
  final Future<void> Function(bool allow)? onDecide;
}

class PengbaoApprovals extends ChangeNotifier {
  final _items = <PengbaoApproval>[];
  List<PengbaoApproval> get items => List.unmodifiable(_items);

  void add(PengbaoApproval item) {
    _items.removeWhere((old) => old.id == item.id);
    _items.add(item);
    notifyListeners();
  }

  void remove(String id) {
    final before = _items.length;
    _items.removeWhere((item) => item.id == id);
    if (_items.length != before) notifyListeners();
  }

  Future<void> decide(String id, bool allow) async {
    final item = _items.where((item) => item.id == id).firstOrNull;
    if (item == null) return;
    await item.onDecide?.call(allow);
    remove(id);
  }

  @override
  void dispose() {
    _items.clear();
    super.dispose();
  }
}

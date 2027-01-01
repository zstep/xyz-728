// Shared pieces of the lightweight Pengbao shell: the model sheet, the message
// bubble, the edge-pulled drawer and its identity footer.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../pengbao/pengbao_service.dart';
import '../chat/model_sheet.dart' show ModelCardGrid, shortModelName;
import '../chat/render/markdown_body.dart';
import '../chat/widgets/attachments.dart' show FileCard;
import '../chat/widgets/message_actions.dart';
import '../chat/widgets/user_bubble.dart';
import '../common/app_dialog.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_file_preview.dart';

export 'pengbao_feedback.dart' show showPengbaoBrief;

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

/// One message of a cloud, Bot or computer thread.
Widget pengbaoMessageBubble(
  BuildContext context,
  CloudJson message, {
  bool streaming = false,
  VoidCallback? onReadAloud,
  PengbaoMessageRemote? remote,
}) {
  final content = message['content'];
  final text = content is List
      ? content.whereType<Map>().map((part) => part['text'] ?? '').join('\n')
      : content as String? ?? '';
  final files = pengbaoMessageAttachments(message);
  final isUser = message['role'] == 'user';
  return Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (files.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Align(
              alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
              child: Wrap(
                alignment: isUser ? WrapAlignment.end : WrapAlignment.start,
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < files.length; i++)
                    FileCard(
                      key: ValueKey('pengbao-attachment-$i-${pengbaoAttachmentName(files[i], index: i + 1)}'),
                      name: pengbaoAttachmentName(files[i], index: i + 1),
                      bytes: pengbaoAttachmentSize(files[i]),
                      tinted: isUser,
                      onTap: () => unawaited(openPengbaoAttachment(context, files[i], remote)),
                    ),
                ],
              ),
            ),
          ),
        if (isUser)
          UserBubble(text: text)
        else if (text.isNotEmpty) ...[
          MarkdownBody(
            text: text,
            streaming: streaming,
            replyTypography: true,
            onLinkTap: (context, url, _) =>
                handlePengbaoMessageLink(context, url, attachments: files, remote: remote),
            imageBuilder: (context, url, width, height) =>
                pengbaoMessageImageBuilder(context, url, width, height, attachments: files, remote: remote),
          ),
          ReplyActionRow(
            text: () => text,
            onReadAloud: onReadAloud == null ? null : () => onReadAloud(),
          ),
        ],
      ],
    ),
  );
}

/// Drives a [PengbaoDrawer]: open/close animation plus finger-following drag
/// progress from [PengbaoContentSwipe].
class PengbaoDrawerController extends ChangeNotifier {
  PengbaoDrawerController({this.right = false});

  final bool right;
  double progress = 0;
  bool dragging = false;
  bool _open = false;

  bool get isOpen => _open;
  bool get visible => _open || dragging;

  void open() {
    if (_open && !dragging) return;
    _open = true;
    dragging = false;
    notifyListeners();
  }

  void close() {
    if (!_open && !dragging) return;
    _open = false;
    dragging = false;
    progress = 0;
    notifyListeners();
  }

  void beginDrag() {
    if (dragging) return;
    dragging = true;
    progress = 0;
    notifyListeners();
  }

  void dragTo(double value) {
    final next = value.clamp(0.0, 1.0);
    if (next == progress && dragging) return;
    dragging = true;
    progress = next;
    notifyListeners();
  }

  void endDrag(double velocity, {double threshold = 0.32}) {
    if (!dragging) return;
    final flung = velocity.abs() > 260;
    _open = flung ? (right ? velocity < 0 : velocity > 0) : progress >= threshold;
    dragging = false;
    notifyListeners();
  }

  void cancelDrag() {
    if (!dragging) return;
    dragging = false;
    _open = progress >= 0.5;
    notifyListeners();
  }
}

/// A drawer over the tab it belongs to, animated from a [PengbaoDrawerController]
/// so content swipes move it with the finger.
class PengbaoDrawer extends StatefulWidget {
  const PengbaoDrawer({
    super.key,
    required this.controller,
    required this.onClose,
    required this.child,
    this.width,
    this.drawerKey,
  });

  final PengbaoDrawerController controller;
  final VoidCallback onClose;
  final Widget child;
  final double? width;
  final Key? drawerKey;

  @override
  State<PengbaoDrawer> createState() => _PengbaoDrawerState();
}

class _PengbaoDrawerState extends State<PengbaoDrawer> with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(vsync: this);
  bool _wasDragging = false;
  double _target = 0;

  bool get _right => widget.controller.right;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onController);
  }

  @override
  void didUpdateWidget(PengbaoDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onController);
      widget.controller.addListener(_onController);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onController);
    _anim.dispose();
    super.dispose();
  }

  void _onController() {
    final c = widget.controller;
    if (c.dragging) {
      _wasDragging = true;
      if (_anim.isAnimating) _anim.stop();
      _anim.value = c.progress;
      if (mounted) setState(() {});
      return;
    }
    final next = c.isOpen ? 1.0 : 0.0;
    if (_wasDragging || next != _target) {
      _wasDragging = false;
      _target = next;
      if (_anim.value != next) {
        _anim.animateTo(
          next,
          duration: AppMotion.of(context, AppMotion.emphasized),
          curve: AppMotion.glide,
        );
      }
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _anim,
      builder: (context, _) {
        final progress = widget.controller.dragging ? widget.controller.progress : _anim.value;
        if (progress <= 0 && !widget.controller.dragging && _anim.value <= 0) {
          return const SizedBox.shrink();
        }
        final theme = Theme.of(context);
        final size = MediaQuery.sizeOf(context);
        final w = widget.width ?? (size.width * 0.84).clamp(280.0, 360.0);
        final left = _right ? size.width - w * progress : -w + w * progress;
        return Stack(
          fit: StackFit.expand,
          children: [
            GestureDetector(
              onTap: widget.onClose,
              behavior: HitTestBehavior.opaque,
              child: ColoredBox(color: Color.fromARGB((0x66 * progress).round(), 0, 0, 0)),
            ),
            Positioned(
              top: 0,
              bottom: 0,
              width: w,
              left: left,
              child: Material(
                key: widget.drawerKey,
                color: theme.colorScheme.surface,
                elevation: 12,
                borderRadius: BorderRadius.horizontal(
                  left: _right ? const Radius.circular(0) : const Radius.circular(22),
                  right: _right ? const Radius.circular(22) : const Radius.circular(0),
                ),
                clipBehavior: Clip.antiAlias,
                child: SafeArea(
                  left: !_right,
                  right: _right,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragEnd: (details) {
                      final velocity = details.primaryVelocity ?? 0;
                      if (_right ? velocity > 180 : velocity < -180) widget.onClose();
                    },
                    child: widget.child,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Full-content horizontal swipe: finger right pulls the left drawer, finger
/// left pulls the right drawer. Vertical lists win the gesture arena for
/// vertical movement, so scrolling is unaffected.
class PengbaoContentSwipe extends StatefulWidget {
  const PengbaoContentSwipe({
    super.key,
    required this.child,
    required this.left,
    this.right,
    this.enabled = true,
  });

  final Widget child;
  final PengbaoDrawerController left;
  final PengbaoDrawerController? right;
  final bool enabled;

  @override
  State<PengbaoContentSwipe> createState() => _PengbaoContentSwipeState();
}

class _PengbaoContentSwipeState extends State<PengbaoContentSwipe> {
  double _dx = 0;
  int _direction = 0;
  PengbaoDrawerController? _target;

  void _reset() {
    _dx = 0;
    _direction = 0;
    _target = null;
  }

  void _start(DragStartDetails details) {
    _reset();
  }

  void _update(DragUpdateDetails details) {
    _dx += details.primaryDelta ?? 0;
    if (_direction == 0) {
      if (_dx.abs() < 12) return;
      final next = _dx > 0 ? 1 : -1;
      final target = next > 0 ? widget.left : widget.right;
      if (target == null || target.isOpen) {
        _reset();
        return;
      }
      _direction = next;
      _target = target;
      target.beginDrag();
    }
    final target = _target;
    if (target == null) return;
    final width = MediaQuery.sizeOf(context).width;
    final span = (width * 0.82).clamp(180.0, 420.0);
    target.dragTo(_dx.abs() / span);
  }

  void _end(DragEndDetails details) {
    final target = _target;
    if (target != null && _direction != 0) {
      target.endDrag(details.primaryVelocity ?? 0);
    }
    _reset();
  }

  void _cancel() {
    _target?.cancelDrag();
    _reset();
  }

  @override
  Widget build(BuildContext context) {
    // Keep the same wrapper when disabled: swapping between the bare child and
    // a GestureDetector would unmount the conversation list (and reset its
    // scroll position) whenever a drawer toggles before a rebuild.
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: widget.enabled ? _start : null,
      onHorizontalDragUpdate: widget.enabled ? _update : null,
      onHorizontalDragEnd: widget.enabled ? _end : null,
      onHorizontalDragCancel: widget.enabled ? _cancel : null,
      child: widget.child,
    );
  }
}

/// Whether full-content swipe gestures apply: narrow portrait phones only, so
/// landscape and wide/desktop layouts keep their existing controls.
bool pengbaoContentSwipeEnabled(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width <= 640 && size.height >= size.width;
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

/// A quiet, non-blocking status line above the composer while a turn runs.
class PengbaoGeneratingHint extends StatelessWidget {
  const PengbaoGeneratingHint({super.key, this.remote = false});

  final bool remote;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(shape: BoxShape.circle, color: theme.colorScheme.primary),
          ),
          const SizedBox(width: 6),
          Text(
            remote ? '电脑正在生成…' : '正在生成…',
            key: const ValueKey('pengbao-generating-hint'),
            style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
          ),
        ],
      ),
    );
  }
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


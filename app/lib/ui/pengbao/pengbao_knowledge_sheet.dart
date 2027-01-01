// Scoped knowledge and memory sheet: personal / project / team library items
// with their management permission plus Bot memory scopes. Local-only phone
// originals stay on the phone and are never shown as shareable.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../pengbao/pengbao_bot_host.dart';
import '../../pengbao/pengbao_service.dart';
import '../../pengbao/pengbao_work.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_library_actions.dart';
import 'pengbao_library_preview.dart';

Future<void> showPengbaoKnowledgeSheet(
  BuildContext context, {
  required PengbaoCloud cloud,
  required PengbaoBotHost host,
  required ValueChanged<LibraryReference> onAddReference,
  required VoidCallback onOpenMemory,
}) {
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (sheet) => _KnowledgeSheet(
      cloud: cloud,
      host: host,
      onAddReference: onAddReference,
      onOpenMemory: onOpenMemory,
    ),
  );
}

class _KnowledgeSheet extends StatefulWidget {
  const _KnowledgeSheet({
    required this.cloud,
    required this.host,
    required this.onAddReference,
    required this.onOpenMemory,
  });
  final PengbaoCloud cloud;
  final PengbaoBotHost host;
  final ValueChanged<LibraryReference> onAddReference;
  final VoidCallback onOpenMemory;

  @override
  State<_KnowledgeSheet> createState() => _KnowledgeSheetState();
}

class _KnowledgeSheetState extends State<_KnowledgeSheet> {
  bool _loading = true;
  String? _problem;
  final Map<KnowledgeScope, List<({LibraryItem item, bool localOnly})>> _items = {
    for (final scope in KnowledgeScope.values) scope: [],
  };

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _problem = null;
    });
    try {
      final results = await Future.wait([
        widget.cloud.fetchLibrary(section: LibrarySection.mine),
        widget.cloud.fetchLibrary(section: LibrarySection.team),
      ]);
      if (!mounted) return;
      final seen = <String>{};
      final buckets = <KnowledgeScope, List<({LibraryItem item, bool localOnly})>>{
        for (final scope in KnowledgeScope.values) scope: [],
      };
      for (final list in results) {
        for (final item in list) {
          if (item.isSet || item.local) continue;
          final key = '${item.key}:${item.spaceId}';
          if (!seen.add(key)) continue;
          final kind = item.spaceKind.toLowerCase();
          final scope = (kind.contains('project') || (item.metadata['project_id'] is String && (item.metadata['project_id'] as String).isNotEmpty))
              ? KnowledgeScope.project
              : kind.contains('team')
              ? KnowledgeScope.team
              : KnowledgeScope.personal;
          buckets[scope]!.add((item: item, localOnly: false));
        }
      }
      final local = [
        ...widget.cloud.localItems(section: LibrarySection.mine),
        ...widget.cloud.localItems(section: LibrarySection.team),
      ];
      for (final item in local) {
        if (item.isSet) continue;
        final key = 'local:${item.id}';
        if (!seen.add(key)) continue;
        buckets[KnowledgeScope.personal]!.add((item: item, localOnly: true));
      }
      setState(() {
        _items
          ..clear()
          ..addAll(buckets);
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _problem = libraryError(error);
        _loading = false;
      });
    }
  }

  Future<void> _manage(LibraryItem item) async {
    await libraryActions(
      context,
      widget.cloud,
      item,
      add: widget.onAddReference,
      openChat: (_) {},
    );
    if (mounted) unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final bot = widget.host.activeBot;
    final room = widget.host.activeRoom;
    final memoryTarget = room != null
        ? '群聊「${room.name.isEmpty ? '群聊' : room.name}」'
        : (bot != null ? 'Bot「${bot.name.isEmpty ? 'Bot' : bot.name}」' : '当前 Bot');
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.84,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetTitleBar('资料与记忆'),
            if (_loading) const Expanded(child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
            if (!_loading)
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.only(bottom: 24),
                  children: [
                    if (_problem != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                        child: Row(
                          children: [
                            Expanded(child: Text(_problem!, style: TextStyle(color: colors.danger))),
                            TextButton(onPressed: _load, child: const Text('重试')),
                          ],
                        ),
                      ),
                    for (final scope in const [KnowledgeScope.personal, KnowledgeScope.project, KnowledgeScope.team]) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 12, 20, 2),
                        child: Row(
                          children: [
                            Text('${scope.label}资料', style: theme.textTheme.titleSmall),
                            const SizedBox(width: 8),
                            Text('${_items[scope]!.length} 项', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                        child: Text(scope.rule, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                      ),
                      if (_items[scope]!.isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 2, 20, 4),
                          child: Text('暂无可查看资料', style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
                        ),
                      for (final row in _items[scope]!.take(20))
                        ListTile(
                          key: ValueKey('knowledge-row-${row.item.key}'),
                          dense: true,
                          leading: Icon(
                            row.localOnly ? AppIcons.phoneStorage : AppIcons.article,
                            size: 18,
                          ),
                          title: Text(row.item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            [
                              scope.label,
                              row.localOnly ? '仅本机 · 不上云' : (row.item.manageable ? '可管理' : '仅可引用'),
                              row.localOnly ? '不随 Bot 发布' : (row.item.spaceName.isEmpty ? '资料库' : row.item.spaceName),
                            ].join(' · '),
                            style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                          ),
                          trailing: row.localOnly ? const Icon(AppIcons.lock, size: 15) : const Icon(AppIcons.disclosure, size: 15),
                          onTap: () => unawaited(_manage(row.item)),
                        ),
                    ],
                    const Divider(height: 24),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 2),
                      child: Text('Bot 记忆', style: theme.textTheme.titleSmall),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                      child: Text(
                        '${KnowledgeScope.bot.rule}；群聊协作共享项目范围，私人记忆不跨 Bot 共享。个人记忆、数据源权限与本机路径不继承到团队或市场模板。',
                        style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                      ),
                    ),
                    ListTile(
                      key: const ValueKey('knowledge-open-memory'),
                      leading: const Icon(AppIcons.skill, size: 18),
                      title: Text(memoryTarget),
                      subtitle: Text(
                        widget.host.ready
                            ? '桌面在线 · 可查看、编辑与删除记忆条目'
                            : '桌面离线 · 仅可查看已缓存记忆',
                        style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                      ),
                      trailing: const Icon(AppIcons.disclosure, size: 15),
                      onTap: () {
                        Navigator.pop(context);
                        widget.onOpenMemory();
                      },
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

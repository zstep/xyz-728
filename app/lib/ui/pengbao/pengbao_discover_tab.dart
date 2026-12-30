// 资料库: the unified resource library aligned with Desktop and the Pengbao
// platform knowledge contract. Cached rows render immediately; the server
// refreshes them in the background and a failed refresh keeps the cached list
// with a notice. Task artifacts sync into the platform knowledge service and
// stay visible while pending or failed.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../pengbao/pengbao_service.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_library_preview.dart';
import 'pengbao_session.dart';
import 'pengbao_widgets.dart' show showPengbaoBrief;

class PengbaoDiscoverTab extends StatefulWidget {
  const PengbaoDiscoverTab({super.key});

  @override
  State<PengbaoDiscoverTab> createState() => PengbaoDiscoverTabState();
}

class PengbaoDiscoverTabState extends State<PengbaoDiscoverTab> {
  bool _inited = false;
  late PengbaoCloud _cloud;
  LibrarySection _section = LibrarySection.recent;
  List<LibraryItem> _items = const [];
  List<LibrarySpace> _spaces = const [];
  List<TaskArtifact> _queue = const [];
  bool _loading = false;
  bool _denied = false;
  String? _notice;
  String _type = '';
  final _search = TextEditingController();
  int _refreshSeq = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_inited) return;
    final session = PengbaoSession.of(context);
    if (session == null) return;
    _inited = true;
    _cloud = session.cloud;
    final cached = _cloud.cachedLibrary();
    if (cached != null) _items = cached;
    _spaces = _cloud.cachedSpaces() ?? const [];
    _queue = _cloud.taskArtifacts();
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// Re-reads the library, syncing queued task artifacts first when possible.
  Future<void> refresh() => _refresh();

  Future<void> _refresh() async {
    final seq = ++_refreshSeq;
    if (mounted) {
      setState(() {
        _loading = true;
        _notice = null;
      });
    }
    try {
      try {
        await _cloud.syncTaskArtifacts();
      } on PengbaoFailure catch (error) {
        if (error.statusCode == 401) rethrow;
      } on Object {
        // Queued artifacts stay pending; the library list still refreshes.
      }
      final items = await _cloud.fetchLibrary();
      if (!mounted || seq != _refreshSeq) return;
      setState(() {
        _items = items;
        _spaces = _cloud.cachedSpaces() ?? _spaces;
        _queue = _cloud.taskArtifacts();
        _loading = false;
        _notice = null;
        _denied = false;
      });
    } catch (error) {
      if (!mounted || seq != _refreshSeq) return;
      final failure = error is PengbaoFailure ? error : null;
      final hasContent = _items.isNotEmpty || _queue.isNotEmpty;
      setState(() {
        _loading = false;
        _queue = _cloud.taskArtifacts();
        if (failure?.statusCode == 403) {
          _denied = !hasContent;
          _notice = hasContent ? '没有权限刷新资料库，已显示缓存内容' : '没有权限访问资料库，请确认当前账号权限';
        } else if (failure?.statusCode == 401) {
          _notice = '登录已失效，请重新登录后重试';
        } else {
          _notice = hasContent ? '刷新失败，已显示缓存内容' : '暂时无法加载资料库，请检查网络后重试';
        }
      });
    }
  }

  Future<void> _syncPending() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      await _cloud.syncTaskArtifacts();
    } on PengbaoFailure catch (error) {
      if (mounted) setState(() => _notice = error.message);
    } on Object {
      // Keep the queue; the refresh below reports the failure state.
    }
    if (!mounted) return;
    await _refresh();
  }

  Future<void> _openPreview(LibraryItem item) async {
    final pendingBefore = _queue.where((artifact) => artifact.status != TaskArtifactStatus.synced).length;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => PengbaoLibraryPreviewPage(cloud: _cloud, item: item)),
    );
    if (!mounted) return;
    final queue = _cloud.taskArtifacts();
    final pendingAfter = queue.where((artifact) => artifact.status != TaskArtifactStatus.synced).length;
    setState(() => _queue = queue);
    if (pendingAfter < pendingBefore) unawaited(_refresh());
  }

  Future<void> _showTypeSheet() async {
    final options = libraryTypeOptions(_items);
    final picked = await showAppSheet<String>(
      context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 12),
          children: [
            const SheetTitleBar('资料类型'),
            ListTile(
              key: const ValueKey('library-type-option-all'),
              title: const Text('全部类型'),
              trailing: _type.isEmpty ? const Icon(AppIcons.selected, size: 18) : null,
              onTap: () => Navigator.pop(sheet, ''),
            ),
            for (final option in options)
              ListTile(
                key: ValueKey('library-type-option-${option.key}'),
                title: Text(option.label),
                trailing: _type == option.key ? const Icon(AppIcons.selected, size: 18) : null,
                onTap: () => Navigator.pop(sheet, option.key),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _type = picked);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(theme, colors),
          _toolbar(theme, colors),
          _tabs(theme, colors),
          if (_notice case final notice?)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      notice,
                      key: const ValueKey('library-notice'),
                      style: theme.textTheme.labelSmall?.copyWith(color: colors.warning),
                    ),
                  ),
                  if (!_loading)
                    TextButton(
                      key: const ValueKey('library-notice-retry'),
                      onPressed: _refresh,
                      child: const Text('重试'),
                    ),
                ],
              ),
            ),
          Expanded(child: _body(context, theme, colors)),
        ],
      ),
    );
  }

  Widget _header(ThemeData theme, DshColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '资料库',
              style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else
            IconButton(
              key: const ValueKey('library-refresh'),
              tooltip: '刷新',
              onPressed: _refresh,
              icon: const Icon(AppIcons.refresh, size: 21),
            ),
        ],
      ),
    );
  }

  Widget _toolbar(ThemeData theme, DshColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('library-search-field'),
              controller: _search,
              onChanged: (_) => setState(() {}),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(AppIcons.search, size: 18),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空搜索',
                        onPressed: () => setState(_search.clear),
                        icon: const Icon(AppIcons.close, size: 16),
                      ),
                hintText: '搜索资料、任务产物…',
                filled: true,
                fillColor: theme.colorScheme.onSurface.withValues(alpha: 0.05),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
              style: theme.textTheme.bodyMedium,
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            key: const ValueKey('library-type-filter'),
            borderRadius: BorderRadius.circular(14),
            onTap: _showTypeSheet,
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    libraryTypeLabel(_type),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: _type.isEmpty ? colors.textTertiary : theme.colorScheme.primary,
                      fontWeight: _type.isEmpty ? FontWeight.w400 : FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(AppIcons.expand, size: 14, color: colors.textTertiary),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabs(ThemeData theme, DshColors colors) {
    const sections = [
      (LibrarySection.recent, '最近'),
      (LibrarySection.tasks, '来自任务'),
      (LibrarySection.mine, '我的资料'),
      (LibrarySection.team, '团队资料'),
      (LibrarySection.connect, '连接更多'),
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      child: Row(
        children: [
          for (final (value, label) in sections)
            Padding(
              padding: const EdgeInsets.only(right: 20),
              child: InkWell(
                key: ValueKey('library-tab-${value.name}'),
                borderRadius: BorderRadius.circular(10),
                onTap: () => setState(() => _section = value),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: _section == value ? theme.colorScheme.primary : colors.textTertiary,
                          fontWeight: _section == value ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Container(
                        width: 4,
                        height: 4,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _section == value ? theme.colorScheme.primary : Colors.transparent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, ThemeData theme, DshColors colors) {
    if (_section == LibrarySection.connect) return _connectBody(context, theme, colors);
    if (_loading && _items.isEmpty && _queue.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_denied && _items.isEmpty) {
      return _stateView(
        context,
        theme,
        colors,
        icon: AppIcons.lock,
        title: '没有访问权限',
        subtitle: '当前账号无法访问该资料，请联系空间所有者授权。',
        action: FilledButton(onPressed: _refresh, child: const Text('重试')),
      );
    }
    if (_notice != null && _items.isEmpty && _queue.isEmpty) {
      return _stateView(
        context,
        theme,
        colors,
        icon: AppIcons.warning,
        title: '加载失败',
        subtitle: _notice!,
        action: FilledButton(key: const ValueKey('library-retry'), onPressed: _refresh, child: const Text('重试')),
      );
    }
    final visible = filterLibraryItems(_items, section: _section, query: _search.text, type: _type);
    if (visible.isEmpty) {
      final searching = _search.text.trim().isNotEmpty || _type.isNotEmpty;
      final (title, subtitle) = searching
          ? ('当前筛选下没有资料', '试试更换关键词，或切换类型筛选与其他分类')
          : switch (_section) {
              LibrarySection.tasks => ('暂无任务产物', '在对话或任务中生成的图片、网页、HTML 报表、PDF 和文件会自动同步到这里。'),
              LibrarySection.mine => ('暂无资料', '个人知识空间中的文档、笔记与任务产物会显示在这里。'),
              LibrarySection.team => ('暂无资料', '团队或项目知识空间中向你开放的资料会显示在这里。'),
              _ => ('暂无资料', '上传文件、新建文档或让任务生成内容，都会出现在资料库中。'),
            };
      return _stateView(
        context,
        theme,
        colors,
        icon: AppIcons.files,
        title: title,
        subtitle: subtitle,
        action: FilledButton(key: const ValueKey('library-retry'), onPressed: _refresh, child: const Text('刷新')),
      );
    }
    final children = <Widget>[];
    if ((_section == LibrarySection.recent || _section == LibrarySection.tasks) && _queue.isNotEmpty) {
      children.add(_syncSummary(theme, colors));
    }
    if (_section == LibrarySection.recent) {
      final groups = groupLibraryTasks(visible);
      final singles = [for (final item in visible) if (item.taskId == null) item];
      if (groups.isNotEmpty) {
        children.add(_sectionLabel(theme, colors, '最近任务'));
        children.addAll([for (final group in groups) _taskGroup(context, group, theme, colors)]);
      }
      if (singles.isNotEmpty) {
        if (groups.isNotEmpty) children.add(_sectionLabel(theme, colors, '全部资料'));
        children.addAll([for (final item in singles) _row(context, item, theme, colors)]);
      }
    } else if (_section == LibrarySection.tasks) {
      children.addAll([for (final group in groupLibraryTasks(visible)) _taskGroup(context, group, theme, colors)]);
    } else {
      children.addAll([for (final item in visible) _row(context, item, theme, colors)]);
    }
    children.add(
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
        child: Text(
          '任务产物自动同步到鹏宝数智统一知识库 · 默认仅自己可见，可在资料详情中授权分享',
          textAlign: TextAlign.center,
          style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary, height: 1.5),
        ),
      ),
    );
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(key: const ValueKey('library-list'), padding: const EdgeInsets.only(bottom: 8), children: children),
    );
  }

  Widget _syncSummary(ThemeData theme, DshColors colors) {
    final synced = _queue.where((artifact) => artifact.status == TaskArtifactStatus.synced && !artifact.sharingDirty).length;
    final failed = _queue.where((artifact) => artifact.status == TaskArtifactStatus.failed).length;
    final pending = _queue
        .where(
          (artifact) =>
              artifact.status == TaskArtifactStatus.pending ||
              artifact.status == TaskArtifactStatus.syncing ||
              artifact.status == TaskArtifactStatus.unsupported ||
              artifact.sharingDirty,
        )
        .length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '$synced 个已同步 · $pending 个待同步 · $failed 个失败',
              key: const ValueKey('library-sync-summary'),
              style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
            ),
          ),
          if (pending > 0 || failed > 0)
            TextButton(
              key: const ValueKey('library-sync-retry'),
              onPressed: _loading ? null : _syncPending,
              child: const Text('立即同步'),
            ),
        ],
      ),
    );
  }

  Widget _sectionLabel(ThemeData theme, DshColors colors, String label) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
    child: Text(label, style: AppType.eyebrow(color: colors.textTertiary)),
  );

  Widget _stateView(
    BuildContext context,
    ThemeData theme,
    DshColors colors, {
    required IconData icon,
    required String title,
    required String subtitle,
    Widget? action,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: colors.textTertiary),
            const SizedBox(height: 12),
            Text(title, textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary, height: 1.5),
            ),
            if (action != null) ...[const SizedBox(height: 16), action],
          ],
        ),
      ),
    );
  }

  Widget _taskGroup(BuildContext context, LibraryTaskGroup group, ThemeData theme, DshColors colors) {
    return Column(
      key: ValueKey('library-task-${group.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(AppIcons.todo, size: 17, color: theme.colorScheme.primary),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      group.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      '${group.items.length} 个产物 · 更新于 ${formatLibraryTime(group.updatedAt)}',
                      style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        for (final item in group.items) _row(context, item, theme, colors, child: true),
      ],
    );
  }

  Widget _row(BuildContext context, LibraryItem item, ThemeData theme, DshColors colors, {bool child = false}) {
    final local = item.local;
    final failed = local && item.localStatus == TaskArtifactStatus.failed;
    final pending = local && item.localStatus != TaskArtifactStatus.synced;
    final status = libraryStatusLabel(item);
    final showStatus = local || (item.status.isNotEmpty && item.status != 'indexed');
    return InkWell(
      key: ValueKey('library-item-${item.id}'),
      onTap: () => unawaited(_openPreview(item)),
      child: Padding(
        padding: EdgeInsets.fromLTRB(child ? 30 : 16, 9, 12, 9),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: child ? 32 : 38,
              height: child ? 32 : 38,
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(child ? 9 : 11),
              ),
              child: Icon(
                libraryKindIcon(libraryTypeKey(item)),
                size: child ? 17 : 20,
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontWeight: child ? FontWeight.w500 : FontWeight.w600,
                          ),
                        ),
                      ),
                      if (showStatus && status.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: (failed ? colors.warning : theme.colorScheme.primary).withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Text(
                            status,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: failed ? colors.warning : theme.colorScheme.primary,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '来源：${librarySourceLabel(item)} · 存储位置：${libraryStorageLabel(item)} · 更新时间：${formatLibraryTime(item.updatedAt)}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary, height: 1.4),
                  ),
                  if (pending) ...[
                    const SizedBox(height: 4),
                    Text(
                      failed
                          ? '同步失败${item.error != null && item.error!.isNotEmpty ? '：${item.error}' : ''}，点击进入可重试'
                          : item.error != null && item.error!.isNotEmpty
                          ? item.error!
                          : '待同步到鹏宝数智统一知识库，稍后自动重试',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(color: failed ? colors.warning : colors.textTertiary),
                    ),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Icon(AppIcons.disclosure, size: 16, color: colors.textTertiary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _connectBody(BuildContext context, ThemeData theme, DshColors colors) {
    void comingSoon() => showPengbaoBrief(context, '外部连接为占位入口，接口契约与授权流程将在后续版本开放');
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        Text('连接更多资料源', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Text(
          '将外部文档与鹏宝数智统一知识库连接，授权后可统一检索与预览。',
          style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary, height: 1.5),
        ),
        const SizedBox(height: 14),
        Card(
          key: const ValueKey('library-connect-tencent'),
          margin: const EdgeInsets.symmetric(vertical: 5),
          child: ListTile(
            leading: Icon(AppIcons.webConsole, color: theme.colorScheme.primary),
            title: const Text('腾讯文档'),
            subtitle: const Text('导入腾讯文档中的在线文档、表格与智能表。'),
            trailing: TextButton(onPressed: comingSoon, child: const Text('连接')),
          ),
        ),
        Card(
          key: const ValueKey('library-connect-feishu'),
          margin: const EdgeInsets.symmetric(vertical: 5),
          child: ListTile(
            leading: Icon(AppIcons.article, color: theme.colorScheme.primary),
            title: const Text('飞书文档'),
            subtitle: const Text('同步飞书云文档与知识库（规划中）。'),
            trailing: Text('即将支持', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
            onTap: comingSoon,
          ),
        ),
        Card(
          key: const ValueKey('library-connect-drive'),
          margin: const EdgeInsets.symmetric(vertical: 5),
          child: ListTile(
            leading: Icon(AppIcons.folder, color: theme.colorScheme.primary),
            title: const Text('企业网盘'),
            subtitle: const Text('连接团队网盘目录（规划中）。'),
            trailing: Text('即将支持', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
            onTap: comingSoon,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          '外部连接为占位入口，接口契约与授权流程将在后续版本开放。语义模型、语音模型等系统模型不会显示在资料库中。',
          style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary, height: 1.5),
        ),
      ],
    );
  }
}

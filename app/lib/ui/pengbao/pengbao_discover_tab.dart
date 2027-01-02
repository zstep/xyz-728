import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';

import '../../pengbao/pengbao_service.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_library_actions.dart';
import 'pengbao_library_picker.dart';
import 'pengbao_library_preview.dart';
import 'pengbao_library_sharing.dart';
import 'pengbao_session.dart';
import 'pengbao_widgets.dart';

const _sections = {
  LibrarySection.recent: '最近',
  LibrarySection.tasks: '来自任务',
  LibrarySection.mine: '我的资料',
  LibrarySection.team: '团队资料',
  LibrarySection.shared: '分享给我',
  LibrarySection.pinned: '已固定',
};

class PengbaoDiscoverTab extends StatefulWidget {
  const PengbaoDiscoverTab({super.key, this.selection, this.add, this.openChat});
  final List<LibraryReference>? selection;
  final ValueChanged<List<LibraryReference>>? add;
  final ValueChanged<String>? openChat;
  @override
  State<PengbaoDiscoverTab> createState() => PengbaoDiscoverTabState();
}

class PengbaoDiscoverTabState extends State<PengbaoDiscoverTab> with WidgetsBindingObserver {
  late final _cloud = PengbaoSession.of(context)!.cloud;
  late final _picked = {for (final ref in widget.selection ?? const <LibraryReference>[]) ref.key: ref};
  final _search = TextEditingController();
  final _collapsed = <String>{};
  LibrarySection _section = LibrarySection.recent;
  LibraryItem? _set;
  List<LibraryItem> _items = [];
  final _cache = <String, List<LibraryItem>>{};
  String _type = '', _source = '';
  String? _notice;
  int _seq = 0;
  bool _searching = false, _loading = false, _visible = false;
  bool get _picker => widget.selection != null;
  String get _sectionKey => _cacheKey(_section, _set);
  String _cacheKey(LibrarySection section, LibraryItem? group) =>
      group == null ? 'section:${section.name}' : 'set:${group.setId.isNotEmpty ? group.setId : group.key}';
  StreamSubscription<List<ConnectivityResult>>? _network;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _network = Connectivity().onConnectivityChanged.listen((_) {
      if (mounted && _visible) unawaited(refresh());
    }, onError: (_) {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible && !_visible) unawaited(refresh());
    _visible = visible;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _visible) unawaited(refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _network?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> refresh({bool reset = false}) async {
    final seq = ++_seq;
    final section = _section;
    final group = _set;
    final key = _cacheKey(section, group);
    final cached = _cache[key];
    setState(() {
      _notice = null;
      if (cached == null && _items.isEmpty) {
        // First visit with nothing to show yet: show local originals at once,
        // and a loading state only while there is no content at all.
        _items = group == null ? _cloud.localItems(section: section) : [];
        _loading = _items.isEmpty;
      } else {
        _loading = false;
      }
    });
    try {
      final items = group == null
          ? await _cloud.fetchLibrary(section: section)
          : await _cloud.setDocuments(group.setId);
      if (!mounted) return;
      _cache[key] = items;
      if (seq != _seq || key != _sectionKey) return;
      setState(() {
        _items = items;
        _notice = null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || seq != _seq || key != _sectionKey) return;
      setState(() {
        _notice = libraryError(error);
        _loading = false;
        if (libraryDenied(error)) {
          _cache.remove(key);
          if (group != null) _set = null;
          _picked.removeWhere((_, ref) => ref.type != 'local');
          _items = group == null ? _cloud.localItems(section: section) : [];
        } else {
          // Keep the last good list; only surface the retry notice.
          _items = _cache[key] ?? _items;
        }
      });
    }
  }

  void _go(LibrarySection section, {LibraryItem? group}) {
    _section = section;
    _set = group;
    _source = _type = '';
    _search.clear();
    _searching = false;
    final key = _sectionKey;
    final cached = _cache[key];
    setState(() {
      _items = cached ?? (group == null ? _cloud.localItems(section: section) : const []);
      _loading = cached == null && _items.isEmpty;
      _notice = null;
    });
    unawaited(refresh());
  }

  void _toggle(LibraryItem item) {
    final ref = LibraryReference.of(_cloud.account, item);
    setState(() {
      if (_picked.remove(ref.key) == null) _picked[ref.key] = ref;
    });
  }

  Future<void> _open(LibraryItem item) async {
    if (item.isSet) {
      if (!_picker) unawaited(_markViewed(item));
      _go(_section, group: item);
      return;
    }
    if (_picker) return _toggle(item);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PengbaoLibraryPreviewPage(cloud: _cloud, item: item),
      ),
    );
    if (mounted) await refresh();
  }

  Future<void> _markViewed(LibraryItem item) async {
    try {
      await _cloud.markViewed(item);
    } catch (_) {
      // Opening the set stays usable even when the recents write is offline.
    }
  }

  Future<void> _menu(LibraryItem item) async {
    await libraryActions(context, _cloud, item, add: (ref) => widget.add!([ref]), openChat: widget.openChat!);
    if (mounted) await refresh();
  }

  Future<void> _pick() async {
    final result = await pickLibrary(context);
    if (mounted && result != null && result.isNotEmpty) widget.add!(result);
  }

  Future<void> _finish() async {
    final refs = _picked.values.toList();
    try {
      if (refs.any((ref) => ref.type.startsWith('pengbao_'))) {
        await _cloud.validateReferences(refs);
      }
      if (mounted) Navigator.pop(context, refs);
    } catch (error) {
      if (!mounted) return;
      showPengbaoBrief(context, libraryError(error));
      if (libraryDenied(error)) {
        _picked.removeWhere((_, ref) => ref.type != 'local');
        await refresh();
      }
    }
  }

  Future<void> _filter({required bool source}) async {
    final options = source
        ? {'': '全部来源', 'web': '网页版产物', 'task': '任务产物', 'device': '仅本机', 'cloud': '数智资料'}
        : {'': '全部类型', for (final option in libraryTypeOptions(_items)) option.key: option.label};
    final value = await showAppSheet<String>(
      context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            SheetTitleBar(source ? '资料来源' : '资料类型'),
            for (final option in options.entries)
              ListTile(
                key: ValueKey(
                  'library-${source ? 'source' : 'type'}-option-${option.key.isEmpty ? 'all' : option.key}',
                ),
                title: Text(option.value),
                trailing: option.key == (source ? _source : _type) ? const Icon(AppIcons.selected) : null,
                onTap: () => Navigator.pop(sheet, option.key),
              ),
          ],
        ),
      ),
    );
    if (value != null && mounted) {
      setState(() {
        if (source) {
          _source = value;
        } else {
          _type = value;
        }
      });
    }
  }

  Future<void> _manageSet(LibraryItem item) async {
    await editLibrarySet(context, _cloud, item: item);
    if (mounted) await refresh();
  }

  Widget _header(BuildContext context) {
    final actions = [
      IconButton(
        tooltip: '搜索与筛选',
        icon: const Icon(AppIcons.search),
        onPressed: () => setState(() {
          _searching = !_searching;
          if (!_searching) {
            _search.clear();
            _source = _type = '';
          }
        }),
      ),
      if (!_picker) ...[
        IconButton(tooltip: '从资料库添加到会话', icon: const Icon(AppIcons.chat), onPressed: _pick),
        IconButton(
          tooltip: '分享与权限',
          icon: const Icon(AppIcons.share),
          onPressed: () async {
            await showLibraryLinks(context, _cloud);
            if (mounted) await refresh();
          },
        ),
      ],
    ];
    final title = _set?.title ?? (_picker ? '从资料库选择' : '资料库');
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        children: [
          if (_set != null)
            IconButton(tooltip: '返回', onPressed: () => _go(_section), icon: const Icon(AppIcons.back))
          else
            const SizedBox(width: 16),
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontSize: 24,
                  height: 1.28,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          ...actions,
          if (_picker)
            IconButton(tooltip: '关闭', icon: const Icon(AppIcons.close), onPressed: () => Navigator.pop(context)),
        ],
      ),
    );
  }

  Widget _tabs(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final tab in _sections.entries)
            Semantics(
              selected: _section == tab.key,
              child: Material(
                color: _section == tab.key ? primary.withValues(alpha: 0.14) : Colors.transparent,
                shape: StadiumBorder(
                  side: _section == tab.key
                      ? BorderSide(color: primary.withValues(alpha: 0.22), width: 0.75)
                      : BorderSide.none,
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: ValueKey('library-tab-${tab.key.name}'),
                  onTap: () => _go(tab.key),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Text(
                      tab.value,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontSize: 13,
                        height: 1.35,
                        color: _section == tab.key ? primary : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _filters() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    child: Column(
      children: [
        TextField(
          key: const ValueKey('library-search-field'),
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: '搜索资料、任务',
            prefixIcon: const Icon(AppIcons.search, size: 18),
            isDense: true,
            suffixIcon: _search.text.isEmpty
                ? null
                : IconButton(icon: const Icon(AppIcons.close), onPressed: () => setState(_search.clear)),
          ),
        ),
        Row(
          children: [
            if (_section == LibrarySection.mine)
              TextButton(
                key: const ValueKey('library-source-filter'),
                onPressed: () => _filter(source: true),
                child: Text(
                  const {'web': '网页版产物', 'task': '任务产物', 'device': '仅本机', 'cloud': '数智资料'}[_source] ?? '全部来源',
                ),
              ),
            Flexible(
              child: TextButton(
                key: const ValueKey('library-type-filter'),
                onPressed: () => _filter(source: false),
                child: Text(libraryTypeLabel(_type), overflow: TextOverflow.ellipsis),
              ),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _row(LibraryItem item) {
    final color = Theme.of(context).colorScheme;
    final kind = libraryTypeKey(item);
    final when = formatLibraryTime(
      _section == LibrarySection.recent ? item.lastViewedAt ?? item.updatedAt : item.updatedAt,
    );
    final selected = _picked.containsKey(LibraryReference.of(_cloud.account, item).key);
    final team = _section == LibrarySection.team;
    final label = item.isSet
        ? '${item.metadata['children_count'] ?? item.metadata['item_count'] ?? 0} 份文档 · ${item.ownerLabel}'
        : team
        ? '${item.ownerLabel} · ${librarySourceLabel(item)}'
        : librarySourceLabel(item);
    final (icon, tint) = switch (kind) {
      'image' => (AppIcons.image, Colors.teal),
      'pdf' => (AppIcons.pdf, Colors.redAccent),
      'webpage' || 'dashboard' => (AppIcons.article, Colors.deepPurpleAccent),
      'spreadsheet' => (AppIcons.spreadsheet, Colors.green),
      'knowledge_set' => (AppIcons.files, Colors.orange),
      _ => (AppIcons.document, color.primary),
    };
    final radius = BorderRadius.circular(AppShape.lg);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: GlassSurface(
        tier: GlassTier.card,
        borderRadius: radius,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey('library-item-${item.id}'),
            customBorder: RoundedRectangleBorder(borderRadius: radius),
            onTap: () => _open(item),
            child: Padding(
              padding: EdgeInsets.fromLTRB(_picker ? 4 : 12, 10, 4, 10),
              child: Row(
                children: [
            if (_picker) Checkbox(value: selected, onChanged: (_) => _toggle(item)),
            Icon(icon, size: 25, color: tint),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '$label · $when',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
                  ),
                ],
              ),
            ),
            if (item.isSet)
              TextButton(
                key: ValueKey('library-set-action-${item.id}'),
                onPressed: _picker ? () => _open(item) : (item.manageable ? () => _manageSet(item) : () => _open(item)),
                child: Text(_picker ? '展开' : visibilityLabel(item)),
              )
            else
              Tooltip(
                message: libraryStorageLabel(item),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Icon(
                    item.local
                        ? AppIcons.phoneStorage
                        : item.web
                        ? AppIcons.webConsole
                        : AppIcons.cloud,
                    size: 18,
                    color: DshColors.of(context).textTertiary,
                  ),
                ),
              ),
            if (!_picker)
              IconButton(tooltip: '${item.title} 的更多操作', icon: const Icon(AppIcons.more), onPressed: () => _menu(item)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _list() {
    final items = filterLibraryItems(_items, section: _section, query: _search.text, type: _type, scoped: true)
        .where(
          (item) => switch (_source) {
            'web' => item.web,
            'task' => item.isTaskArtifact,
            'device' => item.local,
            'cloud' => !item.local && !item.web,
            _ => true,
          },
        )
        .toList();
    final groups = _section == LibrarySection.tasks ? groupLibraryTasks(items) : null;
    return RefreshIndicator(
      onRefresh: refresh,
      child: ListView.builder(
        key: PageStorageKey('library-list-$_sectionKey'),
        physics: const AlwaysScrollableScrollPhysics(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        itemCount: items.isEmpty ? 1 : groups?.length ?? items.length,
        itemBuilder: (_, i) {
          if (items.isEmpty) {
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 56),
              child: Center(
                child: Text(
                  _loading
                      ? '正在加载…'
                      : _search.text.isNotEmpty || _type.isNotEmpty || _source.isNotEmpty
                      ? '没有匹配的资料'
                      : _section == LibrarySection.pinned
                      ? '还没有固定的资料'
                      : '这里还没有资料',
                ),
              ),
            );
          }
          if (groups == null) return _row(items[i]);
          final group = groups[i];
          final folded = _collapsed.contains(group.id);
          return Column(
            children: [
              ListTile(
                dense: true,
                key: ValueKey('library-task-${group.id}'),
                leading: Icon(folded ? AppIcons.disclosure : AppIcons.expand, size: 16),
                title: Text(group.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: Text('${group.items.length}'),
                onTap: () => setState(() {
                  if (!_collapsed.remove(group.id)) _collapsed.add(group.id);
                }),
              ),
              if (!folded)
                for (final item in group.items) _row(item),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: _picker,
      top: !_picker,
      child: Column(
        children: [
          _header(context),
          if (_set == null) _tabs(context),
          if (_searching) _filters(),
          if (_set case final group?)
            Row(
              children: [
                const SizedBox(width: 16),
                Expanded(child: Text('团队资料 · ${visibilityLabel(group)}', maxLines: 1, overflow: TextOverflow.ellipsis)),
                TextButton(
                  onPressed: () => _picker ? _toggle(group) : widget.add!([LibraryReference.of(_cloud.account, group)]),
                  child: Text(_picked.containsKey(LibraryReference.of(_cloud.account, group).key) ? '取消整集' : '引用整集'),
                ),
                if (!_picker) IconButton(icon: const Icon(AppIcons.more), onPressed: () => _menu(group)),
              ],
            )
          else if (_section == LibrarySection.team && !_picker)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () async {
                  await editLibrarySet(context, _cloud);
                  if (mounted) await refresh();
                },
                icon: const Icon(AppIcons.add, size: 16),
                label: const Text('新建知识集'),
              ),
            ),
          if (_loading) const LinearProgressIndicator(minHeight: 1) else const Divider(height: 1),
          if (_notice case final notice?)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      notice,
                      key: const ValueKey('library-notice'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  TextButton(onPressed: refresh, child: const Text('重试')),
                ],
              ),
            ),
          Expanded(child: _list()),
          if (_picker)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: GlassSurface(
                tier: GlassTier.bar,
                borderRadius: BorderRadius.circular(AppShape.lg),
                padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                child: Row(
                  children: [
                    Expanded(child: Text('已选 ${_picked.length} 项')),
                    FilledButton(
                      onPressed: _picked.isEmpty && widget.selection!.isEmpty ? null : _finish,
                      child: Text(_picked.isEmpty ? '清空选择' : '添加到会话'),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

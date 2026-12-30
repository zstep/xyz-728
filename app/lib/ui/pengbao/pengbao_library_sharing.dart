import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../pengbao/pengbao_service.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_library_editor.dart';
import 'pengbao_library_preview.dart';
import 'pengbao_widgets.dart';

String roleLabel(String role) => switch (role) {
  'owner' => '所有者',
  'manage' => '管理',
  'edit' => '编辑',
  _ => '查看',
};

const _states = {'active': '有效', 'disabled': '已禁用', 'expired': '已过期', 'revoked': '已取消'};
const _syncStates = {
  'synced': '已同步',
  'pending': '待同步',
  'revoke_pending': '取消待确认',
  'revoke_failed': '取消失败待重试',
  'orphaned': '源链接缺失',
};
const _eventLabels = {
  'created': '创建分享',
  'updated': '修改权限',
  'access': '打开资料',
  'revoke': '取消分享',
  'revoked': '取消分享',
  'revoke_failed': '取消源链接失败',
  'sync': '外源对账',
  'verify': '校验链接',
  'reconcile': '对账确认',
};
const _copyHosts = {'data.ecombus.net', 'pengbao.ecombus.net', 'link.pengbao.ecombus.net'};

String _id(CloudJson link) => link['link_id'] ?? link['id'];
String _visibilityLabel(CloudJson link) => link['visibility'] == 'public' ? '公开链接' : '非公开链接';
String _scope(CloudJson link) {
  if (link['visibility'] == 'public') return '公开';
  if (link['scope_type'] == 'organization') return '企业内部';
  if (link['scope_type'] == 'project_members') return '项目成员';
  final names = [
    for (final p in link['principals'] is List ? link['principals'] as List : const [])
      if (p is Map) '${p['name'] ?? p['label'] ?? p['id']}',
  ];
  return names.isEmpty ? '指定成员' : names.join('、');
}

String _eventLabel(Object? action) => _eventLabels['$action'] ?? '${action ?? '记录'}';

Future<void> editLibrarySet(BuildContext context, PengbaoCloud cloud, {LibraryItem? item}) async {
  try {
    final data = item == null ? null : await cloud.librarySet(item.setId);
    if (!context.mounted) return;
    await showAppSheet<bool>(
      context,
      isScrollControlled: true,
      builder: (_) => LibraryEditor(cloud: cloud, item: item, initial: data, isSet: true),
    );
  } catch (error) {
    if (context.mounted) showPengbaoBrief(context, libraryError(error));
  }
}

Future<void> showLibraryLinks(BuildContext context, PengbaoCloud cloud, {LibraryItem? item}) async {
  await showAppSheet<void>(context, isScrollControlled: true, heightFactor: .85, builder: (_) => _Links(cloud, item));
}

class _Links extends StatefulWidget {
  const _Links(this.cloud, this.item);
  final PengbaoCloud cloud;
  final LibraryItem? item;
  @override
  State<_Links> createState() => _LinksState();
}

class _LinksState extends State<_Links> {
  List<CloudJson> _links = [];
  bool _busy = false;
  String _query = '', _state = '', _visibility = '', _notice = '';
  PengbaoCloud get cloud => widget.cloud;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _notice = '';
    });
    try {
      final links = await cloud.outgoingLinks();
      if (!mounted) return;
      setState(() => _links = links);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _links = [];
        _notice = libraryError(error);
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit([CloudJson? link]) async {
    final saved = await showAppSheet<bool>(
      context,
      isScrollControlled: true,
      builder: (_) => LibraryEditor(cloud: cloud, item: widget.item, initial: link),
    );
    if (saved == true && mounted) await _load();
  }

  Future<void> _detail(CloudJson row) async {
    try {
      final link = await cloud.linkDetail(_id(row));
      if (!mounted) return;
      final retry = const {'revoke_failed', 'revoke_pending'}.contains(link['sync_state']);
      final revoked = link['state'] == 'revoked';
      final urlAvailable = link['url_available'] == true && link['url'] is String && '${link['url']}'.isNotEmpty;
      final action = await showAppSheet<String>(
        context,
        isScrollControlled: true,
        heightFactor: .85,
        builder: (sheet) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              SheetTitleBar(link['resource_name'] ?? '分享详情'),
              for (final (label, value) in [
                ('状态', _syncStates[link['sync_state']] != null && retry ? '${_states[link['state']] ?? '未知'} · 待确认' : _states[link['state']] ?? '未知'),
                ('可见范围', _visibilityLabel(link)),
                ('授权对象', _scope(link)),
                ('访问权限', roleLabel(link['role'] ?? 'view')),
                ('有效期', link['expires_at'] == null ? '长期有效' : formatLibraryTime(libraryTime(link['expires_at']))),
                ('访问密码', link['has_password'] == true ? '已设置' : '未设置'),
                ('下载原件', link['allow_download'] == true ? '允许' : '不允许'),
                ('分享链接', link['url_masked'] ?? '—'),
                ('分享人', link['owner_name'] ?? link['owner_id'] ?? '—'),
                ('来源', link['source_label'] ?? link['source'] ?? '—'),
                ('创建时间', formatLibraryTime(libraryTime(link['created_at']))),
                ('访问次数', link['access_count'] ?? 0),
                if (link['last_accessed_at'] != null)
                  ('最近访问', formatLibraryTime(libraryTime(link['last_accessed_at']))),
                if (link['sync_state'] != null) ('原站同步', _syncStates[link['sync_state']] ?? '${link['sync_state']}'),
                if (link['revoked_at'] != null) ('取消时间', formatLibraryTime(libraryTime(link['revoked_at']))),
              ])
                ListTile(
                  dense: true,
                  title: Text('$value', textAlign: TextAlign.end, overflow: TextOverflow.ellipsis),
                  leading: Text(label),
                ),
              if (link['events'] is List && (link['events'] as List).isNotEmpty)
                ExpansionTile(
                  key: const ValueKey('share-link-events'),
                  title: const Text('操作记录'),
                  children: [
                    for (final event in (link['events'] as List).whereType<Map>())
                      ListTile(
                        dense: true,
                        title: Text(
                          [
                            _eventLabel(event['action'] ?? event['event']),
                            if ('${event['detail'] ?? ''}'.trim().isNotEmpty) '${event['detail']}',
                          ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          [
                            if ('${event['subject_label'] ?? ''}'.trim().isNotEmpty) '${event['subject_label']}',
                            formatLibraryTime(libraryTime(event['created_at'])),
                          ].join(' · '),
                        ),
                      ),
                  ],
                ),
              if (retry)
                ListTile(
                  key: const ValueKey('share-link-retry'),
                  leading: const Icon(AppIcons.refresh),
                  title: const Text('重试原站取消同步'),
                  onTap: () => Navigator.pop(sheet, 'retry'),
                ),
              if (!revoked && link['state'] == 'active' && urlAvailable)
                ListTile(
                  key: const ValueKey('share-link-copy'),
                  leading: const Icon(AppIcons.copy),
                  title: const Text('复制链接'),
                  onTap: () => Navigator.pop(sheet, 'copy'),
                )
              else if (!revoked && link['state'] == 'active')
                ListTile(
                  leading: const Icon(AppIcons.copy),
                  title: const Text('旧链接无法回显'),
                  subtitle: link['url_available'] == false ? const Text('不会重新签发或轮换原令牌') : null,
                  enabled: false,
                ),
              if (!revoked && !retry && link['can_edit'] == true)
                ListTile(
                  key: const ValueKey('share-link-edit'),
                  leading: const Icon(AppIcons.lock),
                  title: const Text('修改链接权限'),
                  onTap: () => Navigator.pop(sheet, 'edit'),
                ),
              if (!revoked && !retry && link['can_revoke'] == true)
                ListTile(
                  key: const ValueKey('share-link-revoke'),
                  leading: const Icon(AppIcons.stopSharing),
                  title: const Text('取消这条分享'),
                  onTap: () => Navigator.pop(sheet, 'revoke'),
                ),
              if (revoked)
                const ListTile(
                  leading: Icon(AppIcons.lock),
                  title: Text('旧地址已永久失效，需要重新创建并生成新令牌'),
                  enabled: false,
                ),
            ],
          ),
        ),
      );
      if (!mounted || action == null) return;
      if (action == 'edit') {
        await _edit(link);
        return;
      }
      if (action == 'copy') {
        final fresh = await cloud.linkDetail(_id(link));
        if (!mounted) return;
        final url = Uri.tryParse(fresh['url'] ?? '');
        if (fresh['state'] != 'active' ||
            url == null ||
            url.scheme != 'https' ||
            url.userInfo.isNotEmpty ||
            url.hasPort ||
            !_copyHosts.contains(url.host.toLowerCase())) {
          throw const PengbaoFailure('链接已失效或无法复制');
        }
        await Clipboard.setData(ClipboardData(text: url.toString()));
        if (mounted) showPengbaoBrief(context, '已复制分享链接');
        return;
      }
      if (action == 'revoke') {
        final others = _links
            .where((l) => _id(l) != _id(link) && l['state'] == 'active' && libraryLinkMatchesItem(l, widget.item ?? _linkAsItem(link)))
            .length;
        if (!await confirmPengbao(
              context,
              '取消「${link['resource_name']}」面向${_scope(link)}的这条链接？'
              '${others > 0 ? '这份资料另有 $others 条生效中的链接。' : ''}原件、其他链接和独立授权将保留。',
            ) ||
            !mounted) {
          return;
        }
      }
      final result = await cloud.revokeLinkResult(_id(link), retry: action == 'retry');
      if (!mounted) return;
      final complete = result['revoked'] == true;
      showPengbaoBrief(
        context,
        complete
            ? (action == 'retry' ? '已确认原站取消并完成同步' : '已取消这条分享')
            : '网关已阻止访问，原站尚未确认取消，可稍后重试',
      );
      await _load();
    } catch (error) {
      if (mounted) showPengbaoBrief(context, libraryError(error));
    }
  }

  LibraryItem _linkAsItem(CloudJson link) => LibraryItem.fromJson({
    'id': link['item_id'] ?? link['resource_id'] ?? link['space_id'] ?? _id(link),
    'item_id': link['item_id'],
    'resource_id': link['resource_id'],
    'space_id': link['space_id'],
    'resource_type': link['resource_type'] ?? '',
    'title': link['resource_name'] ?? '分享资料',
    'updated_at': link['updated_at'] ?? link['created_at'],
  });

  @override
  Widget build(BuildContext context) {
    final colors = DshColors.of(context);
    final links = _links.where((l) {
      final item = widget.item;
      if (item != null && !libraryLinkMatchesItem(l, item)) return false;
      if (_visibility.isNotEmpty && l['visibility'] != _visibility) return false;
      if (_state.isNotEmpty && l['state'] != _state) return false;
      if (_query.isEmpty) return true;
      final hay = [
        l['resource_name'],
        l['owner_name'],
        l['source_label'],
        l['source'],
        l['resource_source_label'],
        _scope(l),
        _states[l['state']],
        l['url_masked'],
      ].join(' ').toLowerCase();
      return hay.contains(_query);
    }).toList();
    final active = links.where((l) => l['state'] == 'active').length;
    return SafeArea(
      child: Column(
        children: [
          SheetTitleBar(widget.item?.title ?? '分享与权限'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              key: const ValueKey('share-link-search'),
              decoration: const InputDecoration(hintText: '搜索资料、成员、来源或链接', isDense: true),
              onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
            ),
          ),
          SizedBox(
            height: 52,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final (key, label) in const [('', '全部'), ('public', '公开'), ('internal', '非公开')])
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 8),
                    child: ChoiceChip(
                      key: ValueKey('share-link-visibility-${key.isEmpty ? 'all' : key}'),
                      label: Text(label),
                      selected: _visibility == key,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onSelected: (_) => setState(() => _visibility = key),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Center(
                    child: DropdownButton<String>(
                      key: const ValueKey('share-link-state-filter'),
                      value: _state,
                      underline: const SizedBox.shrink(),
                      items: [
                        for (final entry in {'': '全部状态', ..._states}.entries)
                          DropdownMenuItem(value: entry.key, child: Text(entry.value)),
                      ],
                      onChanged: (v) => setState(() => _state = v ?? ''),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Row(
              children: [
                Text('${links.length} 条链接 · $active 条生效中', style: TextStyle(color: colors.textTertiary, fontSize: 12)),
                const Spacer(),
                if (_visibility.isNotEmpty || _state.isNotEmpty || _query.isNotEmpty)
                  TextButton(
                    key: const ValueKey('share-link-clear-filters'),
                    onPressed: () => setState(() {
                      _visibility = _state = _query = '';
                    }),
                    child: const Text('清除筛选'),
                  ),
              ],
            ),
          ),
          if (_busy) const LinearProgressIndicator(minHeight: 1) else const Divider(height: 1),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  if (_notice.isNotEmpty)
                    ListTile(
                      leading: const Icon(AppIcons.error),
                      title: Text(_notice, key: const ValueKey('share-links-notice')),
                      trailing: TextButton(onPressed: _load, child: const Text('重试')),
                    )
                  else if (!_busy && links.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(36),
                      child: Center(child: Text(widget.item == null ? '没有匹配的分享链接' : '这份资料还没有分享链接')),
                    ),
                  for (final l in links)
                    ListTile(
                      key: ValueKey('share-link-${_id(l)}'),
                      leading: Icon(
                        l['visibility'] == 'public' ? AppIcons.webConsole : AppIcons.lock,
                        color: l['state'] == 'active' ? Theme.of(context).colorScheme.primary : colors.textTertiary,
                      ),
                      title: Text(l['resource_name'] ?? '分享链接', maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        '${_scope(l)} · ${l['owner_name'] ?? l['source_label'] ?? l['source']}\n'
                        '${l['url_masked'] ?? formatLibraryTime(libraryTime(l['created_at']))} · ${l['source_label'] ?? l['source'] ?? ''}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Text(
                        const {'revoke_pending', 'revoke_failed'}.contains(l['sync_state'])
                            ? '待确认'
                            : _states[l['state']] ?? '未知',
                        style: TextStyle(
                          color: l['state'] == 'active' ? Theme.of(context).colorScheme.primary : colors.textTertiary,
                          fontSize: 12,
                        ),
                      ),
                      onTap: () => _detail(l),
                    ),
                ],
              ),
            ),
          ),
          if (widget.item != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: FilledButton.icon(
                key: const ValueKey('share-link-create'),
                onPressed: () => _edit(),
                icon: const Icon(AppIcons.add),
                label: const Text('新建分享链接'),
              ),
            ),
        ],
      ),
    );
  }
}

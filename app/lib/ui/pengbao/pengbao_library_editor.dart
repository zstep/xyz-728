import 'dart:async';

import 'package:flutter/material.dart';

import '../../pengbao/pengbao_service.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import 'pengbao_library_preview.dart';
import 'pengbao_library_sharing.dart';
import 'pengbao_widgets.dart';

class LibraryEditor extends StatefulWidget {
  const LibraryEditor({super.key, required this.cloud, this.item, this.initial, this.isSet = false});
  final PengbaoCloud cloud;
  final LibraryItem? item;
  final CloudJson? initial;
  final bool isSet;

  @override
  State<LibraryEditor> createState() => _EditorState();
}

class _EditorState extends State<LibraryEditor> {
  CloudJson get _data => widget.initial ?? {};
  bool get _editing => widget.initial != null;
  bool get _set => widget.isSet;
  late final _name = TextEditingController(text: (_data['name'] ?? widget.item?.title ?? '').toString());
  final _password = TextEditingController();
  late final List<CloudJson> _people = [
    for (final p in _data['principals'] is List ? _data['principals'] as List : const [])
      if (p is Map) Map<String, dynamic>.from(p),
  ];
  late String _scope = _initialScope();
  late String _role = _data['role'] ?? 'view';
  late bool _download = _data['allow_download'] == true;
  late bool _enabled = _data['enabled'] != false;
  late bool _passwordOn = _data['has_password'] == true;
  late DateTime? _until = _data['expires_at'] == null ? null : libraryTime(_data['expires_at']);
  bool _busy = false;
  String? _error;

  bool _isTeamWildcard(CloudJson p) => p['type'] == 'organization' && p['id'] == '*';

  String _initialScope() {
    if (_set) {
      final visibility = _data['visibility'];
      if (visibility == 'private') return 'private';
      if (visibility == 'team' || visibility == 'organization') return 'team';
      if (visibility == 'selected') return 'selected';
      if (_people.any(_isTeamWildcard)) return 'team';
      return _people.isNotEmpty ? 'selected' : 'private';
    }
    if (_data['visibility'] == 'public') return 'public';
    final scope = _data['scope_type'];
    if (scope == 'public') return 'public';
    if (scope == 'organization') return 'organization';
    if (scope == 'project_members') return 'project_members';
    return 'selected';
  }

  @override
  void dispose() {
    _name.dispose();
    _password.dispose();
    super.dispose();
  }

  List<CloudJson> _selectedPrincipals() => [
    for (final p in _people)
      if (!_isTeamWildcard(p) && p['type'] is String && p['id'] is String)
        {
          'type': p['type'],
          'id': p['id'],
          if ((p['label'] ?? p['name']) case final label? when '$label'.isNotEmpty) 'label': '$label',
        },
  ];

  bool _needsPrincipals() => _scope == 'selected';

  Future<void> _save() async {
    final principals = _needsPrincipals() ? _selectedPrincipals() : <CloudJson>[];
    if (_needsPrincipals() && principals.isEmpty) {
      setState(() => _error = '请先选择授权对象');
      return;
    }
    if (_set && _name.text.trim().isEmpty) {
      setState(() => _error = '请输入知识集名称');
      return;
    }
    if (!_set &&
        _passwordOn &&
        (_password.text.isNotEmpty || _data['has_password'] != true) &&
        _password.text.length < 4) {
      setState(() => _error = '访问密码至少 4 位');
      return;
    }
    if (!_set && _until != null && !_until!.isAfter(DateTime.now())) {
      setState(() => _error = '当前有效期已过，请重新选择有效期');
      return;
    }
    if (_set && _editing && _scope == 'private' && _data['visibility'] != 'private') {
      if (!await confirmPengbao(context, '恢复仅自己可见会取消知识集的关联分享。确认收回共享？') || !mounted) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final item = widget.item;
      if (_set) {
        await widget.cloud.saveSet({
          'name': _name.text.trim(),
          'visibility': _scope,
          'principals': _scope == 'team'
              ? [
                  {'type': 'organization', 'id': '*', 'label': '团队共享'},
                ]
              : principals,
        }, id: item?.setId ?? _data['set_id'] ?? _data['space_id']);
      } else {
        final scope = _scope;
        await widget.cloud.saveLink({
          if (!_editing) ...{
            'resource_type': libraryShareResourceType(item!),
            'resource_id': libraryShareResourceId(item),
          },
          'scope_type': scope,
          'visibility': scope == 'public' ? 'public' : 'internal',
          'principals': scope == 'selected' ? principals : <CloudJson>[],
          'role': scope == 'public' ? 'view' : _role,
          'allow_download': _download,
          'expires_at': _until?.toUtc().toIso8601String(),
          if (_editing) 'enabled': _enabled,
          if (_passwordOn && _password.text.isNotEmpty) 'password': _password.text,
          if (!_passwordOn && _data['has_password'] == true) 'clear_password': true,
        }, id: _data['link_id'] ?? _data['id']);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = libraryError(error);
        });
      }
    }
  }

  Future<void> _pickPrincipals() async {
    final picked = await showAppSheet<List<CloudJson>>(
      context,
      isScrollControlled: true,
      heightFactor: .82,
      builder: (_) => _PrincipalPicker(
        cloud: widget.cloud,
        selected: [
          for (final p in _people)
            if (!_isTeamWildcard(p)) p,
        ],
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _people
          ..removeWhere((p) => !_isTeamWildcard(p))
          ..addAll(picked);
        _error = null;
      });
    }
  }

  static String _principalName(CloudJson p) =>
      '${p['label'] ?? p['name'] ?? p['id']}'.trim().isEmpty ? '${p['id']}' : '${p['label'] ?? p['name'] ?? p['id']}';

  static String _principalType(CloudJson p) => switch (p['type']) {
    'user' => '同事',
    'team' => '团队',
    'group' => '用户组',
    'organization' => p['id'] == '*' ? '团队共享' : '团队 / 组织',
    'project_members' => '项目成员',
    _ => '${p['type'] ?? ''}',
  };

  Widget _principals() {
    final visible = [
      for (final p in _people)
        if (!_isTeamWildcard(p)) p,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (visible.isNotEmpty)
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final p in visible)
                InputChip(
                  key: ValueKey('library-principal-chip-${p['type']}-${p['id']}'),
                  label: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 220),
                    child: Text('${_principalType(p)} · ${_principalName(p)}', overflow: TextOverflow.ellipsis),
                  ),
                  onDeleted: () => setState(() => _people.remove(p)),
                ),
            ],
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const ValueKey('library-add-principals'),
            onPressed: _pickPrincipals,
            icon: const Icon(AppIcons.add, size: 16),
            label: const Text('选择同事、团队或用户组'),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scopes = _set
        ? {'private': '仅自己', 'selected': '指定同事', 'team': '团队共享'}
        : {
            'selected': '指定成员',
            'organization': '企业内部',
            'public': '公开链接',
            if (_data['scope_type'] == 'project_members') 'project_members': '项目成员',
          };
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom + 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetTitleBar(_set ? (_editing ? '管理可见范围' : '新建知识集') : (_editing ? '修改链接权限' : '创建分享链接')),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_set)
                    TextField(
                      key: const ValueKey('library-set-name'),
                      controller: _name,
                      decoration: const InputDecoration(labelText: '知识集名称'),
                    )
                  else
                    Text(_data['resource_name'] ?? widget.item!.title, style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final e in scopes.entries)
                        ChoiceChip(
                          key: ValueKey('library-scope-${e.key}'),
                          label: Text(e.value),
                          selected: _scope == e.key,
                          showCheckmark: false,
                          onSelected: (_) => setState(() {
                            _scope = e.key;
                            _error = null;
                            if (_scope == 'public') _role = 'view';
                          }),
                        ),
                    ],
                  ),
                  if (_scope == 'selected') _principals(),
                  if (_scope == 'public')
                    const Padding(
                      padding: EdgeInsets.only(top: 10),
                      child: Text('任何拿到链接的人都可以免登录查看。仍可设置访问密码、有效期与下载权限。'),
                    ),
                  if (_scope == 'organization')
                    const Padding(
                      padding: EdgeInsets.only(top: 10),
                      child: Text('所有企业成员登录鹏宝数智后均可访问。'),
                    ),
                  if (_scope == 'project_members')
                    const Padding(
                      padding: EdgeInsets.only(top: 10),
                      child: Text('仅项目成员登录后可以访问。'),
                    ),
                  if (_set)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Text(
                        _scope == 'private' ? '新建知识集默认仅自己可见。' : '知识集保存在团队资料，原文档的访问限制继续生效。',
                      ),
                    )
                  else ...[
                    if (_scope != 'public')
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('访问权限'),
                        trailing: DropdownButton<String>(
                          key: const ValueKey('library-link-role'),
                          value: _role,
                          items: [
                            for (final r in ['view', 'edit', 'manage'])
                              DropdownMenuItem(value: r, child: Text(roleLabel(r))),
                          ],
                          onChanged: (value) => setState(() => _role = value!),
                        ),
                      ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('有效期'),
                      trailing: PopupMenuButton<int>(
                        key: const ValueKey('library-link-expiry'),
                        onSelected: (n) =>
                            setState(() => _until = n == 0 ? null : DateTime.now().add(Duration(days: n))),
                        itemBuilder: (_) => [
                          for (final days in [0, 7, 30])
                            PopupMenuItem(value: days, child: Text(days == 0 ? '长期有效' : '$days 天')),
                        ],
                        child: Text(_until == null ? '长期有效 ﹀' : '${formatLibraryTime(_until!)} ﹀'),
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('允许下载'),
                      subtitle: const Text('关闭后仅可在线阅读，禁止下载原件'),
                      value: _download,
                      onChanged: (v) => setState(() => _download = v),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('访问密码'),
                      value: _passwordOn,
                      onChanged: (v) => setState(() => _passwordOn = v),
                    ),
                    if (_passwordOn)
                      TextField(
                        key: const ValueKey('library-link-password'),
                        controller: _password,
                        obscureText: true,
                        enableSuggestions: false,
                        autocorrect: false,
                        decoration: InputDecoration(hintText: _data['has_password'] == true ? '留空保留原密码' : '至少 4 位'),
                      ),
                    if (_editing)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('启用链接'),
                        value: _enabled,
                        onChanged: (v) => setState(() => _enabled = v),
                      ),
                  ],
                  if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  const SizedBox(height: 8),
                  FilledButton(
                    key: const ValueKey('library-editor-save'),
                    onPressed: _busy ? null : _save,
                    child: Text(
                      _set
                          ? (_editing ? '保存' : '创建')
                          : _scope == 'public'
                          ? (_editing ? '确认公开并保存' : '创建公开链接')
                          : _editing
                          ? '保存修改'
                          : '生成链接',
                    ),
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

class _PrincipalPicker extends StatefulWidget {
  const _PrincipalPicker({required this.cloud, required this.selected});
  final PengbaoCloud cloud;
  final List<CloudJson> selected;

  @override
  State<_PrincipalPicker> createState() => _PrincipalPickerState();
}

class _PrincipalPickerState extends State<_PrincipalPicker> {
  final _query = TextEditingController();
  final _picked = <String, CloudJson>{};
  List<CloudJson> _items = [];
  String _type = '';
  String? _error;
  bool _loading = false;
  int _seq = 0;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    for (final p in widget.selected) {
      if (p['type'] is String && p['id'] is String) _picked['${p['type']}:${p['id']}'] = p;
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await widget.cloud.searchPrincipals(query: _query.text, type: _type);
      if (!mounted || seq != _seq) return;
      setState(() => _items = rows);
    } catch (error) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _items = [];
        _error = libraryError(error);
      });
    } finally {
      if (mounted && seq == _seq) setState(() => _loading = false);
    }
  }

  void _changed(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) unawaited(_load());
    });
  }

  static String _typeLabel(CloudJson p) => switch (p['type']) {
    'user' => '同事',
    'team' => '团队',
    'group' => '用户组',
    'project_members' => '项目成员',
    'organization' => '团队 / 组织',
    _ => '${p['type'] ?? ''}',
  };

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SheetTitleBar('选择授权对象'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              key: const ValueKey('library-principal-search'),
              controller: _query,
              onChanged: _changed,
              decoration: const InputDecoration(
                hintText: '搜索同事、团队或用户组',
                prefixIcon: Icon(AppIcons.search, size: 18),
                isDense: true,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Wrap(
              spacing: 6,
              children: [
                for (final (key, label) in const [
                  ('', '全部'),
                  ('user', '同事'),
                  ('team', '团队'),
                  ('group', '用户组'),
                  ('project_members', '项目成员'),
                ])
                  ChoiceChip(
                    key: ValueKey('library-principal-type-${key.isEmpty ? 'all' : key}'),
                    label: Text(label),
                    selected: _type == key,
                    showCheckmark: false,
                    onSelected: (_) {
                      setState(() => _type = key);
                      unawaited(_load());
                    },
                  ),
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 1) else const Divider(height: 1),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Expanded(child: Text(_error!)),
                  TextButton(onPressed: _load, child: const Text('重试')),
                ],
              ),
            ),
          Expanded(
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              itemCount: _items.isEmpty ? 1 : _items.length,
              itemBuilder: (_, i) {
                if (_items.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(32),
                    child: Center(child: Text(_loading ? '正在加载…' : '没有匹配的授权对象')),
                  );
                }
                final p = _items[i];
                final type = '${p['type']}';
                final id = '${p['id']}';
                final key = '$type:$id';
                final selected = _picked.containsKey(key);
                final subtitle = [
                  _typeLabel(p),
                  if ('${p['subtitle'] ?? ''}'.trim().isNotEmpty) '${p['subtitle']}',
                ].join(' · ');
                return ListTile(
                  key: ValueKey('library-principal-option-$type-$id'),
                  leading: Checkbox(
                    value: selected,
                    onChanged: (_) => setState(() => selected ? _picked.remove(key) : _picked[key] = p),
                  ),
                  title: Text('${p['label'] ?? id}', maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => setState(() => selected ? _picked.remove(key) : _picked[key] = p),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(child: Text('已选 ${_picked.length} 项')),
                FilledButton(
                  key: const ValueKey('library-principal-done'),
                  onPressed: () => Navigator.pop(context, _picked.values.toList()),
                  child: const Text('完成'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

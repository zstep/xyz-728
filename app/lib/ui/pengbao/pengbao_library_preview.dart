import 'dart:async';

import 'package:flutter/material.dart';

import '../../pengbao/pengbao_service.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_feedback.dart';
import 'pengbao_library_reader.dart';

bool libraryDenied(Object error) => error is PengbaoFailure && const {401, 403, 404, 410}.contains(error.statusCode);

String libraryError(Object error) {
  if (error is! PengbaoFailure) return '暂时无法加载，请检查网络后重试';
  final message = switch (error.code) {
    'login_required' => '请登录鹏宝 AI 后重试',
    'password_required' => '请输入分享密码',
    'invalid_password' => '密码错误，请重新输入',
    'link_revoked' || 'link_expired' => '分享已取消或已过期',
    'link_disabled' => '此分享链接已停用',
    'link_not_found' => '分享链接不存在',
    'download_forbidden' => '此链接不允许下载原件',
    'library_access_denied' => '资料已失效或没有权限',
    'upload_confirmation_required' => '请确认本次上传',
    _ => null,
  };
  if (message != null) return message;
  return switch (error.statusCode) {
    401 => '请登录鹏宝 AI 后重试',
    403 => '没有权限访问这条资料',
    404 => '资料不存在或服务尚未开放',
    409 => '操作冲突，请刷新后重试',
    410 => '分享已取消或已过期',
    422 => '请检查输入内容',
    428 => '请确认本次上传',
    503 => '资料库服务暂时不可用',
    _ => error.message,
  };
}

class PengbaoLibraryPreviewPage extends StatefulWidget {
  const PengbaoLibraryPreviewPage({super.key, required PengbaoCloud this.cloud, required LibraryItem this.item})
    : service = null,
      link = null,
      received = null,
      login = null;
  const PengbaoLibraryPreviewPage.shared({
    super.key,
    required PengbaoService this.service,
    required Uri this.link,
    this.login,
  }) : cloud = null,
       item = null,
       received = null;
  const PengbaoLibraryPreviewPage.sharedItem({
    super.key,
    required PengbaoService this.service,
    required ReceivedLibraryItem this.received,
    required LibraryItem this.item,
  }) : cloud = null,
       link = null,
       login = null;

  final PengbaoCloud? cloud;
  final LibraryItem? item;
  final PengbaoService? service;
  final Uri? link;
  final ReceivedLibraryItem? received;
  final VoidCallback? login;

  @override
  State<PengbaoLibraryPreviewPage> createState() => _PreviewState();
}

class _PreviewState extends State<PengbaoLibraryPreviewPage> with WidgetsBindingObserver {
  final _password = TextEditingController();
  LibraryItem? _item;
  List<LibraryItem> _setItems = const [];
  ReceivedLibraryItem? _grant;
  Timer? _expiry;
  Widget? _body;
  String? _previewProblem;
  bool _needsPassword = false;
  bool _opening = false;
  String? _error;
  int _generation = 0;
  bool get _remote => widget.item?.local != true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_remote || _needsPassword) return;
    if (state == AppLifecycleState.paused) _hide();
    if (state == AppLifecycleState.resumed) unawaited(_load(resume: true));
  }

  void _hide([String? error]) {
    _generation++;
    _expiry?.cancel();
    setState(() {
      _item = null;
      _setItems = const [];
      _body = null;
      _previewProblem = null;
      _grant = null;
      _error = error;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _expiry?.cancel();
    _password.dispose();
    super.dispose();
  }

  void _watchExpiry(DateTime? expiry) {
    _expiry?.cancel();
    if (expiry == null) return;
    final left = expiry.difference(DateTime.now());
    if (left.isNegative) throw const PengbaoFailure('分享已过期', statusCode: 410);
    _expiry = Timer(left, () => _hide('分享已过期'));
  }

  Future<void> _load({bool resume = false}) async {
    final old = _grant ?? widget.received;
    _hide();
    final generation = _generation;
    _needsPassword = false;
    try {
      final cloud = widget.cloud;
      final LibraryItem detail;
      LibraryRaw? raw;
      if (widget.received != null) {
        final grant = widget.received!;
        _grant = grant;
        _watchExpiry(grant.expiresAt);
        detail = widget.item!;
        raw = await widget.service!.sharedSetItemRaw(grant, detail.itemId ?? detail.id, download: false);
        if (!mounted || generation != _generation) return;
      } else if (cloud == null) {
        final service = widget.service!;
        final grant = resume && old != null
            ? old
            : await service.receiveLibraryLink(widget.link!, password: _password.text.isEmpty ? null : _password.text);
        if (!mounted || generation != _generation) return;
        _password.clear();
        detail = grant.item;
        _grant = grant;
        _watchExpiry(grant.expiresAt);
        if (grant.item.isSet) {
          final items = await service.sharedSetItems(grant);
          if (!mounted || generation != _generation) return;
          setState(() {
            _item = detail;
            _setItems = items;
          });
          return;
        }
        raw = await service.sharedRaw(grant);
        if (!mounted || generation != _generation) return;
      } else {
        detail = widget.item!.local ? widget.item! : await cloud.libraryDetail(widget.item!.key);
        if (!mounted || generation != _generation) return;
        raw = await cloud.original(detail);
      }
      if (!mounted || generation != _generation) return;
      Widget? body;
      String? previewProblem;
      try {
        body = await readLibraryFile(detail, raw);
      } catch (error) {
        previewProblem = pengbaoFileErrorText(error);
      }
      if (!mounted || generation != _generation) return;
      setState(() {
        _item = detail;
        _body = body;
        _previewProblem = body == null ? previewProblem : null;
      });
      if (body != null && !resume && cloud != null) {
        try {
          await cloud.markViewed(detail);
        } catch (error) {
          if (!mounted || generation != _generation) return;
          if (error is PengbaoFailure && error.statusCode == 403) rethrow;
          if (error is! PengbaoFailure || error.statusCode != 404) showPengbaoBrief(context, '最近访问记录未更新');
        }
      }
    } catch (error) {
      if (!mounted || generation != _generation) return;
      if (error is PengbaoFailure && error.code == 'login_required' && widget.login != null) {
        widget.login!();
        return;
      }
      if (error is PengbaoFailure && const {'invalid_password', 'password_required'}.contains(error.code)) {
        _needsPassword = true;
        _hide(error.code == 'invalid_password' ? '密码错误，请重新输入' : '请输入分享密码');
      } else {
        _hide(libraryError(error));
      }
    }
  }

  Future<void> _system() async {
    if (_opening) return;
    final generation = _generation;
    final item = _item!;
    setState(() => _opening = true);
    try {
      final raw = widget.cloud != null
          ? await widget.cloud!.original(item, download: true)
          : widget.received != null
          ? await widget.service!.sharedSetItemRaw(widget.received!, item.itemId ?? item.id, download: true)
          : await widget.service!.sharedRaw(_grant!, download: true);
      if (!mounted || generation != _generation) return;
      await openLibraryFile(item, raw);
      if (_body == null && widget.cloud != null) await widget.cloud!.markViewed(item);
    } catch (error) {
      if (!mounted || generation != _generation) return;
      if (libraryDenied(error)) {
        _hide(libraryError(error));
      } else if (error is PengbaoFailure) {
        showPengbaoBrief(context, libraryError(error));
      } else {
        showPengbaoBrief(context, pengbaoFileErrorText(error));
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _openSetItem(LibraryItem item) async {
    final grant = _grant;
    if (grant == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PengbaoLibraryPreviewPage.sharedItem(
          service: widget.service!,
          received: grant,
          item: item,
        ),
      ),
    );
  }

  Widget _sharedSet() {
    final colors = DshColors.of(context);
    final theme = Theme.of(context);
    if (_setItems.isEmpty) {
      return const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('知识集中还没有可访问的文档')));
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: _setItems.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (_, i) {
        final item = _setItems[i];
        return ListTile(
          key: ValueKey('shared-set-item-${item.key}'),
          leading: Icon(
            libraryTypeKey(item) == 'pdf' ? AppIcons.pdf : AppIcons.document,
            color: theme.colorScheme.primary,
          ),
          title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            '${librarySourceLabel(item)} · ${formatLibraryTime(item.updatedAt)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.textTertiary),
          ),
          trailing: const Icon(AppIcons.disclosure, size: 16),
          onTap: () => _openSetItem(item),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = _item;
    final canOpen = item?.canDownload == true && !(item?.isSet ?? false);
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(key: const ValueKey('library-detail-back')),
        title: Text(item?.title ?? '资料', overflow: TextOverflow.ellipsis),
        actions: [
          if (canOpen)
            IconButton(tooltip: '用系统默认程序打开', icon: const Icon(AppIcons.openWith), onPressed: _opening ? null : _system),
        ],
      ),
      body: SafeArea(
        child:
            _body ??
            (item?.isSet == true && widget.cloud == null
                ? _sharedSet()
                : Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_error case final error?) ...[
                            Text(error, key: const ValueKey('library-preview-error')),
                            if (_needsPassword)
                              TextField(
                                key: const ValueKey('library-preview-password'),
                                controller: _password,
                                obscureText: true,
                                enableSuggestions: false,
                                autocorrect: false,
                                decoration: const InputDecoration(labelText: '分享密码'),
                                onSubmitted: (_) => _load(),
                              ),
                            TextButton(onPressed: _load, child: Text(_needsPassword ? '打开资料' : '重试')),
                          ] else if (item == null)
                            const CircularProgressIndicator()
                          else ...[
                            Text(
                              _previewProblem ?? '当前格式暂不支持预览',
                              key: const ValueKey('library-preview-unsupported'),
                              textAlign: TextAlign.center,
                            ),
                            if (canOpen) ...[
                              const SizedBox(height: 8),
                              const Text('可用系统默认程序打开此文件', textAlign: TextAlign.center),
                              const SizedBox(height: 12),
                              FilledButton(onPressed: _opening ? null : _system, child: const Text('用系统默认程序打开')),
                            ] else
                              const Text('未获原件下载授权'),
                          ],
                        ],
                      ),
                    ),
                  )),
      ),
    );
  }
}

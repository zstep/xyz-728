// 发现: the unified resource library (knowledge bases and shared web pages).
// Cached rows render immediately; the server refreshes them in the background
// and a failed refresh keeps the cached list with a notice.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../pengbao/pengbao_service.dart';
import '../chat/dsh_ui/dsh_ui_app_session.dart' show dshAppWebViewSupported;
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_session.dart';
import 'pengbao_widgets.dart';

const _libraryOrigin = 'https://pengbao.ecombus.net';
const _linkOrigin = 'https://link.pengbao.ecombus.net';

class PengbaoDiscoverTab extends StatefulWidget {
  const PengbaoDiscoverTab({super.key, required this.onUseReference});

  final ValueChanged<LibraryReference> onUseReference;

  @override
  State<PengbaoDiscoverTab> createState() => _PengbaoDiscoverTabState();
}

class _PengbaoDiscoverTabState extends State<PengbaoDiscoverTab> {
  bool _inited = false;
  late PengbaoCloud _cloud;
  LibraryTab _tab = LibraryTab.recent;
  List<LibraryItem> _items = const [];
  bool _loading = false;
  String? _notice;
  bool _searchOpen = false;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  LibraryItem? _detailItem;
  LibraryKnowledgeDetail? _detail;
  bool _detailLoading = false;
  int _refreshSeq = 0;
  int _detailSeq = 0;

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
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final seq = ++_refreshSeq;
    if (mounted) {
      setState(() {
        _loading = true;
        _notice = null;
      });
    }
    try {
      final items = await _cloud.fetchLibrary();
      if (!mounted || seq != _refreshSeq) return;
      setState(() {
        _items = items;
        _loading = false;
        _notice = null;
      });
    } catch (_) {
      if (!mounted || seq != _refreshSeq) return;
      setState(() {
        _loading = false;
        _notice = _items.isEmpty ? '暂时无法加载资料库，请检查网络后重试' : '刷新失败，已显示缓存内容';
      });
    }
  }

  void _toggleSearch() {
    setState(() {
      _searchOpen = !_searchOpen;
      if (!_searchOpen) {
        _search.clear();
      }
    });
    if (_searchOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocus.requestFocus();
      });
    }
  }

  void _openKnowledge(LibraryItem item) {
    final cached = _cloud.cachedKnowledgeDetail(item.id);
    setState(() {
      _detailItem = item;
      _detail = cached;
      _detailLoading = true;
    });
    unawaited(_loadDetail(item));
  }

  Future<void> _loadDetail(LibraryItem item) async {
    final seq = ++_detailSeq;
    try {
      final detail = await _cloud.knowledgeDetail(item.id);
      if (!mounted || seq != _detailSeq || _detailItem?.id != item.id) return;
      setState(() {
        _detail = detail;
        _detailLoading = false;
      });
    } catch (_) {
      if (!mounted || seq != _detailSeq || _detailItem?.id != item.id) return;
      setState(() {
        _detailLoading = false;
        if (_detail == null) showPengbaoBrief(context, '暂时无法加载知识库文件，请稍后重试');
      });
    }
  }

  void _closeDetail() {
    _detailSeq++;
    setState(() {
      _detailItem = null;
      _detail = null;
      _detailLoading = false;
    });
  }

  Future<void> _openAddSheet() async {
    final choice = await showAppSheet<String>(
      context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetTitleBar('新建 / 添加'),
            const ListTile(dense: true, title: Text('资料库在网页端创建，手机端同步展示与引用')),
            ListTile(
              key: const ValueKey('library-new-knowledge'),
              leading: const Icon(AppIcons.files),
              title: const Text('新建知识库'),
              subtitle: const Text('创建后上传文档，供对话检索'),
              onTap: () => Navigator.pop(sheet, 'knowledge'),
            ),
            ListTile(
              key: const ValueKey('library-new-webpage'),
              leading: const Icon(AppIcons.article),
              title: const Text('新建共享网页'),
              subtitle: const Text('生成固定链接 link.pengbao.ecombus.net/p/…'),
              onTap: () => Navigator.pop(sheet, 'web'),
            ),
            ListTile(
              key: const ValueKey('library-upload-file'),
              leading: const Icon(AppIcons.file),
              title: const Text('上传文件'),
              subtitle: const Text('文档、音频、Markdown 等'),
              onTap: () => Navigator.pop(sheet, 'upload'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    final (title, body, path) = switch (choice) {
      'knowledge' => ('新建知识库', '请在鹏宝网页端的知识库页面创建知识库并上传文件，手机端会自动同步显示。', '/workspace/knowledge/create'),
      'web' => ('新建共享网页', '共享网页在鹏宝网页端生成并发布，移动端用于统一浏览、搜索与对话引用。', '/library/webpages'),
      _ => ('上传文件', '上传文件与索引由鹏宝网页端处理，移动端可查看处理结果并在对话中引用。', '/workspace/knowledge'),
    };
    final open = await showAppSheet<bool>(
      context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 20),
          children: [
            SheetTitleBar(title),
            Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 12), child: Text(body)),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: FilledButton(
                key: const ValueKey('library-open-web'),
                onPressed: () => Navigator.pop(sheet, true),
                child: const Text('打开网页端'),
              ),
            ),
          ],
        ),
      ),
    );
    if (open == true && mounted) {
      final ok = await _launch('$_libraryOrigin$path');
      if (!ok && mounted) showPengbaoBrief(context, '无法打开浏览器，请稍后在网页端操作');
    }
  }

  Future<bool> _launch(String url) async {
    try {
      return await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } on Object {
      return false;
    }
  }

  String _formatSize(int? bytes) {
    if (bytes == null || bytes < 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  IconData _fileIcon(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.pdf')) return AppIcons.pdf;
    if (lower.endsWith('.xlsx') || lower.endsWith('.xls') || lower.endsWith('.csv')) return AppIcons.spreadsheet;
    if (lower.endsWith('.md') || lower.endsWith('.txt')) return AppIcons.plainText;
    if (lower.endsWith('.png') || lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return AppIcons.image;
    if (lower.endsWith('.mp3') || lower.endsWith('.m4a') || lower.endsWith('.wav')) return AppIcons.audioFile;
    return AppIcons.document;
  }

  Widget _header(BuildContext context, ThemeData theme, DshColors colors) {
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
        child: Row(
          children: [
            IconButton(
              key: const ValueKey('library-notice'),
              tooltip: '公告',
              onPressed: () => showPengbaoBrief(context, '暂无新公告'),
              icon: const Icon(AppIcons.notifications, size: 21),
            ),
            Expanded(
              child: Text(
                '资料库',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            IconButton(
              key: const ValueKey('library-search'),
              tooltip: _searchOpen ? '关闭搜索' : '搜索资料库',
              onPressed: _toggleSearch,
              icon: Icon(_searchOpen ? AppIcons.close : AppIcons.search, size: 21),
            ),
            IconButton(
              key: const ValueKey('library-add'),
              tooltip: '新建',
              onPressed: () => unawaited(_openAddSheet()),
              icon: const Icon(AppIcons.add, size: 22),
            ),
          ],
        ),
      ),
    );
  }

  Widget _searchRow(ThemeData theme, DshColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
      child: TextField(
        key: const ValueKey('library-search-field'),
        controller: _search,
        focusNode: _searchFocus,
        onChanged: (_) => setState(() {}),
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          isDense: true,
          prefixIcon: const Icon(AppIcons.search, size: 19),
          hintText: '搜索知识库、共享网页与文件',
          filled: true,
          fillColor: theme.colorScheme.onSurface.withValues(alpha: 0.05),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        ),
        style: theme.textTheme.bodyMedium,
      ),
    );
  }

  Widget _tabs(ThemeData theme, DshColors colors) {
    const labels = [(LibraryTab.recent, '最近'), (LibraryTab.mine, '我的资料'), (LibraryTab.team, '团队空间')];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
      child: Row(
        children: [
          for (final (value, label) in labels)
            Padding(
              padding: const EdgeInsets.only(right: 20),
              child: InkWell(
                key: ValueKey('library-tab-${value.name}'),
                borderRadius: BorderRadius.circular(10),
                onTap: () => setState(() => _tab = value),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: _tab == value ? theme.colorScheme.primary : colors.textTertiary,
                          fontWeight: _tab == value ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Container(
                        width: 4,
                        height: 4,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _tab == value ? theme.colorScheme.primary : Colors.transparent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          const Spacer(),
          if (_loading)
            const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
          else
            IconButton(
              tooltip: '刷新',
              visualDensity: VisualDensity.compact,
              onPressed: _refresh,
              icon: const Icon(AppIcons.refresh, size: 18),
            ),
        ],
      ),
    );
  }

  Widget _listTile(BuildContext context, LibraryItem item, ThemeData theme, DshColors colors) {
    final knowledge = item.kind == LibraryKind.knowledge;
    return ListTile(
      key: ValueKey('library-item-${item.id}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      leading: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: theme.colorScheme.primary.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(11),
        ),
        child: Icon(knowledge ? AppIcons.files : AppIcons.article, size: 20, color: theme.colorScheme.primary),
      ),
      title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyLarge),
      subtitle: Text(
        item.ownerName.isEmpty ? item.subtitle : '${item.subtitle} · ${item.ownerName}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
      ),
      trailing: Icon(AppIcons.disclosure, size: 16, color: colors.textTertiary),
      onTap: () {
        if (knowledge) {
          _openKnowledge(item);
        } else {
          setState(() => _detailItem = item);
        }
      },
    );
  }

  Widget _knowledgeDetail(BuildContext context, LibraryItem item, ThemeData theme, DshColors colors) {
    final detail = _detail;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              key: const ValueKey('library-detail-back'),
              tooltip: '返回资料库',
              onPressed: _closeDetail,
              icon: const Icon(AppIcons.back),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                  Text(
                    '${item.subtitle}${detail != null ? ' · ${detail.files.length} 个文件' : ''}',
                    style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                  ),
                ],
              ),
            ),
          ],
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            children: [
              if ((detail?.item.description ?? item.description).isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    detail?.item.description ?? item.description,
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
                  ),
                ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilledButton.icon(
                  key: const ValueKey('library-use-knowledge'),
                  onPressed: () => widget.onUseReference(LibraryReference.of(item)),
                  icon: const Icon(AppIcons.chat, size: 18),
                  label: const Text('用这个知识库对话'),
                ),
              ),
              const SizedBox(height: 16),
              Text('文件 · ${detail?.files.length ?? 0}', style: AppType.eyebrow(color: colors.textTertiary)),
              const SizedBox(height: 4),
              if (_detailLoading && detail == null)
                const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
              else if (detail == null || detail.files.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: Text('这个知识库还没有文件', style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary)),
                )
              else
                for (final file in detail.files)
                  ListTile(
                    key: ValueKey('library-file-${file.id}'),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(_fileIcon(file.name), size: 21, color: theme.colorScheme.primary),
                    title: Text(file.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      [
                        if (_formatSize(file.size).isNotEmpty) _formatSize(file.size),
                        '已索引 · 可被对话引用',
                      ].join(' · '),
                      style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                    ),
                    trailing: Icon(AppIcons.disclosure, size: 15, color: colors.textTertiary),
                    onTap: () => showPengbaoBrief(context, '文件预览将在后续版本提供'),
                  ),
              const SizedBox(height: 8),
              Text(
                '发起对话时，鹏宝会自动检索这里的文件并引用相关内容回答。',
                style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary, height: 1.5),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _webDetail(BuildContext context, LibraryItem item, ThemeData theme, DshColors colors) {
    final url = item.url ?? (item.token != null ? '$_linkOrigin/p/${item.token}' : null);
    return Column(
      children: [
        Row(
          children: [
            IconButton(
              key: const ValueKey('library-detail-back'),
              tooltip: '返回资料库',
              onPressed: _closeDetail,
              icon: const Icon(AppIcons.back),
            ),
            Expanded(
              child: Row(
                children: [
                  Icon(AppIcons.link, size: 15, color: colors.textTertiary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      url ?? '共享网页',
                      key: const ValueKey('library-web-url'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(color: colors.textTertiary),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        Expanded(child: _LibraryWebBody(item: item, url: url)),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (item.description.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(item.description, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                ),
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      key: const ValueKey('library-use-web'),
                      onPressed: () => widget.onUseReference(LibraryReference.of(item)),
                      child: const Text('用这篇网页对话'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    key: const ValueKey('library-open-browser'),
                    onPressed: url == null
                        ? null
                        : () async {
                            final ok = await _launch(url);
                            if (!ok && context.mounted) showPengbaoBrief(context, '无法打开浏览器');
                          },
                    child: const Text('在浏览器打开'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final detail = _detailItem;
    return SafeArea(
      bottom: false,
      child: detail == null
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(context, theme, colors),
                if (_searchOpen) _searchRow(theme, colors),
                _tabs(theme, colors),
                if (_notice case final notice?)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                    child: Text(notice, style: theme.textTheme.labelSmall?.copyWith(color: colors.warning)),
                  ),
                Expanded(child: _body(context, theme, colors)),
              ],
            )
          : detail.kind == LibraryKind.knowledge
          ? _knowledgeDetail(context, detail, theme, colors)
          : _webDetail(context, detail, theme, colors),
    );
  }

  Widget _body(BuildContext context, ThemeData theme, DshColors colors) {
    if (_loading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    final visible = filterLibraryItems(_items, tab: _tab, query: _search.text);
    if (visible.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(AppIcons.files, size: 40, color: colors.textTertiary),
              const SizedBox(height: 12),
              Text(
                _search.text.trim().isEmpty ? '暂无资料' : '没有找到匹配的资料',
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              Text(
                _search.text.trim().isEmpty ? '知识库与共享网页会同步显示在这里' : '试试搜索其他关键词，或切换到「我的资料 / 团队空间」',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary, height: 1.5),
              ),
            ],
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.builder(
        padding: const EdgeInsets.only(bottom: 16),
        itemCount: visible.length + 1,
        itemBuilder: (context, index) {
          if (index == visible.length) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Text(
                '知识库与共享网页统一展示 · 共享网页地址固定为 link.pengbao.ecombus.net/p/<token>',
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary, height: 1.5),
              ),
            );
          }
          return _listTile(context, visible[index], theme, colors);
        },
      ),
    );
  }
}

class _LibraryWebBody extends StatefulWidget {
  const _LibraryWebBody({required this.item, required this.url});

  final LibraryItem item;
  final String? url;

  @override
  State<_LibraryWebBody> createState() => _LibraryWebBodyState();
}

class _LibraryWebBodyState extends State<_LibraryWebBody> {
  WebViewController? _controller;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    final url = widget.url;
    if (dshAppWebViewSupported && url != null) {
      final controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.disabled)
        ..setNavigationDelegate(
          NavigationDelegate(
            onWebResourceError: (_) {
              if (mounted) setState(() => _failed = true);
            },
          ),
        )
        ..loadRequest(Uri.parse(url));
      _controller = controller;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final url = widget.url;
    final controller = _controller;
    if (controller != null && !_failed) {
      return WebViewWidget(controller: controller);
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      children: [
        Text(widget.item.title, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        Text(
          widget.item.subtitle,
          style: theme.textTheme.labelMedium?.copyWith(color: colors.textTertiary),
        ),
        const SizedBox(height: 14),
        if (widget.item.description.isNotEmpty)
          Text(widget.item.description, style: theme.textTheme.bodyMedium?.copyWith(height: 1.5)),
        const SizedBox(height: 14),
        if (url != null)
          SelectableText(
            url,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.primary),
          ),
        const SizedBox(height: 14),
        Text(
          _failed ? '网页加载失败，可在系统浏览器中打开。' : '当前设备以轻量方式展示共享网页，可切换到系统浏览器查看完整页面。',
          style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary, height: 1.5),
        ),
      ],
    );
  }
}

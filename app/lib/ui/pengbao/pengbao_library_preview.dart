// Preview for one unified-library item: HTML/网页, 图片, Markdown/文本 and
// permission-aware error states, with a way out to the browser and optional
// sharing for writable spaces.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../pengbao/pengbao_service.dart';
import '../chat/dsh_ui/dsh_ui_app_session.dart' show dshAppWebViewSupported;
import '../chat/render/markdown_body.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_widgets.dart';

class PengbaoLibraryPreviewPage extends StatefulWidget {
  const PengbaoLibraryPreviewPage({super.key, required this.cloud, required this.item});

  final PengbaoCloud cloud;
  final LibraryItem item;

  @override
  State<PengbaoLibraryPreviewPage> createState() => _PengbaoLibraryPreviewPageState();
}

class _PengbaoLibraryPreviewPageState extends State<PengbaoLibraryPreviewPage> {
  late LibraryItem _item = widget.item;
  LibraryRaw? _raw;
  String? _html;
  String? _viewerUrl;
  String? _rawProblem;
  String? _error;
  int? _errorStatus;
  bool _loading = true;
  bool _detailLoaded = false;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final seq = ++_seq;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
        _errorStatus = null;
        _rawProblem = null;
      });
    }
    final item = _item;
    if (item.local) {
      final artifact = widget.cloud.taskArtifacts().where((entry) => 'local:${entry.id}' == item.id).firstOrNull;
      if (artifact == null) {
        if (mounted && seq == _seq) {
          setState(() {
            _loading = false;
            _error = '这条任务产物已不在待同步队列中';
          });
        }
        return;
      }
      _prepareLocal(artifact);
      if (mounted && seq == _seq) {
        setState(() {
          _loading = false;
          _detailLoaded = true;
        });
      }
      return;
    }
    try {
      final detail = await widget.cloud.libraryDetail(item.id);
      if (!mounted || seq != _seq) return;
      _item = detail;
      await _prepareRemote(seq, detail);
      if (!mounted || seq != _seq) return;
      setState(() {
        _loading = false;
        _detailLoaded = true;
      });
    } on PengbaoFailure catch (error) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _loading = false;
        _detailLoaded = true;
        _error = _friendlyError(error);
        _errorStatus = error.statusCode;
      });
    } on Object {
      if (!mounted || seq != _seq) return;
      setState(() {
        _loading = false;
        _detailLoaded = true;
        _error = '暂时无法打开这条资料，请稍后重试';
      });
    }
  }

  void _prepareLocal(TaskArtifact artifact) {
    _raw = artifact.bytes == null ? null : LibraryRaw(contentType: artifact.mediaType, bytes: artifact.bytes!);
    final content = artifact.content;
    final html = artifact.contractArtifactKind == 'html' || artifact.mediaType.toLowerCase().contains('html');
    if (html) {
      if (content != null && content.trim().isNotEmpty) {
        _html = content;
      } else if (artifact.bytes != null && artifact.bytes!.isNotEmpty) {
        _html = utf8.decode(artifact.bytes!, allowMalformed: true);
      }
    }
    _viewerUrl = artifact.remoteViewerUrl ?? artifact.sourceUrl;
  }

  Future<void> _prepareRemote(int seq, LibraryItem detail) async {
    final kind = libraryTypeKey(detail);
    final content = detail.content ?? '';
    final metaType = (detail.metadata['content_type'] ?? detail.metadata['mime'] ?? '').toString().toLowerCase();
    final filename = detail.filename ?? detail.title;
    final ext = libraryExtension(filename);
    final looksHtml = kind == 'webpage' || metaType.contains('html') || ext == 'html' || ext == 'htm';
    if (content.trim().isNotEmpty) {
      if (looksHtml) _html = content;
      return;
    }
    if (kind == 'image' || kind == 'pdf' || kind == 'webpage' || kind == 'dashboard') {
      try {
        final raw = await widget.cloud.libraryRaw(detail.id);
        if (!mounted || seq != _seq) return;
        final type = raw.contentType.toLowerCase();
        if (type.contains('json')) {
          try {
            final parsed = jsonDecode(utf8.decode(raw.bytes, allowMalformed: true));
            if (parsed is Map) {
              final url = parsed['viewer_url'] ?? parsed['url'];
              if (url is String && url.startsWith('http')) {
                _viewerUrl = url;
                return;
              }
              if (parsed['kind'] == 'asset') return;
            }
          } on FormatException {
            // Plain JSON preview falls through to text.
          }
        }
        if (type.startsWith('text/html')) {
          _html = utf8.decode(raw.bytes, allowMalformed: true);
          return;
        }
        _raw = raw;
      } on PengbaoFailure catch (error) {
        if (error.statusCode == 403 || error.statusCode == 404) rethrow;
        _rawProblem = error.message;
      } on Object {
        _rawProblem = '暂时无法读取原始内容';
      }
    }
  }

  String _friendlyError(PengbaoFailure error) => switch (error.statusCode) {
    401 => '登录已失效，请重新登录后再试',
    403 => '没有权限访问这条资料',
    404 => '资料不存在或已被删除',
    _ => error.message,
  };

  String? get _externalUrl {
    for (final candidate in [_viewerUrl, _item.viewerUrl, _item.sourceUrl]) {
      if (candidate != null && candidate.startsWith('http')) return candidate;
    }
    return null;
  }

  Future<void> _openExternal() async {
    final url = _externalUrl;
    if (url == null) return;
    final ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication).catchError((_) => false);
    if (!ok && mounted) showPengbaoBrief(context, '无法打开浏览器');
  }

  Future<void> _retry() => _load();

  Future<void> _syncNow() async {
    setState(() => _loading = true);
    try {
      await widget.cloud.syncTaskArtifacts();
    } on Object {
      // The queue row carries the error; the reload below shows it.
    }
    if (!mounted) return;
    final refreshed = widget.cloud.taskArtifacts().where((entry) => 'local:${entry.id}' == _item.id).firstOrNull;
    if (refreshed?.remoteItemId != null) {
      final remote = LibraryItem(
        id: refreshed!.remoteItemId!,
        spaceKind: 'personal',
        spaceName: '个人知识空间',
        resourceType: refreshed.contractResourceType,
        title: refreshed.name,
        description: refreshed.description ?? '任务产物 · ${refreshed.taskTitle}',
        sourceUrl: refreshed.remoteViewerUrl ?? refreshed.sourceUrl ?? '',
        viewerUrl: refreshed.remoteViewerUrl ?? '',
        metadata: {
          'source': 'task_artifact',
          'artifact_id': refreshed.id,
          'task_id': refreshed.taskId,
          'task_title': refreshed.taskTitle,
          'session_id': refreshed.taskId,
          'filename': refreshed.name,
          'artifact_kind': refreshed.contractArtifactKind,
          'mime_type': refreshed.mediaType,
          'content_type': refreshed.mediaType,
          'visibility': refreshed.visibility,
          'shares': refreshed.shares,
          'storage_location': 'cloud',
        },
        updatedAt: refreshed.updatedAt,
      );
      if (mounted) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(builder: (_) => PengbaoLibraryPreviewPage(cloud: widget.cloud, item: remote)),
        );
      }
      return;
    }
    if (mounted) await _load();
  }

  Future<void> _openShareSheet() async {
    final queue = widget.cloud.taskArtifacts();
    TaskArtifact? localArtifact;
    for (final artifact in queue) {
      if (artifact.remoteItemId == _item.id || artifact.id == _item.artifactId) {
        localArtifact = artifact;
        break;
      }
    }
    final artifactId = localArtifact?.id ?? _item.artifactId;
    if (_item.isTaskArtifact && artifactId != null && artifactId.isNotEmpty) {
      await showAppSheet<void>(
        context,
        isScrollControlled: true,
        builder: (sheet) => _TaskArtifactShareSheet(
          cloud: widget.cloud,
          item: _item,
          artifactId: artifactId,
          localArtifact: localArtifact,
        ),
      );
      return;
    }
    if (_item.spaceId.isEmpty) {
      showPengbaoBrief(context, '该资料未关联可授权的知识空间');
      return;
    }
    await showAppSheet<void>(
      context,
      isScrollControlled: true,
      builder: (sheet) => _LibraryShareSheet(cloud: widget.cloud, spaceId: _item.spaceId, spaceName: _item.spaceName),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final item = _item;
    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
              child: Row(
                children: [
                  IconButton(
                    key: const ValueKey('library-detail-back'),
                    tooltip: '返回资料库',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(AppIcons.back),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          item.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          '${librarySourceLabel(item)} · ${libraryStorageLabel(item)} · ${formatLibraryTime(item.updatedAt)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                        ),
                      ],
                    ),
                  ),
                  if ((item.local || item.canManage) && (item.isTaskArtifact || (!item.local && item.spaceId.isNotEmpty)))
                    IconButton(
                      key: const ValueKey('library-share'),
                      tooltip: '授权共享',
                      onPressed: _openShareSheet,
                      icon: const Icon(AppIcons.share, size: 21),
                    ),
                  if (_externalUrl != null)
                    IconButton(
                      key: const ValueKey('library-open-external'),
                      tooltip: '在浏览器打开',
                      onPressed: _openExternal,
                      icon: const Icon(AppIcons.openExternal, size: 21),
                    ),
                ],
              ),
            ),
            if (item.local)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 12, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        libraryStatusLabel(item) == '同步失败'
                            ? '同步失败${item.error != null && item.error!.isNotEmpty ? '：${item.error}' : ''}'
                            : '任务产物已保存在本机，同步到鹏宝数智知识库后所有设备可见',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: item.localStatus == TaskArtifactStatus.failed ? colors.warning : colors.textTertiary,
                        ),
                      ),
                    ),
                    if (item.localStatus != TaskArtifactStatus.synced)
                      TextButton(
                        key: const ValueKey('library-sync-retry'),
                        onPressed: _loading ? null : _syncNow,
                        child: Text(item.localStatus == TaskArtifactStatus.failed ? '重试同步' : '立即同步'),
                      ),
                  ],
                ),
              ),
            Expanded(child: _body(context, theme, colors)),
          ],
        ),
      ),
    );
  }

  Widget _body(BuildContext context, ThemeData theme, DshColors colors) {
    if (_error != null) {
      final denied = _errorStatus == 403 || _errorStatus == 401;
      return Center(
        key: const ValueKey('library-preview-error'),
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(denied ? AppIcons.lock : AppIcons.error, size: 40, color: colors.textTertiary),
              const SizedBox(height: 12),
              Text(_error!, textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(
                denied ? '请确认当前账号是否有权访问该资料或知识空间。' : '请检查网络后重试。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary, height: 1.5),
              ),
              const SizedBox(height: 16),
              FilledButton(
                key: const ValueKey('library-preview-retry'),
                onPressed: _retry,
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    if (_loading && !_detailLoaded) {
      return const Center(child: CircularProgressIndicator());
    }
    final item = _item;
    final kind = libraryTypeKey(item);
    final content = item.content;
    final raw = _raw;
    if (_html case final html?) {
      return _HtmlPreview(html: html, title: item.title, fallbackUrl: _externalUrl);
    }
    if (raw != null && (kind == 'image' || raw.contentType.startsWith('image/'))) {
      return _ImagePreview(bytes: raw.bytes, title: item.title);
    }
    // A local artifact's content without a known kind (e.g. Markdown report).
    if (item.local && content != null && content.trim().isNotEmpty) {
      return _TextPreview(text: content, markdown: kind == 'note' || kind == 'report');
    }
    if (kind == 'pdf') {
      return _PdfPreview(
        item: item,
        bytes: raw?.bytes,
        rawProblem: _rawProblem,
        onOpenExternal: _externalUrl == null ? null : _openExternal,
      );
    }
    if (kind == 'webpage' || kind == 'dashboard') {
      final url = _externalUrl;
      if (url != null) {
        return _UrlPreview(url: url, title: item.title, onOpenExternal: _openExternal);
      }
    }
    if (content != null && content.trim().isNotEmpty) {
      return _TextPreview(text: content, markdown: kind == 'note' || kind == 'report');
    }
    if (raw != null && (raw.contentType.startsWith('text/') || raw.contentType.contains('json'))) {
      return _TextPreview(text: utf8.decode(raw.bytes, allowMalformed: true), markdown: false);
    }
    return _InfoPreview(item: item, rawProblem: _rawProblem, onOpenExternal: _externalUrl == null ? null : _openExternal);
  }
}

class _HtmlPreview extends StatelessWidget {
  const _HtmlPreview({required this.html, required this.title, this.fallbackUrl});

  final String html;
  final String title;
  final String? fallbackUrl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    if (dshAppWebViewSupported) {
      return _LibraryWebView(html: html, url: null, title: title);
    }
    return ListView(
      key: const ValueKey('library-preview-html'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.04),
            borderRadius: BorderRadius.circular(14),
          ),
          child: SelectableText(html, style: theme.textTheme.bodySmall?.copyWith(height: 1.5)),
        ),
        if (fallbackUrl != null) ...[
          const SizedBox(height: 12),
          Text(
            '当前设备以轻量方式展示网页内容，可在系统浏览器打开完整页面。',
            style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary, height: 1.5),
          ),
        ],
      ],
    );
  }
}

class _UrlPreview extends StatelessWidget {
  const _UrlPreview({required this.url, required this.title, required this.onOpenExternal});

  final String url;
  final String title;
  final VoidCallback onOpenExternal;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    if (dshAppWebViewSupported) {
      return _LibraryWebView(html: null, url: Uri.parse(url), title: title);
    }
    return ListView(
      key: const ValueKey('library-preview-url'),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      children: [
        Icon(AppIcons.article, size: 40, color: theme.colorScheme.primary),
        const SizedBox(height: 12),
        Text(title, textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        SelectableText(url, textAlign: TextAlign.center, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.primary)),
        const SizedBox(height: 16),
        Center(
          child: FilledButton.icon(
            key: const ValueKey('library-preview-open-browser'),
            onPressed: onOpenExternal,
            icon: const Icon(AppIcons.openExternal, size: 18),
            label: const Text('在浏览器打开'),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          '当前设备以轻量方式展示网页，可切换到系统浏览器查看完整页面。',
          textAlign: TextAlign.center,
          style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary, height: 1.5),
        ),
      ],
    );
  }
}

class _LibraryWebView extends StatefulWidget {
  const _LibraryWebView({required this.html, required this.url, required this.title});

  final String? html;
  final Uri? url;
  final String title;

  @override
  State<_LibraryWebView> createState() => _LibraryWebViewState();
}

class _LibraryWebViewState extends State<_LibraryWebView> {
  WebViewController? _controller;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    final controller = WebViewController()
      ..setJavaScriptMode(widget.html != null ? JavaScriptMode.disabled : JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onWebResourceError: (_) {
            if (mounted) setState(() => _failed = true);
          },
        ),
      );
    final html = widget.html;
    if (html != null) {
      unawaited(controller.loadHtmlString(html, baseUrl: 'https://data.ecombus.net'));
    } else if (widget.url case final url?) {
      unawaited(controller.loadRequest(url));
    }
    _controller = controller;
  }

  @override
  void dispose() {
    _controller = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller != null && !_failed) return WebViewWidget(controller: controller);
    return _HtmlPreview(html: widget.html ?? widget.url?.toString() ?? '', title: widget.title);
  }
}

class _ImagePreview extends StatelessWidget {
  const _ImagePreview({required this.bytes, required this.title});

  final Uint8List bytes;
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return ListView(
      key: const ValueKey('library-preview-image'),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      children: [
        Container(
          constraints: const BoxConstraints(minHeight: 240),
          decoration: BoxDecoration(color: theme.colorScheme.onSurface.withValues(alpha: 0.04), borderRadius: BorderRadius.circular(16)),
          clipBehavior: Clip.antiAlias,
          child: InteractiveViewer(
            maxScale: 4,
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(AppIcons.imageBroken, size: 36, color: colors.textTertiary),
                    const SizedBox(height: 8),
                    Text(title, textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          '双指缩放查看图片',
          textAlign: TextAlign.center,
          style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
        ),
      ],
    );
  }
}

class _TextPreview extends StatelessWidget {
  const _TextPreview({required this.text, required this.markdown});

  final String text;
  final bool markdown;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (markdown) {
      return SingleChildScrollView(
        key: const ValueKey('library-preview-markdown'),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: MarkdownBody(text: text, selectable: true),
      );
    }
    return SingleChildScrollView(
      key: const ValueKey('library-preview-text'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      child: SelectableText(text, style: theme.textTheme.bodyMedium?.copyWith(height: 1.6)),
    );
  }
}

class _PdfPreview extends StatelessWidget {
  const _PdfPreview({required this.item, this.bytes, this.rawProblem, this.onOpenExternal});

  final LibraryItem item;
  final Uint8List? bytes;
  final String? rawProblem;
  final VoidCallback? onOpenExternal;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final size = bytes?.length;
    return ListView(
      key: const ValueKey('library-preview-pdf'),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      children: [
        Icon(AppIcons.pdf, size: 46, color: theme.colorScheme.primary),
        const SizedBox(height: 12),
        Text(item.title, textAlign: TextAlign.center, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text(
          [if (size != null) _formatBytes(size), 'PDF 文档', libraryStorageLabel(item)].join(' · '),
          textAlign: TextAlign.center,
          style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
        ),
        const SizedBox(height: 16),
        Text(
          onOpenExternal != null
              ? 'PDF 已在手机内生成预览，点击下方按钮交给系统浏览器或平台查看器打开。'
              : 'PDF 已同步到云端知识库，可在网页端查看完整内容。',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
        ),
        if (rawProblem != null) ...[
          const SizedBox(height: 8),
          Text(rawProblem!, textAlign: TextAlign.center, style: theme.textTheme.labelSmall?.copyWith(color: colors.warning)),
        ],
        if (onOpenExternal != null) ...[
          const SizedBox(height: 16),
          Center(
            child: FilledButton.icon(
              key: const ValueKey('library-preview-open-browser'),
              onPressed: onOpenExternal,
              icon: const Icon(AppIcons.openExternal, size: 18),
              label: const Text('在浏览器打开'),
            ),
          ),
        ],
      ],
    );
  }
}

class _InfoPreview extends StatelessWidget {
  const _InfoPreview({required this.item, this.rawProblem, this.onOpenExternal});

  final LibraryItem item;
  final String? rawProblem;
  final VoidCallback? onOpenExternal;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return ListView(
      key: const ValueKey('library-preview-info'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      children: [
        Icon(libraryKindIcon(libraryTypeKey(item)), size: 44, color: theme.colorScheme.primary),
        const SizedBox(height: 12),
        if (item.description.isNotEmpty) ...[
          Text(item.description, style: theme.textTheme.bodyMedium?.copyWith(height: 1.5)),
          const SizedBox(height: 12),
        ],
        _InfoRow(label: '来源', value: librarySourceLabel(item)),
        _InfoRow(label: '存储位置', value: libraryStorageLabel(item)),
        _InfoRow(label: '更新时间', value: formatLibraryTime(item.updatedAt)),
        if (libraryStatusLabel(item).isNotEmpty) _InfoRow(label: '状态', value: libraryStatusLabel(item)),
        if (item.spaceName.isNotEmpty) _InfoRow(label: '知识空间', value: item.spaceName),
        if (item.error != null && item.error!.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(item.error!, style: theme.textTheme.bodySmall?.copyWith(color: colors.warning)),
        ],
        if (rawProblem != null) ...[
          const SizedBox(height: 10),
          Text(rawProblem!, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
        ],
        if (onOpenExternal != null) ...[
          const SizedBox(height: 16),
          Center(
            child: FilledButton.icon(
              key: const ValueKey('library-preview-open-browser'),
              onPressed: onOpenExternal,
              icon: const Icon(AppIcons.openExternal, size: 18),
              label: const Text('在浏览器打开'),
            ),
          ),
        ],
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 76, child: Text(label, style: theme.textTheme.labelMedium?.copyWith(color: colors.textTertiary))),
          Expanded(child: Text(value, style: theme.textTheme.bodyMedium)),
        ],
      ),
    );
  }
}

IconData libraryKindIcon(String kind) => switch (kind) {
  'image' => AppIcons.image,
  'pdf' => AppIcons.pdf,
  'webpage' || 'dashboard' => AppIcons.article,
  'spreadsheet' => AppIcons.spreadsheet,
  'report' => AppIcons.summary,
  'document' || 'note' => AppIcons.document,
  _ => AppIcons.file,
};

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}

class _TaskArtifactShareSheet extends StatefulWidget {
  const _TaskArtifactShareSheet({
    required this.cloud,
    required this.item,
    required this.artifactId,
    this.localArtifact,
  });

  final PengbaoCloud cloud;
  final LibraryItem item;
  final String artifactId;
  final TaskArtifact? localArtifact;

  @override
  State<_TaskArtifactShareSheet> createState() => _TaskArtifactShareSheetState();
}

class _TaskArtifactShareSheetState extends State<_TaskArtifactShareSheet> {
  final _target = TextEditingController();
  final _label = TextEditingController();
  late String _visibility;
  late List<Map<String, dynamic>> _shares;
  late TaskArtifact? _artifact;
  String _type = 'user';
  bool _busy = false;
  String? _error;
  String? _note;

  @override
  void initState() {
    super.initState();
    _artifact = widget.localArtifact;
    _visibility = _artifact?.visibility ?? widget.item.visibility;
    _shares = [
      for (final share in _artifact?.shares ?? widget.item.shares) Map<String, dynamic>.from(share),
    ];
  }

  @override
  void dispose() {
    _target.dispose();
    _label.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _note = null;
    });
    try {
      final remoteItemId = widget.item.id.startsWith('local:') ? null : widget.item.id;
      if (_artifact != null) {
        final updated = await widget.cloud.updateTaskArtifactSharing(
          widget.artifactId,
          visibility: _visibility,
          shares: _shares,
          itemId: remoteItemId,
        );
        if (!mounted) return;
        setState(() {
          _busy = false;
          if (updated != null) {
            _artifact = updated;
            _visibility = updated.visibility;
            _shares = [for (final share in updated.shares) Map<String, dynamic>.from(share)];
            if (updated.status != TaskArtifactStatus.synced) {
              _note = '本地产物尚未同步到云端，授权设置会在同步后生效。';
            } else if (updated.sharingDirty) {
              _error = updated.error ?? '授权设置已保存在本机，稍后自动同步。';
            } else {
              _note = '权限已保存';
            }
          } else {
            _note = '权限已保存';
          }
        });
      } else {
        await widget.cloud.updateTaskArtifactSharing(
          widget.artifactId,
          visibility: _visibility,
          shares: _shares,
          itemId: remoteItemId,
        );
        if (!mounted) return;
        setState(() {
          _busy = false;
          _note = '权限已保存';
        });
      }
    } on PengbaoFailure catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.message;
      });
    }
  }

  Future<void> _addGrant() async {
    if (_busy) return;
    final needsTarget = _type != 'link';
    final target = _target.text.trim();
    if (needsTarget && target.isEmpty) {
      setState(() => _error = '请填写授权对象标识');
      return;
    }
    final grant = <String, dynamic>{
      'share_type': _type,
      if (needsTarget) 'target_id': target,
      'label': _label.text.trim(),
    };
    var visibility = _visibility;
    if (visibility == 'private') visibility = _type == 'link' ? 'public' : 'shared';
    setState(() {
      _shares = [..._shares, grant];
      _visibility = visibility;
      _target.clear();
      _label.clear();
    });
    await _save();
  }

  Future<void> _removeGrant(int index) async {
    if (_busy || index < 0 || index >= _shares.length) return;
    final next = [..._shares]..removeAt(index);
    final visibility = next.isEmpty && _visibility != 'private' ? 'private' : _visibility;
    setState(() {
      _shares = next;
      _visibility = visibility;
    });
    await _save();
  }

  Future<void> _changeVisibility(String? value) async {
    if (value == null || _busy || value == _visibility) return;
    setState(() {
      _visibility = value;
      if (value == 'private') _shares = [];
    });
    await _save();
  }

  String _shareTypeLabel(String type) => switch (type) {
    'user' => '同事',
    'team' => '团队',
    'organization' => '组织',
    'link' => '链接分享',
    _ => type,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final localPending = _artifact != null && _artifact!.status != TaskArtifactStatus.synced;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            const SheetTitleBar('授权与可见范围'),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('默认仅自己可见，可授权给同事或团队。'),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: DropdownButtonFormField<String>(
                key: const ValueKey('library-share-visibility'),
                initialValue: _visibility,
                decoration: const InputDecoration(labelText: '可见范围', isDense: true),
                items: const [
                  DropdownMenuItem(value: 'private', child: Text('仅自己可见')),
                  DropdownMenuItem(value: 'shared', child: Text('授权同事 / 团队')),
                  DropdownMenuItem(value: 'public', child: Text('公开链接')),
                ],
                onChanged: _changeVisibility,
              ),
            ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: DropdownButtonFormField<String>(
                  key: const ValueKey('library-share-type'),
                  initialValue: _type,
                  decoration: const InputDecoration(labelText: '授权类型', isDense: true),
                  items: const [
                    DropdownMenuItem(value: 'user', child: Text('同事')),
                    DropdownMenuItem(value: 'team', child: Text('团队')),
                    DropdownMenuItem(value: 'organization', child: Text('组织')),
                    DropdownMenuItem(value: 'link', child: Text('链接分享')),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => _type = value);
                  },
                ),
              ),
              if (_type != 'link')
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                  child: TextField(
                    key: const ValueKey('library-share-target'),
                    controller: _target,
                    decoration: const InputDecoration(labelText: '授权对象', hintText: '同事 ID / 团队标识', isDense: true),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: TextField(
                  key: const ValueKey('library-share-label'),
                  controller: _label,
                  decoration: const InputDecoration(labelText: '备注（可选）', isDense: true),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                child: FilledButton(
                  key: const ValueKey('library-share-create'),
                  onPressed: _busy ? null : _addGrant,
                  child: Text(_busy ? '处理中…' : '添加授权'),
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                child: Text(_error!, style: theme.textTheme.labelSmall?.copyWith(color: colors.warning)),
              ),
            if (_note != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                child: Text(_note!, key: const ValueKey('library-share-note'), style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
              ),
            if (localPending)
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 4, 20, 4),
                child: Text('本地产物尚未同步到云端，授权设置会在同步后生效。'),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
              child: Text('当前授权（${_shares.length}）', style: AppType.eyebrow(color: colors.textTertiary)),
            ),
            if (_shares.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                child: Text('暂无授权对象，当前仅自己可见。', style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary)),
              )
            else
              for (var index = 0; index < _shares.length; index++)
                ListTile(
                  key: ValueKey('library-share-row-$index'),
                  dense: true,
                  title: Text(
                    '${_shareTypeLabel(_shares[index]['share_type']?.toString() ?? '')}${_shares[index]['label'] != null && _shares[index]['label'].toString().isNotEmpty ? ' · ${_shares[index]['label']}' : ''}',
                  ),
                  subtitle: Text(_shares[index]['target_id']?.toString() ?? ''),
                  trailing: TextButton(
                    key: ValueKey('library-share-revoke-$index'),
                    onPressed: _busy ? null : () => unawaited(_removeGrant(index)),
                    child: const Text('移除'),
                  ),
                ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
              child: Text(
                '授权后，对方可在团队资料与平台知识库中查看该产物。',
                style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary, height: 1.5),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LibraryShareSheet extends StatefulWidget {
  const _LibraryShareSheet({required this.cloud, required this.spaceId, required this.spaceName});

  final PengbaoCloud cloud;
  final String spaceId;
  final String spaceName;

  @override
  State<_LibraryShareSheet> createState() => _LibraryShareSheetState();
}

class _LibraryShareSheetState extends State<_LibraryShareSheet> {
  final _target = TextEditingController();
  final _label = TextEditingController();
  final _password = TextEditingController();
  List<LibraryShare> _shares = const [];
  String _type = 'user';
  bool _loading = true;
  bool _busy = false;
  String? _error;
  LibraryShare? _created;

  @override
  void initState() {
    super.initState();
    unawaited(_loadShares());
  }

  @override
  void dispose() {
    _target.dispose();
    _label.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _loadShares() async {
    if (mounted) setState(() => _loading = true);
    try {
      final shares = await widget.cloud.listLibraryShares(widget.spaceId);
      if (!mounted) return;
      setState(() {
        _shares = shares;
        _loading = false;
        _error = null;
      });
    } on PengbaoFailure catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  Future<void> _create() async {
    if (_busy) return;
    final needsTarget = _type == 'user' || _type == 'organization' || _type == 'team';
    final target = _target.text.trim();
    if (needsTarget && target.isEmpty) {
      setState(() => _error = '请填写授权对象标识');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _created = null;
    });
    try {
      final created = await widget.cloud.createLibraryShare(
        widget.spaceId,
        shareType: _type,
        targetId: needsTarget ? target : null,
        label: _label.text.trim(),
        password: _type == 'link' && _password.text.trim().isNotEmpty ? _password.text.trim() : null,
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _created = created;
        _target.clear();
        _label.clear();
        _password.clear();
      });
      await _loadShares();
      if (mounted) setState(() => _created = created);
    } on PengbaoFailure catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.message;
      });
    }
  }

  Future<void> _revoke(LibraryShare share) async {
    if (_busy || share.id.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.cloud.revokeLibraryShare(widget.spaceId, share.id);
      if (!mounted) return;
      await _loadShares();
    } on PengbaoFailure catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetTitleBar('授权共享 · ${widget.spaceName.isEmpty ? '知识空间' : widget.spaceName}'),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('新资料默认仅自己可见；这里的授权作用于整个知识空间，按指定用户、团队 / 组织、项目成员或链接授予只读访问。'),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(_error!, style: theme.textTheme.labelSmall?.copyWith(color: colors.warning)),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: DropdownButtonFormField<String>(
                key: const ValueKey('library-share-type'),
                initialValue: _type,
                decoration: const InputDecoration(labelText: '授权类型', isDense: true),
                items: const [
                  DropdownMenuItem(value: 'user', child: Text('指定用户')),
                  DropdownMenuItem(value: 'organization', child: Text('团队 / 组织')),
                  DropdownMenuItem(value: 'project_members', child: Text('项目成员')),
                  DropdownMenuItem(value: 'link', child: Text('链接分享')),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _type = value);
                },
              ),
            ),
            if (_type == 'user' || _type == 'organization')
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: TextField(
                  key: const ValueKey('library-share-target'),
                  controller: _target,
                  decoration: const InputDecoration(labelText: '授权对象', hintText: '用户 ID 或组织 / 团队标识', isDense: true),
                ),
              ),
            if (_type == 'link')
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: TextField(
                  key: const ValueKey('library-share-password'),
                  controller: _password,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: '链接访问密码（可选）', isDense: true),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: TextField(
                key: const ValueKey('library-share-label'),
                controller: _label,
                decoration: const InputDecoration(labelText: '备注（可选）', isDense: true),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
              child: FilledButton(
                key: const ValueKey('library-share-create'),
                onPressed: _busy ? null : _create,
                child: Text(_busy ? '处理中…' : '授权'),
              ),
            ),
            if (_created?.shareUrl != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: SelectableText(
                  '链接已创建（仅展示一次）：${_created!.shareUrl}',
                  key: const ValueKey('library-share-created'),
                  style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.primary),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
              child: Text('当前授权（${_shares.length}）', style: AppType.eyebrow(color: colors.textTertiary)),
            ),
            if (_loading)
              const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
            else if (_shares.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                child: Text('暂无授权，默认仅自己可见。', style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary)),
              )
            else
              for (final share in _shares)
                ListTile(
                  key: ValueKey('library-share-row-${share.id}'),
                  dense: true,
                  title: Text(share.label.isEmpty ? share.typeLabel : '${share.typeLabel} · ${share.label}'),
                  subtitle: Text(
                    [if (share.targetId != null && share.targetId!.isNotEmpty) share.targetId!, if (share.hasPassword) '密码保护'].join(' · '),
                  ),
                  trailing: TextButton(
                    key: ValueKey('library-share-revoke-${share.id}'),
                    onPressed: _busy ? null : () => unawaited(_revoke(share)),
                    child: const Text('撤销'),
                  ),
                ),
          ],
        ),
      ),
    );
  }
}

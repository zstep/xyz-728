import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../links/system_browser.dart';
import '../../pengbao/pengbao_computer.dart';
import '../../pengbao/pengbao_service.dart';
import '../../state/artifacts.dart' show resolveWorkspaceLink;
import '../chat/render/markdown_body.dart' show MarkdownBody;
import '../chat/render/markdown_image.dart' show markdownImageBuilder;
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_feedback.dart';
import 'pengbao_library_preview.dart';
import 'pengbao_library_reader.dart';
import 'pengbao_library_set_page.dart';
import 'pengbao_session.dart';

/// The connected computer a history message belongs to, when the phone is
/// viewing a same-account computer session rather than a cloud chat.
class PengbaoMessageRemote {
  const PengbaoMessageRemote({required this.computer, this.sessionId});

  final PengbaoComputer computer;
  final String? sessionId;

  String? get cwd {
    final id = sessionId;
    if (id == null) return null;
    for (final session in computer.sessions) {
      if (session.sessionId == id) return session.cwd;
    }
    return null;
  }

  DshClient? get client => computer.ready ? computer.client : null;
}

typedef PengbaoFileLoad = Future<({Uint8List bytes, String? contentType})> Function();

/// One file opened from a chat message or a library reference. Supported
/// formats preview in the app; anything else says why and hands the staged
/// bytes to the system default app.
class PengbaoFilePreviewPage extends StatefulWidget {
  const PengbaoFilePreviewPage({
    super.key,
    required this.name,
    this.mediaType,
    required this.load,
    this.sourceLabel,
    this.copyPath,
    this.allowSystemOpen = true,
  });

  final String name;
  final String? mediaType;
  final PengbaoFileLoad load;
  final String? sourceLabel;

  /// A path on the connected computer shown when its bytes cannot be fetched.
  final String? copyPath;
  final bool allowSystemOpen;

  @override
  State<PengbaoFilePreviewPage> createState() => _PengbaoFilePreviewPageState();
}

class _PengbaoFilePreviewPageState extends State<PengbaoFilePreviewPage> {
  Uint8List? _bytes;
  String? _contentType;
  Widget? _preview;
  String? _previewProblem;
  Object? _error;
  bool _loading = true;
  bool _systemBusy = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      _bytes = null;
      _contentType = null;
      _preview = null;
      _previewProblem = null;
    });
    try {
      final result = await widget.load();
      if (!mounted || generation != _generation) return;
      final name = widget.name;
      final mime = pengbaoFileMime(name, result.contentType ?? widget.mediaType);
      Widget? preview;
      String? problem;
      if (result.bytes.isEmpty) {
        problem = '文件内容为空';
      } else {
        try {
          preview = await readPengbaoFile(
            name,
            result.bytes,
            contentType: result.contentType ?? widget.mediaType,
          );
        } catch (error) {
          problem = pengbaoFileErrorText(error);
        }
      }
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _bytes = result.bytes;
        _contentType = mime;
        _preview = preview;
        _previewProblem = problem;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  Future<void> _systemOpen() async {
    final bytes = _bytes;
    if (bytes == null || bytes.isEmpty || _systemBusy) return;
    setState(() => _systemBusy = true);
    try {
      await openPengbaoFileBytes(
        name: widget.name,
        contentType: _contentType ?? widget.mediaType,
        bytes: bytes,
      );
    } catch (error) {
      if (mounted) showPengbaoBrief(context, pengbaoFileErrorText(error));
    } finally {
      if (mounted) setState(() => _systemBusy = false);
    }
  }

  Future<void> _copyPath() async {
    final path = widget.copyPath;
    if (path == null) return;
    await Clipboard.setData(ClipboardData(text: path));
    if (mounted) showPengbaoBrief(context, '已复制文件路径');
  }

  Widget _errorBody(Object error) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(AppIcons.file, size: 38, color: colors.textTertiary),
            const SizedBox(height: 12),
            Text(
              '无法打开文件',
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              pengbaoFileErrorText(error),
              key: const ValueKey('pengbao-file-error'),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary, height: 1.5),
            ),
            if (widget.copyPath case final path?) ...[
              const SizedBox(height: 12),
              SelectableText(
                path,
                key: const ValueKey('pengbao-file-path'),
                textAlign: TextAlign.center,
                style: const TextStyle(fontFamily: AppType.monoFamily, fontSize: 12),
              ),
              TextButton.icon(
                key: const ValueKey('pengbao-file-copy-path'),
                onPressed: _copyPath,
                icon: const Icon(AppIcons.copy, size: 16),
                label: const Text('复制文件路径'),
              ),
            ],
            const SizedBox(height: 12),
            FilledButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      ),
    );
  }

  Widget _unsupportedBody() {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final canOpen = widget.allowSystemOpen && _bytes != null && _bytes!.isNotEmpty;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(AppIcons.file, size: 42, color: colors.textTertiary),
            const SizedBox(height: 12),
            Text(
              _previewProblem ?? '该格式暂不支持在应用内预览',
              key: const ValueKey('pengbao-file-unsupported'),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            if (canOpen) ...[
              Text(
                '可用系统默认程序打开此文件',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary),
              ),
              const SizedBox(height: 16),
              FilledButton(
                key: const ValueKey('pengbao-file-system-open'),
                onPressed: _systemBusy ? null : _systemOpen,
                child: const Text('用系统默认程序打开'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    final Widget body;
    if (_loading) {
      body = Center(
        child: Column(
          key: const ValueKey('pengbao-file-loading'),
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 12),
            Text('正在加载 ${widget.name}…'),
          ],
        ),
      );
    } else if (_error case final error?) {
      body = _errorBody(error);
    } else if (_preview case final preview?) {
      body = preview;
    } else {
      body = _unsupportedBody();
    }
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(key: ValueKey('pengbao-file-back')),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (widget.sourceLabel case final source?)
              Text(source, style: Theme.of(context).textTheme.labelSmall),
          ],
        ),
        actions: [
          if (widget.allowSystemOpen && bytes != null && bytes.isNotEmpty)
            IconButton(
              key: const ValueKey('pengbao-file-system'),
              tooltip: '用系统默认程序打开',
              icon: const Icon(AppIcons.openWith),
              onPressed: _systemBusy ? null : _systemOpen,
            ),
        ],
      ),
      body: SafeArea(child: body),
    );
  }
}

/// An inline Markdown image hosted on the Pengbao site, loaded with the
/// account token instead of a bare network URL.
class PengbaoCloudImage extends StatelessWidget {
  const PengbaoCloudImage({
    super.key,
    required this.cloud,
    required this.file,
    this.name,
    this.width,
    this.height,
  });

  final PengbaoCloud cloud;
  final Map<String, dynamic> file;
  final String? name;
  final double? width;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final displayName = name ?? pengbaoAttachmentName(file);
    return _FileImageCard(
      name: displayName,
      cacheKey: cloud.attachmentCacheKey(file),
      acquire: () => cloud.loadAttachment(file),
      sourceLabel: '云端图片',
      width: width,
      height: height,
      keyPrefix: 'pengbao-cloud-image',
    );
  }
}

String _remoteImageCacheKey(PengbaoMessageRemote? remote, String kind, String identity) =>
    'remote:${identityHashCode(remote?.computer)}:${remote?.sessionId ?? ''}:$kind:$identity';

/// Inline Markdown image loaded over the relay for a connected computer.
Widget _remoteImageCard({
  required String name,
  required PengbaoFileLoad load,
  required String cacheKey,
  String? copyPath,
  double? width,
  double? height,
}) => _FileImageCard(
  name: name,
  cacheKey: cacheKey,
  acquire: () => PengbaoAttachmentCache.shared.acquire(
    cacheKey,
    (abort) async => load(),
    maxBytes: maxPengbaoFileBytes,
  ),
  sourceLabel: '电脑图片',
  copyPath: copyPath,
  width: width,
  height: height,
  keyPrefix: 'pengbao-remote-image',
);

class _FileImageCard extends StatefulWidget {
  const _FileImageCard({
    required this.name,
    required this.acquire,
    required this.sourceLabel,
    required this.keyPrefix,
    this.cacheKey,
    this.copyPath,
    this.width,
    this.height,
  });

  final String name;
  final PengbaoAttachmentLoad Function() acquire;
  final String? cacheKey;
  final String sourceLabel;
  final String keyPrefix;
  final String? copyPath;
  final double? width;
  final double? height;

  @override
  State<_FileImageCard> createState() => _FileImageCardState();
}

class _FileImageCardState extends State<_FileImageCard> {
  PengbaoAttachmentLoad? _handle;
  Uint8List? _bytes;
  String? _mediaType;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _bind(initial: true);
  }

  @override
  void didUpdateWidget(_FileImageCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cacheKey != widget.cacheKey || oldWidget.name != widget.name) {
      _handle?.release();
      _handle = null;
      _bytes = null;
      _mediaType = null;
      _error = null;
      _bind(initial: true);
    }
  }

  @override
  void dispose() {
    _handle?.release();
    _handle = null;
    super.dispose();
  }

  void _bind({bool initial = false}) {
    final key = widget.cacheKey;
    final cached = key == null ? null : PengbaoAttachmentCache.shared.peek(key);
    if (cached != null) {
      _bytes = cached.bytes;
      _mediaType = cached.contentType;
      return;
    }
    _startLoad(initial: initial);
  }

  void _load() {
    final key = widget.cacheKey;
    if (key != null) PengbaoAttachmentCache.shared.evict(key);
    _handle?.release();
    _handle = null;
    setState(() {
      _bytes = null;
      _mediaType = null;
      _error = null;
    });
    _startLoad();
  }

  void _startLoad({bool initial = false}) {
    final PengbaoAttachmentLoad handle;
    try {
      handle = widget.acquire();
    } on Object catch (error) {
      if (initial) {
        _error = error;
      } else {
        setState(() => _error = error);
      }
      return;
    }
    _handle = handle;
    handle.future.then(
      (value) {
        if (!mounted || !identical(_handle, handle)) return;
        setState(() {
          _bytes = value.bytes;
          _mediaType = value.contentType;
          _error = null;
        });
      },
      onError: (Object error) {
        if (!mounted || !identical(_handle, handle)) return;
        setState(() => _error = error);
      },
    );
  }

  void _open() {
    final bytes = _bytes;
    if (bytes == null) return;
    final mediaType = _mediaType;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PengbaoFilePreviewPage(
            name: widget.name,
            mediaType: mediaType,
            sourceLabel: widget.sourceLabel,
            copyPath: widget.copyPath,
            load: () async => (bytes: bytes, contentType: mediaType),
          ),
        ),
      ),
    );
  }

  Widget _frame(Widget child) => ConstrainedBox(
    constraints: BoxConstraints(
      maxWidth: widget.width ?? 260,
      maxHeight: widget.height ?? 360,
      minWidth: 120,
      minHeight: 80,
    ),
    child: ClipRRect(borderRadius: BorderRadius.circular(12), child: child),
  );

  Widget _failed(String name, String message) {
    final theme = Theme.of(context);
    return GestureDetector(
      key: ValueKey('${widget.keyPrefix}-error-$name'),
      onTap: _load,
      child: Container(
        width: 240,
        padding: const EdgeInsets.all(12),
        decoration: ShapeDecoration(
          color: theme.colorScheme.onSurface.withValues(alpha: 0.06),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child: Row(
          children: [
            Icon(AppIcons.imageBroken, size: 22, color: DshColors.of(context).textTertiary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelLarge),
                  Text(message, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelSmall),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Decode the inline card at the physical size it is drawn instead of the
  /// full original (a 12 MP photo is ~48 MB RGBA decoded). The full preview
  /// page decodes its own viewport-sized copy.
  ImageProvider _thumbnail(Uint8List bytes) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final width = ((widget.width ?? 260) * dpr).round().clamp(1, 4096);
    final height = ((widget.height ?? 360) * dpr).round().clamp(1, 4096);
    return ResizeImage(MemoryImage(bytes), width: width, height: height, policy: ResizeImagePolicy.fit);
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.name;
    final bytes = _bytes;
    if (bytes != null) {
      return GestureDetector(
        key: ValueKey('${widget.keyPrefix}-$name'),
        onTap: _open,
        child: _frame(
          Image(
            image: _thumbnail(bytes),
            fit: BoxFit.contain,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => _failed(name, '图片无法显示，点击重试'),
          ),
        ),
      );
    }
    if (_error case final error?) {
      return _failed(name, '图片加载失败：${pengbaoFileErrorText(error)}');
    }
    return _frame(
      Container(
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.05),
        alignment: Alignment.center,
        child: const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
      ),
    );
  }
}

class _PengbaoImageNotice extends StatelessWidget {
  const _PengbaoImageNotice({required this.name, required this.message});

  final String name;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: ValueKey('pengbao-image-notice-$name'),
      constraints: const BoxConstraints(maxWidth: 320),
      padding: const EdgeInsets.all(12),
      decoration: ShapeDecoration(
        color: theme.colorScheme.onSurface.withValues(alpha: 0.06),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(AppIcons.imageBroken, size: 22, color: DshColors.of(context).textTertiary),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelLarge),
                Text(message, style: theme.textTheme.labelSmall),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Map<String, dynamic>? _attachmentById(List<Map<String, dynamic>> files, String id) {
  for (final file in files) {
    if (pengbaoFileIdOf(file) == id) return file;
  }
  return null;
}

String _lastSegment(String value) {
  var target = value.trim();
  try {
    target = Uri.decodeComponent(target);
  } on ArgumentError {
    // Keep the literal path.
  } on FormatException {
    // Keep the literal path.
  }
  final cleaned = target.replaceAll('\\', '/');
  final cut = cleaned.lastIndexOf('/');
  final name = cut < 0 ? cleaned : cleaned.substring(cut + 1);
  return name.isEmpty ? cleaned : name;
}

Map<String, dynamic>? _attachmentByName(List<Map<String, dynamic>> files, String name) {
  final lower = name.toLowerCase();
  if (lower.isEmpty) return null;
  for (final file in files) {
    if (pengbaoAttachmentIsLibraryRef(file)) continue;
    if (pengbaoAttachmentName(file).toLowerCase() == lower) return file;
  }
  return null;
}

String _extForMime(String mime) => switch (libraryMimeType(mime)) {
  'application/pdf' => 'pdf',
  'text/html' => 'html',
  'text/markdown' => 'md',
  'text/plain' => 'txt',
  'text/csv' => 'csv',
  'image/png' => 'png',
  'image/jpeg' || 'image/jpg' => 'jpg',
  'image/gif' => 'gif',
  'image/webp' => 'webp',
  'image/svg+xml' => 'svg',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document' => 'docx',
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' => 'xlsx',
  'application/vnd.openxmlformats-officedocument.presentationml.presentation' => 'pptx',
  _ => '',
};

String? _remoteAttachmentPath(PengbaoMessageRemote remote, Map<String, dynamic> file) {
  final attachmentId = file['attachment_id'];
  final name = file['name'];
  if (attachmentId is! String || attachmentId.isEmpty || name is! String || name.isEmpty) return null;
  final home = remote.client?.mux.generation?.home ?? '';
  if (home.isEmpty) return null;
  final separator = home.contains(r'\') ? r'\' : '/';
  final digest = attachmentId.split(':').last;
  if (digest.length < 2) return null;
  return [home, 'attachments', 'v1', 'files', digest.substring(0, 2), digest, name].join(separator);
}

Future<({Uint8List bytes, String? contentType})> _remoteAttachmentImage(
  PengbaoMessageRemote? remote,
  Map<String, dynamic> file,
  String name,
  String mediaType,
) async {
  if (remote == null) throw const PengbaoFileUnavailable('电脑端暂不支持在手机上打开此图片，请在电脑上查看');
  if (remote.computer.offline) {
    throw const PengbaoFileUnavailable('电脑已离线，无法下载图片，请重新连接电脑后重试');
  }
  final client = remote.client;
  final sessionId = remote.sessionId;
  if (client == null || sessionId == null) {
    throw const PengbaoFileUnavailable('电脑未连接，无法打开图片，请重新连接后重试');
  }
  if (!client.supportsEndpoint('session/attachment')) {
    throw const PengbaoFileUnavailable('电脑端暂不支持在手机上下载图片，请在电脑上查看');
  }
  final raw = file['attachment'];
  final attachment = ImageAttachment.fromJson(
    raw is Map ? raw : {'attachmentId': file['attachment_id'], 'mediaType': mediaType, 'name': name},
  );
  final result = await client.attachment(sessionId, attachment);
  return (bytes: result.bytes, contentType: result.attachment.mediaType);
}

Future<({Uint8List bytes, String? contentType})> _remoteWorkspaceImage(
  PengbaoMessageRemote? remote,
  String path,
) async {
  if (remote == null) throw const PengbaoFileUnavailable('电脑端暂不支持在手机上打开此图片，请在电脑上查看');
  if (remote.computer.offline) {
    throw const PengbaoFileUnavailable('电脑已离线，无法加载图片，请重新连接电脑后重试');
  }
  final client = remote.client;
  final sessionId = remote.sessionId;
  if (client == null || sessionId == null) {
    throw const PengbaoFileUnavailable('电脑未连接，无法加载图片，请重新连接后重试');
  }
  if (path.isEmpty) throw const PengbaoFileUnavailable('该图片地址无法在手机上打开，请在电脑上查看');
  if (!client.canReadFileBytes) {
    throw const PengbaoFileUnavailable('电脑端暂不支持手机读取工作区文件，请在电脑上查看');
  }
  final bytes = await client.readFileBytes(sessionId, path, maxBytes: maxPengbaoFileBytes);
  return (bytes: bytes, contentType: null);
}

/// Opens one attachment shown in a chat history message.
Future<void> openPengbaoAttachment(
  BuildContext context,
  Map<String, dynamic> file,
  PengbaoMessageRemote? remote,
) {
  if (pengbaoAttachmentIsLibraryRef(file)) return openPengbaoLibraryReference(context, file);
  if (pengbaoAttachmentIsRemote(file)) return openPengbaoRemoteAttachment(context, file, remote);
  return openPengbaoChatAttachment(context, file);
}

Future<void> openPengbaoChatAttachment(BuildContext context, Map<String, dynamic> file) async {
  final cloud = PengbaoSession.read(context)?.cloud;
  if (cloud == null) {
    showPengbaoBrief(context, '请登录鹏宝 AI 后重试');
    return;
  }
  if (!pengbaoAttachmentHasSource(file)) {
    showPengbaoBrief(context, '该附件缺少文件地址，无法打开');
    return;
  }
  final name = pengbaoAttachmentName(file);
  final mediaType = pengbaoAttachmentMime(file, name: name);
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PengbaoFilePreviewPage(
        name: name,
        mediaType: mediaType,
        sourceLabel: '云端附件',
        load: () => cloud.attachmentContent(file),
      ),
    ),
  );
}

Future<void> openPengbaoRemoteAttachment(
  BuildContext context,
  Map<String, dynamic> file,
  PengbaoMessageRemote? remote,
) async {
  final name = pengbaoAttachmentName(file);
  final mediaType = pengbaoAttachmentMime(file, name: name);
  final type = (file['type'] ?? '').toString();
  final cloudId = pengbaoFileIdOf(file);
  final cloud = PengbaoSession.read(context)?.cloud;
  if (cloudId != null && cloud != null) {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PengbaoFilePreviewPage(
          name: name,
          mediaType: mediaType,
          sourceLabel: '云端附件',
          load: () => cloud.fileContent(cloudId),
        ),
      ),
    );
    return;
  }
  final copyPath = remote == null ? null : _remoteAttachmentPath(remote, file);
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PengbaoFilePreviewPage(
        name: name,
        mediaType: mediaType,
        sourceLabel: '电脑附件',
        copyPath: copyPath,
        load: () async {
          if (remote == null) {
            throw const PengbaoFileUnavailable('电脑端暂不支持在手机上打开此文件，请在电脑上查看');
          }
          if (remote.computer.offline) {
            throw const PengbaoFileUnavailable('电脑已离线，无法下载此文件，请重新连接电脑后重试');
          }
          final client = remote.client;
          final sessionId = remote.sessionId;
          if (client == null || sessionId == null) {
            throw const PengbaoFileUnavailable('电脑未连接，无法打开此文件，请重新连接后重试');
          }
          if (type == 'remote_image') {
            return _remoteAttachmentImage(remote, file, name, mediaType);
          }
          final path = _remoteAttachmentPath(remote, file);
          if (path == null || !client.canReadFileBytes) {
            throw const PengbaoFileUnavailable('电脑端暂不支持在手机上下载此附件，请在电脑上查看');
          }
          final bytes = await client.readFileBytes(sessionId, path, maxBytes: maxPengbaoFileBytes);
          return (bytes: bytes, contentType: mediaType);
        },
      ),
    ),
  );
}

Future<void> openPengbaoRemoteLink(
  BuildContext context,
  String rawUrl,
  String? path,
  PengbaoMessageRemote remote,
) async {
  final name = _lastSegment(path ?? rawUrl);
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PengbaoFilePreviewPage(
        name: name.isEmpty ? '电脑文件' : name,
        sourceLabel: '电脑文件',
        copyPath: path,
        load: () async {
          if (remote.computer.offline) {
            throw const PengbaoFileUnavailable('电脑已离线，无法打开工作区文件，请重新连接电脑后重试');
          }
          final client = remote.client;
          final sessionId = remote.sessionId;
          if (client == null || sessionId == null) {
            throw const PengbaoFileUnavailable('电脑未连接，无法打开工作区文件，请重新连接后重试');
          }
          if (path == null || path.isEmpty) {
            throw const PengbaoFileUnavailable('该链接不是可打开的电脑文件，请在电脑上查看');
          }
          if (!client.canReadFileBytes) {
            throw const PengbaoFileUnavailable('电脑端暂不支持手机读取工作区文件，请在电脑上打开，或复制路径到电脑查看');
          }
          final bytes = await client.readFileBytes(sessionId, path, maxBytes: maxPengbaoFileBytes);
          return (bytes: bytes, contentType: null);
        },
      ),
    ),
  );
}

Future<void> openPengbaoLibraryReference(BuildContext context, Map<String, dynamic> file) async {
  final session = PengbaoSession.read(context);
  final cloud = session?.cloud;
  if (cloud == null) {
    showPengbaoBrief(context, '请登录鹏宝 AI 后重试');
    return;
  }
  final type = (file['type'] ?? '').toString();
  final name = pengbaoAttachmentName(file);
  if (type == 'webpage') {
    final rawUrl = file['url'] ?? file['source_url'];
    final uri = rawUrl is String ? Uri.tryParse(rawUrl.trim()) : null;
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty) {
      if (!await openBrowserLink(uri) && context.mounted) {
        showPengbaoBrief(context, '无法打开该网页，请稍后重试');
      }
      return;
    }
    showPengbaoBrief(context, '网页引用暂不支持在手机上打开，请在网页端查看');
    return;
  }
  if (type == 'collection') {
    showPengbaoBrief(context, '知识库集合引用暂不支持在手机上打开，请在网页端查看');
    return;
  }
  final rawId = file['id'] ?? file['url'];
  final id = rawId is String && rawId.trim().isNotEmpty ? rawId.trim() : null;
  if (id == null) {
    showPengbaoBrief(context, '该引用缺少资料编号，无法打开');
    return;
  }
  if (type == 'pengbao_set') {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PengbaoLibrarySetPreviewPage(cloud: cloud, setId: id, title: name),
      ),
    );
    return;
  }
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PengbaoLibraryPreviewPage(
        cloud: cloud,
        item: LibraryItem(
          id: id,
          itemId: id,
          title: name,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        ),
      ),
    ),
  );
}

Future<void> _openCloudFileById(
  BuildContext context,
  PengbaoCloud cloud,
  String id,
  String name, {
  Map<String, dynamic>? attachment,
  String? mediaType,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PengbaoFilePreviewPage(
        name: name,
        mediaType: mediaType,
        sourceLabel: '云端文件',
        load: () => attachment != null && pengbaoAttachmentHasSource(attachment)
            ? cloud.attachmentContent(attachment)
            : cloud.fileContent(id),
      ),
    ),
  );
}

Future<void> _openInlineData(BuildContext context, ({Uint8List bytes, String mediaType}) data) async {
  final ext = _extForMime(data.mediaType);
  final name = ext.isEmpty ? '文件' : '文件.$ext';
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PengbaoFilePreviewPage(
        name: name,
        mediaType: data.mediaType,
        sourceLabel: '消息内文件',
        load: () async => (bytes: data.bytes, contentType: data.mediaType),
      ),
    ),
  );
}

/// Tap handling for links in Pengbao chat messages. Returns true when the
/// app handled the link (or showed why it cannot), false to keep the
/// built-in browser handler for ordinary web links.
bool handlePengbaoMessageLink(
  BuildContext context,
  String url, {
  required List<Map<String, dynamic>> attachments,
  PengbaoMessageRemote? remote,
}) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return false;

  final data = pengbaoDecodeDataUri(trimmed);
  if (data != null) {
    unawaited(_openInlineData(context, data));
    return true;
  }

  final session = PengbaoSession.read(context);
  final cloud = session?.cloud;
  final uri = Uri.tryParse(trimmed);
  final scheme = uri?.scheme.toLowerCase() ?? '';
  final absolute = trimmed.startsWith('/') || scheme.isNotEmpty ? trimmed : 'https://$trimmed';
  final fileId = pengbaoFileIdFromUrl(trimmed) ?? pengbaoFileIdFromUrl(absolute);
  if (fileId != null) {
    if (cloud == null) {
      showPengbaoBrief(context, '请登录鹏宝 AI 后重试');
      return true;
    }
    final match = _attachmentById(attachments, fileId);
    final name = match == null ? '文件' : pengbaoAttachmentName(match);
    unawaited(_openCloudFileById(context, cloud, fileId, name, attachment: match));
    return true;
  }

  if (uri != null && libraryLinkToken(uri) != null) {
    if (session == null) {
      showPengbaoBrief(context, '请登录鹏宝 AI 后重试');
      return true;
    }
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PengbaoLibraryPreviewPage.shared(service: session.service, link: uri),
        ),
      ),
    );
    return true;
  }

  if (scheme == 'http' || scheme == 'https') return false;

  if (MarkdownBody.opensBareWebLink(trimmed)) return false;

  final resolved = resolveWorkspaceLink(trimmed, baseDir: remote?.cwd);
  final candidate = _lastSegment(resolved ?? uri?.path ?? trimmed);
  final match = _attachmentByName(attachments, candidate);
  if (match != null) {
    unawaited(openPengbaoAttachment(context, match, remote));
    return true;
  }
  if (remote != null) {
    unawaited(openPengbaoRemoteLink(context, trimmed, resolved, remote));
    return true;
  }
  if (resolved != null) {
    showPengbaoBrief(context, '该链接指向的文件未随消息保存，无法打开');
    return true;
  }
  showPengbaoBrief(context, '无法打开该链接');
  return true;
}

/// Image builder for Pengbao chat Markdown: cloud file URLs load with the
/// account token, and relative images match the message's attachments.
Widget pengbaoMessageImageBuilder(
  BuildContext context,
  String url,
  double? width,
  double? height, {
  required List<Map<String, dynamic>> attachments,
  PengbaoMessageRemote? remote,
}) {
  final trimmed = url.trim();
  if (trimmed.toLowerCase().startsWith('data:')) {
    return markdownImageBuilder(context, url, width, height);
  }
  final cloud = PengbaoSession.read(context)?.cloud;
  final uri = Uri.tryParse(trimmed);
  final scheme = uri?.scheme.toLowerCase() ?? '';
  final absolute = trimmed.startsWith('/') || scheme.isNotEmpty ? trimmed : 'https://$trimmed';
  final fileId = pengbaoFileIdFromUrl(trimmed) ?? pengbaoFileIdFromUrl(absolute);
  if (fileId != null) {
    if (cloud != null) {
      final match = _attachmentById(attachments, fileId);
      return PengbaoCloudImage(
        key: ValueKey('pengbao-cloud-image-$fileId'),
        cloud: cloud,
        file: match ?? {'type': 'image', 'url': '/api/v1/files/$fileId/content'},
        name: match == null ? '图片' : pengbaoAttachmentName(match),
        width: width,
        height: height,
      );
    }
    return _PengbaoImageNotice(name: '图片', message: '请登录鹏宝 AI 后重试');
  }
  if (scheme == 'http' || scheme == 'https') {
    return markdownImageBuilder(context, url, width, height);
  }
  final name = _lastSegment(trimmed);
  final match = _attachmentByName(attachments, name);
  if (match != null) {
    if (pengbaoAttachmentIsRemote(match)) {
      if (match['type'] == 'remote_image') {
        final displayName = pengbaoAttachmentName(match);
        final mediaType = pengbaoAttachmentMime(match, name: displayName);
        final attachment = match['attachment_id'];
        final id = pengbaoFileIdOf(match) ?? (attachment is String && attachment.isNotEmpty ? attachment : displayName);
        return _remoteImageCard(
          name: displayName,
          cacheKey: _remoteImageCacheKey(remote, 'attachment', id),
          load: () => _remoteAttachmentImage(remote, match, displayName, mediaType),
          copyPath: remote == null ? null : _remoteAttachmentPath(remote, match),
          width: width,
          height: height,
        );
      }
      if (remote != null) {
        final path = _remoteAttachmentPath(remote, match);
        if (path != null) {
          return _remoteImageCard(
            name: name.isEmpty ? pengbaoAttachmentName(match) : name,
            cacheKey: _remoteImageCacheKey(remote, 'workspace', path),
            load: () => _remoteWorkspaceImage(remote, path),
            copyPath: path,
            width: width,
            height: height,
          );
        }
      }
      return _PengbaoImageNotice(name: name, message: '电脑端图片暂不支持在手机上加载，请在电脑上查看');
    }
    if (cloud != null) {
      return PengbaoCloudImage(
        key: ValueKey('pengbao-cloud-image-$name'),
        cloud: cloud,
        file: match,
        name: pengbaoAttachmentName(match),
        width: width,
        height: height,
      );
    }
  }
  if (remote != null) {
    final path = resolveWorkspaceLink(trimmed, baseDir: remote.cwd) ?? trimmed;
    return _remoteImageCard(
      name: name.isEmpty ? '图片' : name,
      cacheKey: _remoteImageCacheKey(remote, 'workspace', path),
      load: () => _remoteWorkspaceImage(remote, path),
      copyPath: path,
      width: width,
      height: height,
    );
  }
  return _PengbaoImageNotice(
    name: name.isEmpty ? '图片' : name,
    message: '图片无法加载：文件不在当前会话附件中',
  );
}

import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:html/parser.dart' as html;
import 'package:mime/mime.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../pengbao/pengbao_service.dart';
import '../../state/artifacts.dart' show FilesChannel;
import '../../state/sheet_files.dart';
import '../chat/dsh_ui/dsh_ui_app_session.dart' show dshAppWebViewSupported;
import '../files/table_view.dart';

/// Payloads above this size are parsed/decoded on a background isolate.
const _isolateParseThreshold = 16 * 1024;

/// Characters rendered in the plain-text preview; larger logs stay off the
/// widget tree until opened in the system app.
const _maxPreviewTextChars = 200 * 1024;

const _imageExts = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'heic', 'avif', 'svg'};

const _textExts = {
  'txt',
  'md',
  'markdown',
  'json',
  'log',
  'xml',
  'yaml',
  'yml',
  'toml',
  'ini',
  'rst',
  'sql',
  'py',
  'js',
  'ts',
  'dart',
};

Future<File> _temporaryFile(Uint8List bytes) async {
  final root = await getTemporaryDirectory();
  final dir = await root.createTemp('pb-reader-');
  return File('${dir.path}/original').writeAsBytes(bytes);
}

String _baseName(String name) {
  final cleaned = name.split(RegExp(r'[/\\]')).last.trim();
  return cleaned.isEmpty ? 'file' : cleaned;
}

/// MIME sent to the platform opener: a specific header wins, otherwise the
/// file name decides, so legacy Office files reach an app that can read them.
String pengbaoFileMime(String name, String? contentType) {
  final given = libraryMimeType(contentType);
  if (given.isNotEmpty && given != 'application/octet-stream' && given != 'binary/octet-stream') return given;
  final guessed = lookupMimeType(name);
  if (guessed != null && guessed.isNotEmpty) return guessed;
  return given.isEmpty ? 'application/octet-stream' : given;
}

String pengbaoFileErrorText(Object? error) {
  if (error is PengbaoFailure) return error.message;
  if (error is PengbaoFileUnavailable) return error.message;
  if (error is SheetFormatException || error is FormatException) return '文件内容无法解析，可能已损坏';
  if (error is PlatformException) {
    return switch (error.code) {
      'no_app' => '没有可打开此文件的应用',
      'permission' => '没有存储权限，无法打开此文件',
      'missing' => '文件不存在或已被删除',
      _ => '无法使用系统程序打开',
    };
  }
  if (error is MissingPluginException) return '无法使用系统程序打开';
  if (error is DshRemoteException) {
    return switch (error.code) {
      'METHOD_NOT_ALLOWED' => '电脑端暂不支持此操作，请在电脑上查看',
      'workspace-file/not-found' => '电脑上的文件不存在或已被删除',
      'workspace-file/not-allowed' || 'permission/denied' => '没有权限读取电脑上的文件',
      'workspace-file/too-large' || 'FRAME_TOO_LARGE' => '文件过大，无法在手机内打开，请在电脑上查看',
      'workspace-file/unsupported' => '电脑端暂不支持读取此文件，请在电脑上查看',
      'session/attachment-invalid' => '电脑端无法读取该图片，请在电脑上查看',
      _ => '无法读取电脑上的文件，请在电脑上查看',
    };
  }
  if (error is DshCarrierLostException || error is DshTransportException || error is DshClosedException) {
    return '电脑连接已断开，请重新连接后重试';
  }
  return '无法打开此文件，请稍后重试';
}

Future<void> openPengbaoFileBytes({
  required String name,
  required String? contentType,
  required Uint8List bytes,
}) async {
  final file = await _temporaryFile(bytes);
  final safe = _baseName(name);
  try {
    await const FilesChannel().open(file.path, name: safe, mime: pengbaoFileMime(safe, contentType));
  } finally {
    // The native bridge stages a named copy for the receiving app.
    await file.parent.delete(recursive: true);
  }
}

Future<void> openLibraryFile(LibraryItem item, LibraryRaw raw) {
  final name = _baseName(item.filename ?? item.title);
  return openPengbaoFileBytes(name: name, contentType: raw.contentType, bytes: raw.bytes);
}

Widget _text(String value) {
  final truncated = value.length > _maxPreviewTextChars;
  final shown = truncated ? value.substring(0, _maxPreviewTextChars) : value;
  return SingleChildScrollView(
    padding: const EdgeInsets.all(20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (truncated)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text('仅显示前 ${_maxPreviewTextChars ~/ 1024} KB，完整内容请用系统默认程序打开'),
          ),
        SelectableText(shown, style: const TextStyle(height: 1.6)),
      ],
    ),
  );
}

class _HtmlParts {
  const _HtmlParts(this.head, this.body, this.fallback);

  final String head;
  final String body;
  final String fallback;
}

_HtmlParts _parseHtml(String source) {
  final tree = html.parse(source);
  for (final node in tree.querySelectorAll('script,iframe,frame,object,embed,base,meta,link,form')) {
    node.remove();
  }
  return _HtmlParts(tree.head?.innerHtml ?? '', tree.body?.innerHtml ?? '', tree.body?.text ?? '');
}

Future<Widget> _web(String source) async {
  final parts = source.length > _isolateParseThreshold ? await compute(_parseHtml, source) : _parseHtml(source);
  if (!dshAppWebViewSupported) return _text(parts.fallback);
  // Never give a generated page the platform origin, cookies, a JS bridge
  // or network access. Live dashboards stay on the authenticated gateway.
  try {
    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.disabled);
    await controller.setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: (request) => request.url == 'about:blank' || request.url.startsWith('data:text/html')
            ? NavigationDecision.navigate
            : NavigationDecision.prevent,
      ),
    );
    await controller.loadHtmlString('''<!doctype html>
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src data:; base-uri 'none'; form-action 'none'">
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>body{overflow-wrap:anywhere;padding:12px}img{max-width:100%}pre{white-space:pre-wrap}</style>
${parts.head}${parts.body}''');
    return WebViewWidget(key: const ValueKey('library-preview-web'), controller: controller);
  } catch (_) {
    return _text(parts.fallback);
  }
}

/// Cheap image header check so preview can reject corrupt payloads without
/// decoding the full image once only to decode it again for display.
bool _looksLikeImageBytes(Uint8List bytes) {
  if (bytes.length < 4) return false;
  // PNG
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return true;
  }
  // JPEG
  if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) return true;
  // GIF87a / GIF89a
  if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38) return true;
  // BMP
  if (bytes[0] == 0x42 && bytes[1] == 0x4D) return true;
  // TIFF (II*\0 / MM\0*)
  if ((bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00) ||
      (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A)) {
    return true;
  }
  // WebP: RIFF....WEBP
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return true;
  }
  // HEIC/AVIF/other ISO-BMFF: box size + 'ftyp'
  if (bytes.length >= 12 &&
      bytes[4] == 0x66 &&
      bytes[5] == 0x74 &&
      bytes[6] == 0x79 &&
      bytes[7] == 0x70) {
    return true;
  }
  return false;
}

/// Image preview decoded once at the viewport's physical size. Zooming past
/// that uses the same raster instead of keeping a full 12 MP bitmap in memory.
class _ImagePreview extends StatelessWidget {
  const _ImagePreview({required this.bytes});

  final Uint8List bytes;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final width = size.width.isFinite && size.width > 0 ? (size.width * dpr).round().clamp(1, 4096) : 1440;
        final height = size.height.isFinite && size.height > 0 ? (size.height * dpr).round().clamp(1, 4096) : 1440;
        final provider = ResizeImage(MemoryImage(bytes), width: width, height: height, policy: ResizeImagePolicy.fit);
        return InteractiveViewer(
          maxScale: 8,
          child: Center(
            child: Image(
              image: provider,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => const Center(child: Text('文件内容无法解析，可能已损坏')),
            ),
          ),
        );
      },
    );
  }
}

bool _looksLikeHtmlBytes(Uint8List bytes, String ext, String mime) {
  if (ext == 'html' || ext == 'htm' || mime == 'text/html' || mime == 'application/xhtml+xml' || mime == 'text/xhtml') {
    return true;
  }
  // Known non-HTML containers and text formats keep their own reader.
  if (const {
        'pdf',
        'doc',
        'docx',
        'xls',
        'xlsx',
        'xlsm',
        'ppt',
        'pptx',
        'rtf',
        'odt',
        'ods',
        'odp',
        'csv',
        'tsv',
        'md',
        'markdown',
        'txt',
        'json',
        'svg',
      }.contains(ext) ||
      mime == 'application/pdf' ||
      mime.startsWith('image/')) {
    return false;
  }
  if (mime.isNotEmpty && !const {'application/octet-stream', 'binary/octet-stream', 'text/plain'}.contains(mime)) {
    return false;
  }
  final head = utf8
      .decode(bytes.sublist(0, bytes.length > 4096 ? 4096 : bytes.length), allowMalformed: true)
      .replaceFirst('\ufeff', '')
      .trimLeft()
      .replaceFirst(RegExp(r'^(?:<!--.*?-->\s*)+', dotAll: true), '')
      .trimLeft()
      .toLowerCase();
  if (head.isEmpty) return false;
  return head.startsWith('<!doctype html') ||
      head.startsWith('<html') ||
      head.startsWith('<body') ||
      head.startsWith('<head') ||
      RegExp(r'^<(?:div|main|section|article|table|thead|tbody|ul|ol|li|h[1-6]|p|span|a|img|svg|style|title|meta)[\s>]')
          .hasMatch(head) ||
      (head.startsWith('<?xml') && head.contains('<html'));
}

Future<Widget?> readLibraryFile(LibraryItem item, LibraryRaw raw) {
  final name = (item.filename ?? item.title).split(RegExp(r'[/\\]')).last;
  return readPengbaoFile(name, raw.bytes, contentType: raw.contentType, kind: libraryTypeKey(item));
}

/// In-app preview for PDF, images, DOCX/PPTX text, XLSX/XLSM/CSV/TSV tables,
/// HTML, Markdown and plain text. Returns null for formats the app cannot
/// render (legacy DOC/PPT/XLS, archives, unknown binaries), so the caller can
/// offer the system default app instead.
Future<Widget?> readPengbaoFile(
  String name,
  Uint8List bytes, {
  String? contentType,
  String? kind,
}) async {
  if (bytes.isEmpty) throw const PengbaoFailure('文件内容为空');
  final ext = libraryExtension(name);
  final mime = pengbaoFileMime(name, contentType);
  final image = kind == 'image' || mime.startsWith('image/') || _imageExts.contains(ext);
  if (mime == 'application/pdf' || kind == 'pdf' || ext == 'pdf') {
    final file = await _temporaryFile(bytes);
    try {
      final pages = await const FilesChannel().pdfInfo(file.path);
      if (pages.isEmpty) throw const SheetFormatException('unreadable PDF');
      final first = await const FilesChannel().pdfPage(file.path, 0, 1440);
      if (first.isEmpty) throw const SheetFormatException('empty PDF page');
      return _Pdf(file, pages.length, first);
    } catch (_) {
      await file.parent.delete(recursive: true);
      rethrow;
    }
  }
  if (image) {
    // SVG needs a vector renderer; the system app is the honest fallback.
    if (ext == 'svg' || mime.contains('svg')) return null;
    // Validate the header cheaply; the widget decodes once at display size.
    if (!_looksLikeImageBytes(bytes)) throw const SheetFormatException('invalid image');
    return _ImagePreview(bytes: bytes);
  }
  if (kind == 'webpage' || _looksLikeHtmlBytes(bytes, ext, mime)) {
    return _web(utf8.decode(bytes, allowMalformed: true));
  }
  if (ext == 'docx' || mime == 'application/vnd.openxmlformats-officedocument.wordprocessingml.document') {
    final blocks = await compute(parseDocx, bytes);
    return _OfficeDocument(blocks: blocks, note: 'Word 正文（图片、批注和复杂版式请在系统程序中查看）');
  }
  if (ext == 'pptx' || mime == 'application/vnd.openxmlformats-officedocument.presentationml.presentation') {
    final blocks = await compute(parsePptx, bytes);
    return _OfficeDocument(blocks: blocks, note: '幻灯片正文（图片、批注和动画请在系统程序中查看）');
  }
  if (ext == 'xlsx' || ext == 'xlsm' ||
      mime == 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' ||
      mime == 'application/vnd.ms-excel.sheet.macroenabled.12') {
    final sheets = await compute((Uint8List value) => parseXlsx(value), bytes);
    if (sheets.isEmpty) return null;
    return _Sheets(sheets: sheets);
  }
  if (ext == 'csv' || ext == 'tsv') {
    final delimiter = ext == 'csv' ? ',' : '\t';
    final grid = await compute(
      (Uint8List value) => parseDelimited(decodeTableText(value), delimiter: delimiter),
      bytes,
    );
    return _Sheets(sheets: [grid]);
  }
  // Legacy binary Office files (.doc/.xls/.ppt) need the system app.
  if (const {'xls', 'doc', 'ppt'}.contains(ext)) return null;
  if (mime.startsWith('text/') || mime == 'application/json' || _textExts.contains(ext)) {
    final text = bytes.length > _isolateParseThreshold
        ? await compute(decodeTableText, bytes)
        : decodeTableText(bytes);
    return _text(text);
  }
  return null;
}

class _Sheets extends StatelessWidget {
  const _Sheets({required this.sheets});

  final List<SheetGrid> sheets;

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: sheets.length,
    child: Column(
      children: [
        if (sheets.length > 1) TabBar(isScrollable: true, tabs: [for (final sheet in sheets) Tab(text: sheet.name)]),
        Expanded(
          child: TabBarView(
            children: [
              for (final sheet in sheets)
                Column(
                  children: [
                    if (sheet.truncated) Text('仅显示前 ${sheet.rows.length} 行'),
                    Expanded(child: SheetTable(grid: sheet)),
                  ],
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _OfficeDocument extends StatelessWidget {
  const _OfficeDocument({required this.blocks, required this.note});

  final List<OfficeTextBlock> blocks;
  final String note;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return SelectionArea(
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
        itemCount: blocks.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(note, key: const ValueKey('pengbao-office-note'), style: text.bodySmall?.copyWith(color: muted)),
            );
          }
          final block = blocks[index - 1];
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: switch (block) {
              SlideHeader(:final number) => Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('第 $number 页', style: text.labelLarge),
              ),
              WordParagraph(:final heading, :final listed, text: final value) => Text(
                listed ? '• $value' : value,
                style: switch (heading) {
                  0 => text.bodyLarge?.copyWith(height: 1.6),
                  1 => text.headlineSmall,
                  2 => text.titleLarge,
                  _ => text.titleMedium,
                },
              ),
              WordTable(:final grid) => SizedBox(
                height: SheetTable.rowHeight * grid.rows.length.clamp(2, 8) + 48,
                child: SheetTable(grid: grid),
              ),
            },
          );
        },
      ),
    );
  }
}

class _Pdf extends StatefulWidget {
  const _Pdf(this.file, this.count, this.first);
  final File file;
  final int count;
  final Uint8List first;

  @override
  State<_Pdf> createState() => _PdfState();
}

class _PdfState extends State<_Pdf> {
  int _index = 0;
  final Map<int, Future<Uint8List>> _pages = {};

  Future<Uint8List> _page(int index) =>
      _pages[index] ??= index == 0
          ? SynchronousFuture(widget.first)
          : const FilesChannel().pdfPage(widget.file.path, index, 1440);

  void _prefetch(int index) {
    if (index < 0 || index >= widget.count || _pages.containsKey(index)) return;
    _pages[index] = const FilesChannel().pdfPage(widget.file.path, index, 1440);
  }

  @override
  void dispose() {
    _pages.clear();
    const FilesChannel().pdfClose().whenComplete(() => widget.file.parent.delete(recursive: true));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = (MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context)).round().clamp(1, 1440);
    return Column(
      children: [
        Expanded(
          child: PageView.builder(
            key: const ValueKey('library-preview-pdf'),
            itemCount: widget.count,
            onPageChanged: (value) {
              setState(() => _index = value);
              _prefetch(value + 1);
            },
            itemBuilder: (_, i) => FutureBuilder<Uint8List>(
              future: _page(i),
              builder: (_, snapshot) => snapshot.hasError
                  ? const Center(child: Text('无法读取此页'))
                  : !snapshot.hasData
                  ? const Center(child: CircularProgressIndicator())
                  : InteractiveViewer(
                      maxScale: 5,
                      child: Image.memory(snapshot.requireData, fit: BoxFit.contain, cacheWidth: width),
                    ),
            ),
          ),
        ),
        Padding(padding: const EdgeInsets.all(10), child: Text('${_index + 1} / ${widget.count}')),
      ],
    );
  }
}

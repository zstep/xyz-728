import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:html/parser.dart' as html;
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../pengbao/pengbao_service.dart';
import '../../state/artifacts.dart' show FilesChannel;
import '../../state/sheet_files.dart';
import '../chat/dsh_ui/dsh_ui_app_session.dart' show dshAppWebViewSupported;
import '../files/table_view.dart';

Future<File> _temporaryFile(Uint8List bytes) async {
  final root = await getTemporaryDirectory();
  final dir = await root.createTemp('pb-reader-');
  return File('${dir.path}/original').writeAsBytes(bytes);
}

Future<void> openLibraryFile(LibraryItem item, LibraryRaw raw) async {
  final file = await _temporaryFile(raw.bytes);
  final name = (item.filename ?? item.title).split(RegExp(r'[/\\]')).last;
  try {
    await const FilesChannel().open(file.path, name: name, mime: raw.contentType);
  } finally {
    // The native bridge stages a named copy for the receiving app.
    await file.parent.delete(recursive: true);
  }
}

String _docx(Uint8List bytes) {
  final document = ZipDecoder().decodeBytes(bytes).findFile('word/document.xml');
  if (document == null || document.size > 64 * 1024 * 1024) throw const FormatException();
  final tree = html.parse(utf8.decode(document.content));
  return tree
      .getElementsByTagName('w:p')
      .map((p) => p.getElementsByTagName('w:t').map((t) => t.text).join())
      .join('\n');
}

Widget _text(String value) => SingleChildScrollView(
  padding: const EdgeInsets.all(20),
  child: SelectableText(value, style: const TextStyle(height: 1.6)),
);

Future<Widget> _web(String source) async {
  final tree = html.parse(source);
  for (final node in tree.querySelectorAll('script,iframe,frame,object,embed,base,meta,link,form')) {
    node.remove();
  }
  final fallback = tree.body?.text ?? '';
  if (!dshAppWebViewSupported) return _text(fallback);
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
${tree.head?.innerHtml ?? ''}${tree.body?.innerHtml ?? ''}''');
    return WebViewWidget(key: const ValueKey('library-preview-web'), controller: controller);
  } catch (_) {
    return _text(fallback);
  }
}

bool _looksLikeHtmlBytes(Uint8List bytes, String ext, String mime) {
  if (ext == 'html' || ext == 'htm' || mime == 'text/html' || mime == 'application/xhtml+xml' || mime == 'text/xhtml') {
    return true;
  }
  // Known non-HTML containers and text formats keep their own reader.
  if (const {'pdf', 'docx', 'xlsx', 'xls', 'xlsm', 'csv', 'tsv', 'md', 'markdown', 'txt', 'json'}.contains(ext) ||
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

Future<Widget?> readLibraryFile(LibraryItem item, LibraryRaw raw) async {
  final bytes = raw.bytes;
  if (bytes.isEmpty) throw const PengbaoFailure('文件内容为空');
  final ext = libraryExtension(item.filename ?? item.title);
  final mime = libraryMimeType(raw.contentType);
  final kind = libraryTypeKey(item);
  if (mime == 'application/pdf' || kind == 'pdf') {
    final file = await _temporaryFile(bytes);
    try {
      final pages = await const FilesChannel().pdfInfo(file.path);
      if (pages.isEmpty) throw const FormatException();
      final first = await const FilesChannel().pdfPage(file.path, 0, 1440);
      if (first.isEmpty) throw const FormatException();
      return _Pdf(file, pages.length, first);
    } catch (_) {
      await file.parent.delete(recursive: true);
      rethrow;
    }
  }
  if (kind == 'image' || mime.startsWith('image/')) {
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      final frame = await codec.getNextFrame();
      frame.image.dispose();
    } finally {
      codec.dispose();
    }
    return InteractiveViewer(
      maxScale: 8,
      child: Center(child: Image.memory(bytes, fit: BoxFit.contain)),
    );
  }
  if (kind == 'webpage' || _looksLikeHtmlBytes(bytes, ext, mime)) {
    return _web(utf8.decode(bytes, allowMalformed: true));
  }
  if (ext == 'docx') {
    final text = await compute(_docx, bytes);
    return text.trim().isEmpty ? null : _text(text);
  }
  if (const {'xlsx', 'xlsm', 'csv', 'tsv'}.contains(ext)) {
    final sheets = ext.startsWith('xls')
        ? await compute((Uint8List b) => parseXlsx(b), bytes)
        : [parseDelimited(decodeTableText(bytes), delimiter: ext == 'csv' ? ',' : '\t')];
    if (sheets.isEmpty) return null;
    return DefaultTabController(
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
  if (mime.startsWith('text/') || mime == 'application/json' || const {'txt', 'md', 'markdown', 'json'}.contains(ext)) {
    return _text(utf8.decode(bytes, allowMalformed: true));
  }
  return null;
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
  @override
  void dispose() {
    const FilesChannel().pdfClose().whenComplete(() => widget.file.parent.delete(recursive: true));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Expanded(
        child: PageView.builder(
          key: const ValueKey('library-preview-pdf'),
          itemCount: widget.count,
          onPageChanged: (value) => setState(() => _index = value),
          itemBuilder: (_, i) => FutureBuilder<Uint8List>(
            future: i == 0 ? SynchronousFuture(widget.first) : const FilesChannel().pdfPage(widget.file.path, i, 1440),
            builder: (_, snapshot) => snapshot.hasError
                ? const Center(child: Text('无法读取此页'))
                : !snapshot.hasData
                ? const Center(child: CircularProgressIndicator())
                : InteractiveViewer(maxScale: 5, child: Image.memory(snapshot.requireData, fit: BoxFit.contain)),
          ),
        ),
      ),
      Padding(padding: const EdgeInsets.all(10), child: Text('${_index + 1} / ${widget.count}')),
    ],
  );
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipEncoder;
import 'package:dsh_app/pengbao/pengbao_chat_cache.dart';
import 'package:dsh_app/pengbao/pengbao_computer.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:dsh_app/state/sheet_files.dart' show SheetFormatException;
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_app_session.dart' show debugDshAppWebView;
import 'package:dsh_app/ui/chat/widgets/attachments.dart' show FileCard;
import 'package:dsh_app/ui/files/table_view.dart' show SheetTable;
import 'package:dsh_app/ui/pengbao/pengbao_library_reader.dart';
import 'package:dsh_app/ui/theme/theme.dart' show buildLightTheme;
import 'package:dsh_client/dsh_client.dart' show Message, SessionSummary;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart' show GptMarkdown;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../files/support/xlsx_builder.dart';
import 'mobile_harness.dart';

http.Response _json(Object data, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(data)), status);

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

Uint8List _docx(String body) => Uint8List.fromList(
  ZipEncoder().encode(
    Archive()..add(ArchiveFile.string('word/document.xml', '<w:document xmlns:w="word"><w:body>$body</w:body></w:document>')),
  ),
);

Uint8List _pptx() {
  String slide(String body) => '<p:sld><p:cSld><p:spTree>$body</p:spTree></p:cSld></p:sld>';
  return Uint8List.fromList(
    ZipEncoder().encode(
      Archive()
        ..add(ArchiveFile.string('_rels/.rels', '<Relationship Id="root" Type="t/officeDocument" Target="ppt/presentation.xml"/>'))
        ..add(
          ArchiveFile.string('ppt/presentation.xml', '<p:presentation><p:sldIdLst><p:sldId id="257" rel:id="a"/></p:sldIdLst></p:presentation>'),
        )
        ..add(
          ArchiveFile.string(
            'ppt/_rels/presentation.xml.rels',
            '<Relationships><Relationship Id="a" Type="t/slide" Target="slides/slide1.xml"/></Relationships>',
          ),
        )
        ..add(
          ArchiveFile.string('ppt/slides/slide1.xml', slide('<p:sp><a:p><a:r><a:t>季度汇报幻灯片</a:t></a:r></a:p></p:sp>')),
        ),
    ),
  );
}

CloudJson _message(
  String id,
  String? parentId,
  String role,
  String content, {
  List<CloudJson>? files,
  List<CloudJson>? output,
}) => {
  'id': id,
  'role': role,
  'parentId': ?parentId,
  'content': content,
  'timestamp': 1,
  'files': ?files,
  'output': ?output,
};

CloudJson _chat(String id, List<CloudJson> messages) => {
  'id': id,
  'user_id': 'first',
  'title': '文档会话',
  'updated_at': 3,
  'chat': {
    'models': ['m'],
    'history': {
      'messages': {for (final message in messages) message['id']: message},
      'currentId': messages.last['id'],
    },
  },
  'write_access': true,
};

class _FileServer {
  String account = 'first';
  final files = <String, ({List<int> bytes, String type, int status})>{};
  final chats = <String, CloudJson>{};
  final libraries = <String, CloudJson>{};
  final raws = <String, ({String type, List<int> bytes})>{};
  final sets = <String, CloudJson>{};
  List<CloudJson> devices = [];
  List<CloudJson> titles = [];
  final requests = <String>[];
  final authorizations = <String>[];

  PengbaoService service(AppSecureStorage storage) => PengbaoService(client: MockClient(handle), storage: storage);

  Future<http.Response> handle(http.Request req) async {
    final path = req.url.path;
    requests.add(path);
    final auth = req.headers['authorization'];
    if (auth != null) authorizations.add(auth);
    switch (path) {
      case '/api/v1/auths/signin':
        return _json({'token': 'access'});
      case '/api/v1/auths/sessions':
      case '/api/v1/auths/sessions/refresh':
        return _json({'token': 'access', 'refresh_token': 'renew'});
      case '/api/v1/auths/':
        return _json({'id': account, 'role': 'user'});
      case '/api/v1/models':
        return _json({
          'data': [
            {'id': 'm', 'name': 'Model'},
          ],
        });
      case '/api/v1/desktop/devices':
        return _json({'devices': devices});
      case '/api/v1/chats/list':
        return _json(titles);
      case '/api/v1/library/views':
        return _json({});
    }
    if (path.startsWith('/api/v1/chats/')) {
      final id = path.substring('/api/v1/chats/'.length);
      final chat = chats[id];
      return chat == null ? _json({'detail': 'not found'}, 404) : _json(chat);
    }
    if (path.startsWith('/api/v1/files/') && path.endsWith('/content')) {
      final id = path.substring('/api/v1/files/'.length, path.length - '/content'.length);
      final file = files[id];
      if (file == null) return _json({'detail': 'not found'}, 404);
      if (file.status != 200) return _json({'detail': 'failed'}, file.status);
      return http.Response.bytes(file.bytes, 200, headers: {'content-type': file.type});
    }
    if (path.startsWith('/api/v1/library/items/')) {
      final rest = path.substring('/api/v1/library/items/'.length);
      if (rest.endsWith('/raw')) {
        final ref = Uri.decodeComponent(rest.substring(0, rest.length - '/raw'.length));
        final raw = raws[ref];
        if (raw == null) return _json({'detail': 'not found'}, 404);
        return http.Response.bytes(raw.bytes, 200, headers: {'content-type': raw.type});
      }
      final ref = Uri.decodeComponent(rest);
      final item = libraries[ref];
      return item == null ? _json({'detail': 'not found'}, 404) : _json(item);
    }
    if (path.startsWith('/api/v1/library/sets/')) {
      final id = Uri.decodeComponent(path.substring('/api/v1/library/sets/'.length));
      final set = sets[id];
      return set == null ? _json({'detail': 'not found'}, 404) : _json(set);
    }
    return _json({'detail': 'not found'}, 404);
  }
}

class _FilesMock {
  final calls = <MethodCall>[];
  String? openError;
  int pdfPageCount = 2;

  Future<Object?> call(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'open':
        final error = openError;
        if (error != null) throw PlatformException(code: error);
        return null;
      case 'pdfInfo':
        return [
          for (var i = 0; i < pdfPageCount; i++) {'width': 100, 'height': 200},
        ];
      case 'pdfPage':
        return _png;
      case 'pdfClose':
        return null;
      default:
        return null;
    }
  }
}

Future<void> _waitFor(WidgetTester tester, Finder finder, {int attempts = 100}) async {
  for (var i = 0; i < attempts; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) return;
  }
  fail('Timed out waiting for $finder');
}

Future<void> _waitUntil(WidgetTester tester, bool Function() condition, {int attempts = 100}) async {
  for (var i = 0; i < attempts; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump(const Duration(milliseconds: 50));
    if (condition()) return;
  }
  fail('Timed out waiting for condition');
}

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(finder, 160, scrollable: find.byType(Scrollable).last);
  await tester.pump();
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late _FileServer server;
  late _FilesMock filesMock;
  late AppSecureStorage storage;
  late PengbaoService service;
  late PengbaoCloud cloud;
  late Directory tempDir;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('dsh/diagnostics'), (call) async => {
      'app': {'versionName': '2.3.3', 'versionCode': 1, 'abi': 'arm64-v8a'},
      'device': {'platform': 'android', 'model': 'Test', 'android': '15', 'sdkInt': 35},
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('dsh/app'),
      (call) async => call.method == 'getTimeZoneId' ? 'Asia/Shanghai' : null,
    );
    filesMock = _FilesMock();
    messenger.setMockMethodCallHandler(const MethodChannel('dsh/files'), filesMock.call);
    tempDir = Directory.systemTemp.createTempSync('pengbao-file-test-');
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (call) async {
      if (call.method == 'getTemporaryDirectory' || call.method == 'getApplicationSupportDirectory') {
        return tempDir.path;
      }
      return null;
    });
    server = _FileServer();
    storage = AppSecureStorage.forPlatform('android');
    service = server.service(storage);
    await service.signIn('user@example.test', 'secret');
    cloud = await service.cloud();
    debugDshAppWebView = false;
  });

  tearDown(() async {
    debugDshAppWebView = null;
    final messenger = binding.defaultBinaryMessenger;
    for (final channel in [
      'dsh/diagnostics',
      'dsh/app',
      'dsh/files',
      'plugins.flutter.io/path_provider',
    ]) {
      messenger.setMockMethodCallHandler(MethodChannel(channel), null);
    }
    service.close();
    PengbaoChatCache.closeInstance();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> openChat(WidgetTester tester, CloudJson chat) async {
    server.chats[chat['id'] as String] = chat;
    server.titles = [
      {'id': chat['id'], 'title': chat['title']},
    ];
    await pumpMobile(
      tester,
      service,
      seedCache: (cache) async {
        cache.saveChat('first', chat['id'] as String, chat);
        cache.saveTitles('first', [(id: chat['id'] as String, title: chat['title'] as String)]);
        cache.saveLastChat('first', chat['id'] as String);
      },
    );
    await _waitFor(tester, find.text('文档会话'));
  }

  test('chat attachment helpers keep files, library refs, inline content and generated images', () {
    final attachments = pengbaoMessageAttachments({
      'role': 'assistant',
      'files': [
        {'type': 'file', 'name': '报告.pdf', 'id': 'f1', 'content_type': 'application/pdf', 'size': 12},
        {'type': 'image', 'url': '/api/v1/files/f2/content', 'name': '图.png'},
        {'type': 'pengbao_item', 'id': 'doc-1'},
      ],
      'output': [
        {'type': 'file', 'name': '说明.html', 'content': '<h1>说明</h1>', 'content_type': 'text/html'},
        {'type': 'image_generation_call', 'result': base64Encode(_png)},
        {'type': 'text', 'text': 'ignored'},
      ],
    });
    expect(attachments.map((file) => pengbaoAttachmentName(file)), containsAll(['报告.pdf', '图.png', '说明.html']));
    expect(attachments.any((file) => file['type'] == 'pengbao_item'), isTrue);
    expect(attachments.last['type'], 'image');
    expect(attachments.last['name'], '图片 5.png');
    expect(pengbaoFileIdOf({'url': '/api/v1/files/abc/content'}), 'abc');
    expect(pengbaoFileIdOf({'url': 'api/v1/files/abc/content'}), 'abc');
    expect(pengbaoFileIdOf({'url': 'https://pengbao.ecombus.net/api/v1/files/abc/content'}), 'abc');
    expect(pengbaoFileIdOf({'file': {'id': 'nested-id'}}), 'nested-id');
    expect(pengbaoFileIdOf({'url': 'bare-id'}), 'bare-id');
    expect(pengbaoFileIdFromUrl('https://evil.example/api/v1/files/abc/content'), isNull);
    expect(pengbaoAttachmentSize({'file': {'meta': {'size': 42}}}), 42);
  });

  test('cloud attachment bytes come from uploads, data URLs, base64 and inline text with clear errors', () async {
    server.files['f-html'] = (bytes: utf8.encode('<h1>在线报告</h1>'), type: 'text/html', status: 200);
    server.files['f-deny'] = (bytes: const [], type: 'text/plain', status: 403);
    server.files['f-big'] = (bytes: List.filled(16, 1), type: 'application/octet-stream', status: 200);

    final fetched = await cloud.attachmentContent({'type': 'file', 'name': '报告.html', 'id': 'f-html'});
    expect(utf8.decode(fetched.bytes), '<h1>在线报告</h1>');
    expect(fetched.contentType, 'text/html');
    expect(server.authorizations, contains('Bearer access'));

    final data = await cloud.attachmentContent({
      'type': 'image',
      'url': 'data:text/plain;base64,${base64Encode(utf8.encode('data-body'))}',
    });
    expect(utf8.decode(data.bytes), 'data-body');
    expect(data.contentType, 'text/plain');

    final inline = await cloud.attachmentContent({
      'type': 'file',
      'name': '说明.html',
      'content': '<p>内联</p>',
      'content_type': 'text/html',
    });
    expect(utf8.decode(inline.bytes), '<p>内联</p>');

    final generated = await cloud.attachmentContent({
      'type': 'image_generation_call',
      'result': base64Encode(_png),
    });
    expect(generated.bytes, _png);
    expect(generated.contentType, 'image/png');

    await expectLater(
      cloud.attachmentContent({'type': 'file', 'name': 'x.txt', 'id': 'f-none'}),
      throwsA(isA<PengbaoFailure>().having((error) => error.message, 'message', '文件不存在或已被删除')),
    );
    await expectLater(
      cloud.attachmentContent({'type': 'file', 'name': 'x.txt', 'id': 'f-deny'}),
      throwsA(isA<PengbaoFailure>().having((error) => error.message, 'message', '没有权限访问该文件')),
    );
    await expectLater(
      cloud.attachmentContent({'type': 'file', 'name': 'x.bin', 'id': 'f-big'}, maxBytes: 8),
      throwsA(isA<PengbaoFailure>().having((error) => error.message, 'message', '文件过大，无法在手机内打开')),
    );
    await expectLater(
      cloud.attachmentContent({'type': 'file', 'name': 'x.txt'}),
      throwsA(isA<PengbaoFailure>().having((error) => error.message, 'message', '该附件缺少文件地址，无法打开')),
    );
  });

  test('attachment cache keeps a byte-bounded LRU and aborts a cancelled download', () async {
    final cache = PengbaoAttachmentCache(maxBytes: 10, maxEntries: 4);
    cache.put('a', (bytes: Uint8List(6), contentType: 'image/png'));
    cache.put('b', (bytes: Uint8List(4), contentType: 'image/png'));
    expect(cache.currentBytes, 10);
    cache.put('c', (bytes: Uint8List(4), contentType: 'image/png'));
    expect(cache.peek('a'), isNull);
    expect(cache.peek('b'), isNotNull);
    expect(cache.currentBytes, 8);
    cache.put('huge', (bytes: Uint8List(11), contentType: null));
    expect(cache.peek('huge'), isNull);
    expect(cache.currentBytes, lessThanOrEqualTo(10));

    // Two consumers share one flight; the last release aborts it and a late
    // completion is not cached.
    var calls = 0;
    final gate = Completer<({Uint8List bytes, String? contentType})>();
    final aborted = Completer<void>();
    PengbaoAttachmentLoad start() => cache.acquire('shared', (signal) async {
      calls++;
      signal.then((_) {
        if (!aborted.isCompleted) aborted.complete();
      });
      return gate.future;
    });
    final first = start();
    final second = start();
    expect(calls, 1);
    first.release();
    await Future<void>.delayed(Duration.zero);
    expect(aborted.isCompleted, isFalse);
    second.release();
    await Future<void>.delayed(Duration.zero);
    expect(aborted.isCompleted, isTrue);
    expect(cache.pendingRequests, 0);
    gate.complete((bytes: Uint8List(4), contentType: null));
    await Future<void>.delayed(Duration.zero);
    expect(cache.peek('shared'), isNull);
  });

  test('cloud attachment bytes are served from the cache on repeat opens', () async {
    server.files['f-cache'] = (bytes: List.filled(4096, 7), type: 'application/octet-stream', status: 200);
    final file = {'type': 'file', 'name': '缓存.bin', 'id': 'f-cache'};
    final first = await cloud.attachmentContent(file);
    final second = await cloud.attachmentContent(file);
    expect(first.bytes, second.bytes);
    expect(identical(first.bytes, second.bytes), isTrue);
    expect(server.requests.where((path) => path == '/api/v1/files/f-cache/content'), hasLength(1));
    // A smaller maxBytes limit is still enforced for a cached file.
    await expectLater(
      cloud.attachmentContent(file, maxBytes: 8),
      throwsA(isA<PengbaoFailure>().having((error) => error.message, 'message', '文件过大，无法在手机内打开')),
    );
  });

  testWidgets('reader previews common documents and leaves legacy formats to the system app', (tester) async {
    Future<Widget?> read(String name, Uint8List bytes, {String? mime}) =>
        tester.runAsync<Widget?>(() => readPengbaoFile(name, bytes, contentType: mime));
    Widget app(Widget? child) => MaterialApp(theme: buildLightTheme(), home: Scaffold(body: child));

    final txt = await read('说明.txt', Uint8List.fromList(utf8.encode('文本内容')), mime: 'text/plain');
    expect(txt, isNotNull);
    await tester.pumpWidget(app(txt));
    expect(find.textContaining('文本内容'), findsOneWidget);

    final md = await read('说明.md', Uint8List.fromList(utf8.encode('# 标题\n正文')), mime: 'text/markdown');
    expect(md, isNotNull);
    await tester.pumpWidget(app(md));
    expect(find.textContaining('# 标题'), findsOneWidget);

    final html = await read('政策页.html', Uint8List.fromList(utf8.encode('<h1>会员专享礼遇</h1><script>alert(1)</script>')), mime: 'text/html');
    expect(html, isNotNull);
    await tester.pumpWidget(app(html));
    expect(find.text('会员专享礼遇'), findsOneWidget);
    expect(find.textContaining('<h1>'), findsNothing);

    final docx = await read('周报.docx', _docx('<w:p><w:r><w:t>周报正文</w:t></w:r></w:p>'));
    expect(docx, isNotNull);
    await tester.pumpWidget(app(docx));
    expect(find.text('周报正文'), findsOneWidget);
    expect(find.byKey(const ValueKey('pengbao-office-note')), findsOneWidget);

    final pptx = await read('汇报.pptx', _pptx());
    expect(pptx, isNotNull);
    await tester.pumpWidget(app(pptx));
    expect(find.text('季度汇报幻灯片'), findsOneWidget);
    expect(find.text('第 1 页'), findsOneWidget);

    final xlsx = await read(
      '数据.xlsx',
      buildXlsx([
        TestSheet('数据', [
          ['名称', '数量'],
          ['A', 2],
        ]),
      ]),
    );
    expect(xlsx, isNotNull);
    await tester.pumpWidget(app(xlsx));
    expect(find.byType(SheetTable), findsOneWidget);
    expect(find.text('名称'), findsOneWidget);
    expect(find.text('数量'), findsOneWidget);

    final csv = await read('表.csv', Uint8List.fromList(utf8.encode('名称,数量\nA,1')), mime: 'text/csv');
    expect(csv, isNotNull);
    await tester.pumpWidget(app(csv));
    expect(find.byType(SheetTable), findsOneWidget);
    expect(find.text('名称'), findsOneWidget);

    expect(await read('旧版.doc', Uint8List.fromList([0xD0, 0xCF, 0x11, 0xE0])), isNull);
    expect(await read('旧版.xls', Uint8List.fromList([0xD0, 0xCF, 0x11, 0xE0])), isNull);
    expect(await read('旧版.ppt', Uint8List.fromList([0xD0, 0xCF, 0x11, 0xE0])), isNull);
    expect(await read('矢量.svg', Uint8List.fromList(utf8.encode('<svg></svg>')), mime: 'image/svg+xml'), isNull);
    expect(await read('未知.bin', Uint8List.fromList([1, 2, 3, 4])), isNull);

    await tester.runAsync(() async {
      await expectLater(
        readPengbaoFile('坏文档.docx', Uint8List.fromList([1, 2, 3])),
        throwsA(isA<SheetFormatException>()),
      );
      await expectLater(
        readPengbaoFile('坏图.png', Uint8List.fromList([1, 2, 3])),
        throwsA(isA<SheetFormatException>()),
      );
      await expectLater(
        readPengbaoFile('空.txt', Uint8List(0)),
        throwsA(isA<PengbaoFailure>()),
      );
    });
    expect(pengbaoFileErrorText(PlatformException(code: 'no_app')), '没有可打开此文件的应用');
  });

  testWidgets('image preview decodes once at the viewport size', (tester) async {
    final preview = await tester.runAsync<Widget?>(() => readPengbaoFile('图.png', _png, contentType: 'image/png'));
    expect(preview, isNotNull);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: Scaffold(body: SizedBox(width: 300, height: 500, child: preview)),
      ),
    );
    final image = tester.widget<Image>(find.byType(Image));
    expect(image.image, isA<ResizeImage>());
    final resized = image.image as ResizeImage;
    final dpr = tester.view.devicePixelRatio;
    expect(resized.width, (300 * dpr).round());
    expect(resized.height, (500 * dpr).round());
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('PDF page futures are cached across rebuilds and page changes', (tester) async {
    filesMock.pdfPageCount = 3;
    filesMock.calls.clear();
    final pdf = await tester.runAsync<Widget?>(
      () => readPengbaoFile('报告.pdf', Uint8List.fromList(utf8.encode('%PDF-1.4 fake')), contentType: 'application/pdf'),
    );
    expect(pdf, isNotNull);
    int pageCalls(int page) => filesMock.calls
        .where((call) => call.method == 'pdfPage' && (call.arguments as Map)['page'] == page)
        .length;
    expect(pageCalls(0), 1);
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return pdf!;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    rebuild(() {});
    await tester.pump();
    expect(pageCalls(0), 1);

    await tester.drag(find.byKey(const ValueKey('library-preview-pdf')), const Offset(-500, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('2 / 3'), findsOneWidget);
    final visited = {for (final page in [0, 1, 2]) page: pageCalls(page)};
    rebuild(() {});
    await tester.pump();
    for (final page in [0, 1, 2]) {
      expect(pageCalls(page), visited[page], reason: 'page $page was decoded again after rebuild');
    }
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  });

  testWidgets('large HTML and CSV previews parse off the main isolate', (tester) async {
    final html = '<html><body><h1>大页面标题</h1>${'<p>${'内容' * 40}</p>' * 80}</body></html>';
    expect(utf8.encode(html).length, greaterThan(16 * 1024));
    final htmlPreview = await tester.runAsync<Widget?>(
      () => readPengbaoFile('大页面.html', Uint8List.fromList(utf8.encode(html)), contentType: 'text/html'),
    );
    expect(htmlPreview, isNotNull);
    await tester.pumpWidget(MaterialApp(theme: buildLightTheme(), home: Scaffold(body: htmlPreview)));
    expect(find.textContaining('大页面标题'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    final csv = ['名称,数量', for (var i = 0; i < 2000; i++) '行$i,$i'].join('\n');
    final csvPreview = await tester.runAsync<Widget?>(
      () => readPengbaoFile('大表.csv', Uint8List.fromList(utf8.encode(csv)), contentType: 'text/csv'),
    );
    expect(csvPreview, isNotNull);
    await tester.pumpWidget(MaterialApp(theme: buildLightTheme(), home: Scaffold(body: csvPreview)));
    expect(find.byType(SheetTable), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('cloud chat file cards preview in app, fall back to system apps and surface errors', (tester) async {
    server.files['f-txt'] = (bytes: utf8.encode('季度报告内容'), type: 'text/plain', status: 200);
    server.files['f-pdf'] = (bytes: utf8.encode('%PDF-1.4 fake'), type: 'application/pdf', status: 200);
    server.files['f-doc'] = (bytes: const [0xD0, 0xCF, 0x11, 0xE0], type: 'application/msword', status: 200);
    final user = _message(
      'u1',
      null,
      'user',
      '请看这些文件',
      files: [
        {'type': 'file', 'name': '季度报告.txt', 'id': 'f-txt', 'content_type': 'text/plain', 'size': 18},
        {'type': 'file', 'name': '产品手册.pdf', 'id': 'f-pdf', 'content_type': 'application/pdf', 'size': 8},
        {'type': 'file', 'name': '旧版合同.doc', 'id': 'f-doc', 'content_type': 'application/msword', 'size': 4},
        {'type': 'file', 'name': '缺失资料.docx', 'id': 'f-missing', 'content_type': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', 'size': 4},
      ],
    );
    final assistant = _message(
      'a1',
      'u1',
      'assistant',
      '已生成文件',
      output: [
        {'type': 'file', 'name': '生成说明.md', 'content': '# 生成说明\n内容', 'content_type': 'text/markdown'},
        {'type': 'file', 'name': '数据表.csv', 'content': '名称,数量\nA,1', 'content_type': 'text/csv'},
      ],
    );
    await openChat(tester, _chat('c1', [user, assistant]));
    expect(find.byType(FileCard), findsWidgets);
    expect(find.text('季度报告.txt'), findsOneWidget);
    expect(find.text('产品手册.pdf'), findsOneWidget);
    expect(find.text('旧版合同.doc'), findsOneWidget);
    expect(find.text('缺失资料.docx'), findsOneWidget);

    await tapMobile(tester, find.text('季度报告.txt'));
    await _waitFor(tester, find.textContaining('季度报告内容'));
    expect(find.text('云端附件'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-back')));

    await tapMobile(tester, find.text('产品手册.pdf'));
    await _waitFor(tester, find.byKey(const ValueKey('library-preview-pdf')));
    expect(find.text('1 / 2'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-back')));

    await tapMobile(tester, find.text('旧版合同.doc'));
    await _waitFor(tester, find.byKey(const ValueKey('pengbao-file-unsupported')));
    expect(find.text('该格式暂不支持在应用内预览'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-system-open')));
    await _waitUntil(
      tester,
      () =>
          filesMock.calls.any((call) => call.method == 'open') &&
          tester.widget<FilledButton>(find.byKey(const ValueKey('pengbao-file-system-open'))).onPressed != null,
    );
    final open = filesMock.calls.where((call) => call.method == 'open').last;
    expect(open.arguments['name'], '旧版合同.doc');
    expect(open.arguments['mime'], 'application/msword');
    filesMock.openError = 'no_app';
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-system-open')));
    await _waitFor(tester, find.text('没有可打开此文件的应用'));
    filesMock.openError = null;
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-back')));

    await tapMobile(tester, find.text('缺失资料.docx'));
    await _waitFor(tester, find.byKey(const ValueKey('pengbao-file-error')));
    expect(find.text('文件不存在或已被删除'), findsOneWidget);
    server.files['f-missing'] = (
      bytes: _docx('<w:p><w:r><w:t>恢复的文档正文</w:t></w:r></w:p>'),
      type: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      status: 200,
    );
    await tapMobile(tester, find.text('重试'));
    await _waitFor(tester, find.text('恢复的文档正文'));
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-back')));

    await _scrollTo(tester, find.text('生成说明.md'));
    await tapMobile(tester, find.text('生成说明.md'));
    await _waitFor(tester, find.textContaining('# 生成说明'));
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-back')));

    await _scrollTo(tester, find.text('数据表.csv'));
    await tapMobile(tester, find.text('数据表.csv'));
    await _waitFor(tester, find.byType(SheetTable));
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-back')));
  });

  testWidgets('cloud markdown links and images open in app and missing files explain why', (tester) async {
    server.files['f-html'] = (bytes: utf8.encode('<h1>在线报告正文</h1>'), type: 'text/html', status: 200);
    server.files['f-png'] = (bytes: _png, type: 'image/png', status: 200);
    server.files['f-bad'] = (bytes: const [], type: 'text/plain', status: 404);
    final assistant = _message(
      'a1',
      null,
      'assistant',
      '详见 [在线报告](/api/v1/files/f-html/content)，图表 ![图表](/api/v1/files/f-png/content)，'
          '坏图 ![坏图](/api/v1/files/f-bad/content)，另见 [未保存](sandbox:/mnt/data/not-attached.txt)。',
      files: [
        {'type': 'image', 'name': '图表.png', 'url': '/api/v1/files/f-png/content'},
      ],
    );
    await openChat(tester, _chat('c1', [assistant]));
    await _waitFor(tester, find.byKey(const ValueKey('pengbao-cloud-image-图表.png')));
    await _waitFor(tester, find.byKey(const ValueKey('pengbao-cloud-image-error-图片')));

    await tapMobile(tester, find.byKey(const ValueKey('pengbao-cloud-image-图表.png')));
    await _waitFor(tester, find.byType(InteractiveViewer));
    expect(find.text('云端图片'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-back')));

    final markdown = tester.widget<GptMarkdown>(find.byType(GptMarkdown).last);
    markdown.onLinkTap?.call('/api/v1/files/f-html/content', '在线报告');
    await _waitFor(tester, find.textContaining('在线报告正文'));
    expect(find.text('云端文件'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-back')));

    tester.widget<GptMarkdown>(find.byType(GptMarkdown).last).onLinkTap?.call('sandbox:/mnt/data/not-attached.txt', '未保存');
    await tester.pump();
    expect(find.text('该链接指向的文件未随消息保存，无法打开'), findsOneWidget);
  });

  testWidgets('inline cloud images decode at display size and reuse the downloaded bytes', (tester) async {
    server.files['f-png'] = (bytes: _png, type: 'image/png', status: 200);
    final assistant = _message(
      'a1',
      null,
      'assistant',
      '![图](/api/v1/files/f-png/content)',
      files: [
        {'type': 'image', 'name': '图.png', 'url': '/api/v1/files/f-png/content'},
      ],
    );
    await openChat(tester, _chat('c1', [assistant]));
    final card = find.byKey(const ValueKey('pengbao-cloud-image-图.png'));
    await _waitFor(tester, card);
    final image = tester.widget<Image>(find.descendant(of: card, matching: find.byType(Image)));
    expect(image.image, isA<ResizeImage>());
    final resized = image.image as ResizeImage;
    expect(resized.width, 260);
    expect(resized.height, 360);
    int downloads() => server.requests.where((path) => path == '/api/v1/files/f-png/content').length;
    expect(downloads(), 1);

    await tapMobile(tester, card);
    await _waitFor(tester, find.byType(InteractiveViewer));
    expect(downloads(), 1);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-back')));
    expect(downloads(), 1);
  });

  testWidgets('library references from chat open items and sets and explain unsupported refs', (tester) async {
    server.libraries['doc-1'] = {
      'id': 'doc-1',
      'item_id': 'doc-1',
      'title': '团队规范',
      'resource_type': 'document',
      'can_download': true,
      'updated_at': '2026-12-30T00:00:00Z',
      'metadata': {'filename': '团队规范.txt', 'mime_type': 'text/plain', 'content_type': 'text/plain'},
    };
    server.raws['doc-1'] = (type: 'text/plain', bytes: utf8.encode('团队规范正文'));
    server.libraries['doc-legacy'] = {
      'id': 'doc-legacy',
      'item_id': 'doc-legacy',
      'title': '旧规范',
      'resource_type': 'document',
      'can_download': true,
      'updated_at': '2026-12-30T00:00:00Z',
      'metadata': {'filename': '旧规范.doc', 'mime_type': 'application/msword', 'content_type': 'application/msword'},
    };
    server.raws['doc-legacy'] = (type: 'application/msword', bytes: utf8.encode('legacy'));
    server.libraries['doc-corrupt'] = {
      'id': 'doc-corrupt',
      'item_id': 'doc-corrupt',
      'title': '坏文档',
      'resource_type': 'document',
      'can_download': true,
      'updated_at': '2026-12-30T00:00:00Z',
      'metadata': {
        'filename': '坏文档.docx',
        'mime_type': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        'content_type': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      },
    };
    server.raws['doc-corrupt'] = (
      type: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      bytes: const [1, 2, 3],
    );
    server.sets['s1'] = {
      'id': 'set:s1',
      'set_id': 's1',
      'space_id': 's1',
      'name': '项目资料',
      'items': [
        {
          'id': 'doc-1',
          'item_id': 'doc-1',
          'title': '团队规范',
          'resource_type': 'document',
          'updated_at': '2026-12-30T00:00:00Z',
          'metadata': {'filename': '团队规范.txt', 'mime_type': 'text/plain'},
        },
      ],
    };
    final user = _message(
      'u1',
      null,
      'user',
      '参考这些资料',
      files: [
        {'type': 'pengbao_item', 'id': 'doc-1'},
        {'type': 'pengbao_set', 'id': 's1'},
        {'type': 'pengbao_item', 'id': 'doc-legacy'},
        {'type': 'pengbao_item', 'id': 'doc-corrupt'},
        {'type': 'collection', 'id': 'col-1', 'name': '知识集合'},
        {'type': 'webpage', 'id': 'web-1', 'name': '网页资料'},
      ],
    );
    await openChat(tester, _chat('c1', [user]));
    expect(find.text('引用资料 · doc-1'), findsOneWidget);
    expect(find.text('知识集 · s1'), findsOneWidget);

    await tapMobile(tester, find.text('引用资料 · doc-1'));
    await _waitFor(tester, find.textContaining('团队规范正文'));
    await tapMobile(tester, find.byKey(const ValueKey('library-detail-back')));

    await tapMobile(tester, find.text('知识集 · s1'));
    await _waitFor(tester, find.text('团队规范'));
    await tapMobile(tester, find.text('团队规范').last);
    await _waitFor(tester, find.textContaining('团队规范正文'));
    await tapMobile(tester, find.byKey(const ValueKey('library-detail-back')));
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-set-back')));

    await _scrollTo(tester, find.text('引用资料 · doc-legacy'));
    await tapMobile(tester, find.text('引用资料 · doc-legacy'));
    await _waitFor(tester, find.byKey(const ValueKey('library-preview-unsupported')));
    expect(find.text('当前格式暂不支持预览'), findsOneWidget);
    await tapMobile(tester, find.text('用系统默认程序打开'));
    await _waitUntil(tester, () => filesMock.calls.any((call) => call.method == 'open'));
    final open = filesMock.calls.where((call) => call.method == 'open').last;
    expect(open.arguments['name'], '旧规范.doc');
    expect(open.arguments['mime'], 'application/msword');
    await tapMobile(tester, find.byKey(const ValueKey('library-detail-back')));

    await _scrollTo(tester, find.text('网页资料'));
    await _scrollTo(tester, find.text('引用资料 · doc-corrupt'));
    await tapMobile(tester, find.text('引用资料 · doc-corrupt'));
    await _waitFor(tester, find.text('文件内容无法解析，可能已损坏'));
    expect(find.byKey(const ValueKey('library-preview-unsupported')), findsOneWidget);
    expect(find.text('用系统默认程序打开'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('library-detail-back')));

    await _scrollTo(tester, find.text('网页资料'));
    await tapMobile(tester, find.text('网页资料'));
    expect(find.text('网页引用暂不支持在手机上打开，请在网页端查看'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 500));
    await _scrollTo(tester, find.text('知识集合'));
    await tapMobile(tester, find.text('知识集合'));
    expect(find.text('知识库集合引用暂不支持在手机上打开，请在网页端查看'), findsOneWidget);
  });

  testWidgets('offline computer history shows file cards and clear fallbacks', (tester) async {
    server.devices = [
      {'id': 'laptop', 'name': 'Laptop', 'online': false},
    ];
    await cloud.cacheSessions('laptop', [
      SessionSummary.fromJson({
        'sessionId': 's1',
        'updatedAt': 1,
        'running': false,
        'blank': false,
        'agentAvailable': true,
        'projections': {
          'asOfSeq': 1,
          'values': {'title': '电脑历史'},
        },
      }),
    ]);
    await cloud.cacheMessages('laptop', 's1', [
      {
        'role': 'user',
        'content': '电脑附件',
        'files': [
          {'type': 'remote_file', 'name': '电脑报告.docx', 'attachment_id': 'sha256:abcd', 'size': 1234},
        ],
      },
      {'role': 'assistant', 'content': '文件在 [out.txt](out.txt)'},
    ]);
    await const FlutterSecureStorage().write(key: 'pengbao.device.pengbao.ecombus.net.first', value: 'this-phone');
    await pumpMobile(tester, service);
    await openDevices(tester);
    await tapMobile(tester, find.text('Laptop').last);
    await _waitFor(tester, find.textContaining('Laptop 已离线'));
    await drawer(tester);
    await tapMobile(tester, find.text('电脑历史').last);
    await _waitFor(tester, find.text('电脑报告.docx'));

    await tapMobile(tester, find.text('电脑报告.docx'));
    await _waitFor(tester, find.byKey(const ValueKey('pengbao-file-error')));
    expect(find.text('电脑已离线，无法下载此文件，请重新连接电脑后重试'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-back')));

    final markdown = tester.widget<GptMarkdown>(find.byType(GptMarkdown).last);
    markdown.onLinkTap?.call('out.txt', 'out.txt');
    await _waitFor(tester, find.byKey(const ValueKey('pengbao-file-path')));
    expect(find.text('电脑已离线，无法打开工作区文件，请重新连接电脑后重试'), findsOneWidget);
    expect(find.text('out.txt'), findsWidgets);
  });

  test('computer messages keep file and image cards', () {
    final message = Message.fromJson({
      'id': 'm1',
      'role': 'assistant',
      'content': [
        {'type': 'text', 'text': 'done'},
        {'type': 'file', 'attachment': {'attachmentId': 'sha256:abc', 'name': '报告.xlsx', 'bytes': 42}},
        {
          'type': 'image',
          'attachment': {'attachmentId': 'img-1', 'mediaType': 'image/png', 'name': '图.png', 'bytes': 10, 'width': 2, 'height': 3},
        },
      ],
    });
    final files = pengbaoRemoteMessageFiles(message);
    expect(files, hasLength(2));
    expect(files[0]['type'], 'remote_file');
    expect(files[0]['name'], '报告.xlsx');
    expect(files[0]['size'], 42);
    expect(files[1]['type'], 'remote_image');
    expect(files[1]['content_type'], 'image/png');
    expect(files[1]['name'], '图.png');
    expect(pengbaoMessageAttachments({'role': 'assistant', 'content': 'done', 'files': files}), hasLength(2));
  });
}

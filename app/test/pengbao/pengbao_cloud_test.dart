import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/state/attachments.dart';
import 'package:dsh_app/ui/pengbao/pengbao_page.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object data, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(data)), status);

class _Server {
  String account = 'first';
  String? cursor;
  CloudJson nodes = {};
  CloudJson chat = {
    'models': ['m'],
    'params': {'temperature': 0.1},
  };
  final writes = <CloudJson>[];
  final completions = <CloudJson>[];
  int creates = 0;
  int uploads = 0;
  int rotations = 0;
  int statusReads = 0;
  bool offlineCreate = false;
  bool offlineAppend = false;
  bool partial = false;
  bool expired = false;
  bool denyRefresh = false;
  bool interrupted = false;
  bool redirect = false;
  bool failedProcessing = false;
  bool lostStatus = false;
  final requested = <String>[];
  final gate = Completer<void>();
  bool delayed = false;

  void webHistory() {
    cursor = 'chosen';
    nodes = {
      'root': {
        'id': 'root',
        'role': 'user',
        'content': 'start',
        'childrenIds': ['hidden', 'chosen'],
        'files': [
          {'type': 'file', 'name': 'web.txt', 'id': 'web-file'},
        ],
      },
      'hidden': {'id': 'hidden', 'parentId': 'root', 'role': 'assistant', 'content': 'other branch'},
      'chosen': {
        'id': 'chosen',
        'parentId': 'root',
        'role': 'assistant',
        'content': 'answer',
        'meta': {'rating': 1},
      },
    };
  }

  CloudJson get row => {
    'id': 'c',
    'user_id': account,
    'title': chat['title'] ?? 'Web',
    'updated_at': 3,
    'chat': {
      ...chat,
      'history': {'messages': nodes, 'currentId': cursor},
    },
    'meta': {
      'tags': ['web'],
    },
    'write_access': true,
  };

  PengbaoService service() => PengbaoService(client: MockClient(handle));
  Future<http.Response> handle(http.Request req) async {
    expect(req.url.origin, 'https://pengbao.ecombus.net');
    expect(req.followRedirects, isFalse);
    final path = req.url.path;
    requested.add(path);
    switch (path) {
      case '/api/v1/auths/signin':
        expect(req.method, 'POST');
        return _json({'token': 'temporary'});
      case '/api/v1/auths/sessions':
      case '/api/v1/auths/sessions/refresh':
        if (path.endsWith('refresh')) {
          rotations++;
          if (denyRefresh) return _json({}, 401);
          expired = false;
        }
        return _json({'token': 'session-$rotations', 'refresh_token': 'renew-$rotations'});
      case '/api/v1/auths/signout':
        return _json(true);
    }
    if (expired) return _json({}, 401);
    expect(req.headers['authorization'], 'Bearer session-$rotations');
    switch (path) {
      case '/api/v1/auths/':
        return _json({'id': account, 'role': 'user'});
      case '/api/v1/desktop/devices':
        return _json({'devices': []});
      case '/api/v1/models':
        return _json({
          'data': [
            {'id': 'm', 'name': 'Model'},
          ],
        });
      case '/api/v1/chats/list':
        if (delayed) await gate.future;
        expect(req.url.queryParameters['include_pinned'], 'true');
        expect(req.url.queryParameters['include_folders'], 'true');
        return _json([
          {'id': 'c', 'title': row['title']},
        ]);
      case '/api/v1/chats/c':
        expect(req.method, 'GET');
        return _json(row);
      case '/api/v1/chats/new':
        creates++;
        chat = jsonDecode(req.body)['chat'];
        expect(chat['history']['messages'], isEmpty);
        if (offlineCreate) throw http.ClientException('offline');
        return _json(row);
      case '/api/v1/chats/c/messages':
        final body = jsonDecode(req.body) as CloudJson;
        expect(body.keys, ['messages']);
        final batch = body['messages'] as CloudJson;
        writes.add(batch);
        for (final entry in batch.entries) {
          expect(nodes.containsKey(entry.key), isFalse);
          nodes[entry.key] = entry.value;
          cursor = entry.key;
          if (partial) break;
        }
        if (offlineAppend) throw http.ClientException('offline');
        return _json(true);
      case '/api/v1/chat/completions':
        completions.add(jsonDecode(req.body));
        return http.Response(
          'data: {"choices":[{"delta":{"content":"reply"}}]}\n\n${interrupted ? '' : 'data: [DONE]\n\n'}',
          200,
        );
      case '/api/v1/files/':
        uploads++;
        expect(req.method, 'POST');
        expect(req.headers['content-type'], startsWith('multipart/form-data'));
        expect(latin1.decode(req.bodyBytes), contains('name="file"'));
        if (redirect) return http.Response('', 307, headers: {'location': 'https://example.invalid'});
        final image = req.url.queryParameters['process'] == 'false';
        return _json({
          'id': image ? 'picture' : 'document',
          'path': 'private',
          'meta': {'unused': true},
        });
      case '/api/v1/files/document/process/status':
        statusReads++;
        expect(req.url.queryParameters['stream'], 'true');
        if (lostStatus) throw http.ClientException('offline');
        return http.Response(
          'data: {"status":"processing"}\n\ndata: {"status":"${failedProcessing ? 'failed' : 'completed'}"}\n\n',
          200,
        );
      default:
        fail('Unexpected route $path');
    }
  }
}

class _Picker extends DeviceAttachmentPicker {
  @override
  Future<PickedAttachments> pickFiles({int limit = maxAttachments, int heldBytes = 0}) async => PickedAttachments([
    DraftAttachment(name: 'demo.txt', bytes: Uint8List.fromList([65])),
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Server server;
  late PengbaoService service;
  late PengbaoCloud cloud;
  final abort = Completer<void>();
  Future<PengbaoCloud> login() async {
    expect(await service.signIn('', ''), isTrue);
    return service.cloud();
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    server = _Server();
    service = server.service();
    cloud = await login();
  });

  CloudTurn answered([CloudChat? base]) {
    final turn = cloud.start(base, 'm', 'question', []);
    turn.assistant.addAll({'done': true, 'content': 'reply'});
    return turn;
  }

  test('web path and attachment context exclude siblings, append preserves opaque fields', () async {
    server.webHistory();
    final base = await cloud.open((await cloud.list()).single.id);
    expect(base.path.map((n) => n['id']), ['root', 'chosen']);
    final file = PengbaoUpload('report.txt', Uint8List.fromList([65]));
    final image = PengbaoUpload('photo.png', Uint8List.fromList([1]));
    await cloud.upload(file);
    await cloud.upload(image);
    expect(server.statusReads, 1);
    final turn = cloud.start(base, 'm', 'new', [file, image]);
    final text = await cloud.generate(turn, abort.future).join();
    expect(text, 'reply');
    final body = server.completions.single;
    expect(body['messages'], hasLength(3));
    expect(jsonEncode(body), isNot(contains('other branch')));
    expect(jsonEncode(body), isNot(contains('private')));
    expect(body['messages'].last['content'].last['image_url']['url'], '/api/v1/files/picture/content');
    expect(body['files'].map((f) => f['id']), ['web-file', 'document']);
    turn.assistant.addAll({'done': true, 'content': text});
    final saved = await cloud.save(turn);
    expect(server.writes.single.keys, [turn.user['id'], turn.assistant['id']]);
    expect(saved.nodes['hidden'], base.nodes['hidden']);
    expect(saved.nodes['chosen']['meta'], {'rating': 1});
    expect(saved.raw['chat']['params'], base.raw['chat']['params']);
    expect(messageFiles(saved.path[2]).map((f) => f['name']), ['report.txt', 'photo.png']);
    expect(await cloud.pending(), isNull);
  });

  test('same-second edit blocks writes until explicit branch choice', () async {
    server.webHistory();
    final turn = answered(await cloud.open('c'));
    server.nodes['chosen']['content'] = 'edited';
    await expectLater(cloud.save(turn), throwsA(isA<PengbaoFailure>().having((e) => e.statusCode, 'conflict', 409)));
    expect(server.writes, isEmpty);
    expect((await cloud.pending())!.user['id'], turn.user['id']);
    await expectLater(cloud.save((await cloud.pending())!), throwsA(isA<PengbaoFailure>()));
    expect(server.writes, isEmpty);
    server.cursor = 'hidden';
    final saved = await cloud.save(turn, branch: true);
    expect(saved.path[1]['content'], 'edited');
    expect(saved.nodes['hidden']['content'], 'other branch');
  });

  for (final partial in [false, true]) {
    test('lost creation and append responses reconcile after restart (partial=$partial)', () async {
      final turn = answered();
      server.offlineCreate = true;
      await expectLater(cloud.save(turn), throwsA(isA<http.ClientException>()));
      server.offlineCreate = false;
      server.partial = partial;
      server.offlineAppend = true;
      await expectLater(cloud.save((await cloud.pending())!), throwsA(isA<http.ClientException>()));
      service.close();
      service = server.service();
      await service.restore();
      cloud = await service.cloud();
      server.offlineAppend = false;
      server.partial = false;
      final saved = await cloud.save((await cloud.pending())!);
      expect(server.creates, 1);
      expect(saved.path.map((n) => n['content']), ['question', 'reply']);
      expect(server.writes.length, partial ? 2 : 1);
      if (partial) expect(server.writes.last.keys, [turn.assistant['id']]);
      expect(server.completions, isEmpty);
    });
  }

  test('failed status request resumes polling, failed processing allows replacement, rejects redirects', () async {
    final file = PengbaoUpload('demo.txt', Uint8List.fromList([65]));
    server.expired = true;
    server.lostStatus = true;
    await expectLater(cloud.upload(file), throwsA(isA<http.ClientException>()));
    expect(server.rotations, 1);
    expect(file.file, isNull);
    server.lostStatus = false;
    server.failedProcessing = true;
    await expectLater(cloud.upload(file), throwsA(isA<PengbaoFailure>()));
    expect(server.uploads, 1);
    server.failedProcessing = false;
    server.redirect = true;
    await expectLater(cloud.upload(file), throwsA(isA<PengbaoFailure>()));
    expect(file.file, isNull);
    server.redirect = false;
    await cloud.upload(file);
    expect(file.file!['id'], 'document');
  });

  test('logout invalidates in-flight reads, drafts and pending writes stay with their owner', () async {
    final old = cloud;
    final turn = answered();
    await cloud.remember(turn);
    final file = PengbaoUpload('demo.txt', Uint8List(1));
    await cloud.upload(file);
    server.delayed = true;
    final late = old.list();
    await service.signOut();
    server.account = 'second';
    cloud = await login();
    server.gate.complete();
    await expectLater(late, throwsA(isA<PengbaoFailure>()));
    expect(await cloud.pending(), isNull);
    await expectLater(cloud.save(turn), throwsA(isA<PengbaoFailure>()));
    await expectLater(cloud.upload(file), throwsA(isA<PengbaoFailure>()));
    await expectLater(old.open('c'), throwsA(isA<PengbaoFailure>()));
    expect(server.creates, 0);
    expect(server.uploads, 1);
  });

  test('expired refresh clears local credential, unreadable trees and truncated streams never write', () async {
    server.webHistory();
    server.nodes['root']['parentId'] = 'chosen';
    await expectLater(cloud.open('c'), throwsA(isA<PengbaoFailure>()));
    server.interrupted = true;
    await expectLater(
      cloud.generate(cloud.start(null, 'm', 'q', []), abort.future),
      emitsInOrder(['reply', emitsError(isA<PengbaoFailure>())]),
    );
    server.expired = server.denyRefresh = true;
    await expectLater(cloud.list(), throwsA(isA<PengbaoFailure>()));
    expect(service.signedIn, isFalse);
    expect(await const FlutterSecureStorage().read(key: 'pengbao.refresh'), isNull);
    expect(server.writes, isEmpty);
  });

  testWidgets('restore both active conversations and keep Bot replies out of cloud history', (tester) async {
    server.webHistory();
    final bots = BotWorkspace(cloud);
    await bots.rememberCloud('c');
    await bots.mode(true);
    await tester.runAsync(() => bots.run('m', 'local only', Completer<void>()).join());
    service.close();
    service = server.service();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: PengbaoPage(service: service),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('local only'), findsOneWidget);
    expect(find.text('answer'), findsNothing);
    await tester.tap(find.text('会话'));
    await tester.pumpAndSettle();
    expect(find.text('answer'), findsOneWidget);
    expect(find.text('local only'), findsNothing);
    expect(server.creates, 0);
    expect(server.writes, isEmpty);
    expect(jsonEncode(server.completions.single), isNot(contains('web-file')));
  });

  testWidgets('select, retry, send, refresh web history and isolate new draft', (tester) async {
    server.failedProcessing = true;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: PengbaoPage(service: service, picker: _Picker()),
      ),
    );
    await tester.pumpAndSettle();
    expect(server.uploads, 0);
    Future<void> tapStream(String label) async {
      await tester.tap(find.byTooltip(label));
      // Early SSE cancellation completes outside the binding's fake clock.
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
    }

    await tapStream('选择并上传文件');
    expect(find.text('文件处理失败'), findsOneWidget);
    server.failedProcessing = false;
    await tapStream('重试上传');
    expect(find.text('已上传'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'hello');
    server.offlineAppend = true;
    await tapStream('发送');
    server.offlineAppend = false;
    await tester.tap(find.text('重试保存'));
    await tester.pumpAndSettle();
    expect(server.completions, hasLength(1));
    expect(find.textContaining('demo.txt'), findsOneWidget);
    await tester.tap(find.byTooltip('新建会话'));
    await tester.pumpAndSettle();
    expect(find.textContaining('demo.txt'), findsNothing);
    await tester.tap(find.byTooltip('云端会话'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('hello'));
    await tester.pumpAndSettle();
    expect(find.textContaining('demo.txt'), findsOneWidget);
    server.nodes[server.cursor]['content'] = 'from web';
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('from web'), findsOneWidget);
    await tester.tap(find.byTooltip('退出登录'));
    await tester.pumpAndSettle();
    expect(find.text('from web'), findsNothing);
    expect(find.text('登录'), findsOneWidget);
  });
}

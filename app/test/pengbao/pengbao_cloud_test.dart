import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/pengbao/pengbao_voice.dart';
import 'package:dsh_app/speech/read_aloud.dart';
import 'package:dsh_app/state/attachments.dart';
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/ui/chat/chat_chrome.dart';
import 'package:dsh_app/ui/chat/chat_header.dart';
import 'package:dsh_app/ui/chat/composer.dart';
import 'package:dsh_app/ui/chat/empty_state.dart';
import 'package:dsh_app/ui/features/feature_catalog.dart';
import 'package:dsh_app/ui/pengbao/pengbao_home.dart';
import 'package:dsh_client/dsh_client.dart' show SessionSummary;
import 'package:dsh_app/ui/chat/model_sheet.dart';
import 'package:dsh_app/ui/chat/widgets/attachments.dart';
import 'package:dsh_app/ui/chat/widgets/read_only_bar.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'mobile_harness.dart';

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
  Completer<void>? deviceDiscovery;
  List<CloudJson> devices = [];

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
    expect(req.url.origin, anyOf('https://pengbao.ecombus.net', 'https://data.ecombus.net'));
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
        await deviceDiscovery?.future;
        return _json({'devices': devices});
      case '/api/v1/models':
        return _json({
          'data': [
            {'id': 'm', 'name': 'Model'},
          ],
        });
      case '/api/v1/knowledge/spaces':
        return _json({'spaces': <Object?>[], 'total': 0});
      case '/api/v1/knowledge/items':
        return _json({'items': <Object?>[], 'total': 0, 'has_more': false});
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
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('dsh/diagnostics'), (call) async {
      if (call.method != 'info') return null;
      return {
        'app': {'versionName': '2.3.3', 'versionCode': 1, 'abi': 'arm64-v8a'},
        'device': {
          'platform': 'android',
          'manufacturer': 'vivo',
          'brand': 'vivo',
          'model': 'V2405A',
          'android': '15',
          'sdkInt': 35,
        },
      };
    });
    messenger.setMockMethodCallHandler(const MethodChannel('dsh/app'), (call) async {
      return call.method == 'getTimeZoneId' ? 'Asia/Shanghai' : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(const MethodChannel('dsh/diagnostics'), null);
      messenger.setMockMethodCallHandler(const MethodChannel('dsh/app'), null);
    });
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
    expect(body['messages'], hasLength(4));
    expect(body['messages'].first['role'], 'system');
    expect(body['messages'].first['content'], contains('Android 15'));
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

  test('local turns carry the phone clock, time zone and device facts', () async {
    final turn = cloud.start(null, 'm', '几点了，本机什么型号', []);
    expect(await cloud.generate(turn, abort.future).join(), 'reply');
    final system = server.completions.single['messages'].first as CloudJson;
    expect(system['role'], 'system');
    final text = system['content'] as String;
    expect(text, contains(RegExp(r'当前本机时间：\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}')));
    expect(text, contains('Asia/Shanghai'));
    expect(text, contains('Android 15'));
    expect(text, contains('vivo'));
    expect(text, contains('V2405A'));
    expect(text, contains('2.3.3'));
    expect(server.completions.single['messages'].last['content'], '几点了，本机什么型号');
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

  test('two signed-in clients see the same cloud branch without a Hive connection', () async {
    final second = server.service();
    addTearDown(second.close);
    expect(await second.signIn('', ''), isTrue);
    final other = await second.cloud();
    expect(other.account, cloud.account);
    final first = await cloud.save(answered());
    final synced = await other.open((await other.list()).single.id);
    expect(synced.tip, first.tip);
    expect(synced.path.map((node) => node['content']), ['question', 'reply']);
    final next = other.start(synced, 'm', 'second device', []);
    next.assistant.addAll({'done': true, 'content': 'second reply'});
    await other.save(next);
    expect((await cloud.open(first.id)).path.last['content'], 'second reply');
  });

  List<String> denyPermissions(WidgetTester tester) {
    final requests = <String>[];
    for (final name in ['dsh/voice', 'dsh/notify']) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
        if (call.method == 'requestPermission') {
          requests.add(name);
          return name == 'dsh/voice' ? 'denied' : false;
        }
        if (call.method == 'capabilities') return {'recognizer': true, 'recorder': true};
        return null;
      });
    }
    return requests;
  }

  testWidgets('restored login can chat before discovery and after denying the microphone', (tester) async {
    final discovery = server.deviceDiscovery = Completer<void>();
    final requests = denyPermissions(tester);
    service.close();
    service = server.service();
    await pumpMobile(tester, service);
    expect(server.requested, contains('/api/v1/desktop/devices'));
    expect(find.byType(PengbaoHome), findsOneWidget);
    final scope = ProviderScope.containerOf(tester.element(find.byType(PengbaoHome)), listen: false);
    expect(scope.read(readAloudProvider.notifier), isA<PengbaoReadAloud>());
    expect(scope.exists(hiveAcrossBridgeProvider), isFalse);
    expect(scope.read(hiveSourcesProvider), isEmpty);
    expect(scope.read(featureSectionsProvider).expand((s) => s.items).any((item) => item.id == 'hive'), isFalse);
    expect(requests, isEmpty);
    await tapMobile(tester, find.byIcon(AppIcons.voice));
    expect(find.text('需要麦克风权限才能语音输入'), findsOneWidget);
    // The voice message is a SnackBar over the composer; let it leave before sending.
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    await tester.enterText(editor, 'still works');
    await tapMobile(tester, find.byIcon(AppIcons.send));
    expect(server.completions.single['messages'].last['content'], 'still works');
    expect(server.writes, hasLength(1));
    discovery.complete();
    await settle(tester);
    expect(requests, ['dsh/voice']);
    expect(find.text('reply'), findsOneWidget);
  });

  testWidgets('sign in enters the lightweight mobile shell with settings and devices', (tester) async {
    await service.signOut();
    final requests = denyPermissions(tester);
    await pumpMobile(tester, service);
    expect(find.byType(PengbaoHome), findsNothing);
    await tester.enterText(find.byType(TextField).first, 'phone@example.com');
    await tester.enterText(find.byType(TextField).last, 'test');
    await tapMobile(tester, find.text('登录'));
    expect(find.byType(PengbaoHome), findsOneWidget);
    expect(requests, isEmpty);
    expect(find.byKey(const ValueKey('usage-privacy-notice')), findsNothing);
    expect(find.byType(ChatHeader), findsOneWidget);
    expect(find.text('新对话'), findsWidgets);
    expect(find.byType(ChatEmptyState), findsOneWidget);
    expect(
      find.byWidgetPredicate((w) => w is Image && w.image == const AssetImage('assets/brand/pengbao.png')),
      findsWidgets,
    );
    expect(find.textContaining('在「本机」中'), findsOneWidget);
    expect(find.text('历史会话'), findsOneWidget);
    expect(find.byType(ModelChip), findsOneWidget);
    expect(find.byType(AttachButton), findsOneWidget);
    expect(find.byIcon(AppIcons.voice), findsOneWidget);
    expect(editor, findsOneWidget);
    await tapMobile(tester, find.byType(ModelChip));
    expect(find.text('选择模型'), findsOneWidget);
    expect(find.byType(ModelCardGrid<PengbaoModel>), findsOneWidget);
    await tapMobile(tester, find.text('Model').last);
    await openDevices(tester);
    expect(find.byKey(const ValueKey('device-local')), findsOneWidget);
    await tapMobile(tester, find.text('使用本机'));
    expect((await (await service.cloud()).devices()).local, isTrue);
    await drawer(tester);
    expect(find.text('搜索会话'), findsOneWidget);
    expect(find.text('云端会话'), findsOneWidget);
    expect(find.text('本地会话'), findsOneWidget);
    expect(find.text('同账号电脑'), findsOneWidget);
    expect(find.text('Web'), findsOneWidget);
    expect(find.text('直连鹏宝'), findsOneWidget);
    expect(find.text('引擎'), findsNothing);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-all-features')));
    expect(find.text('全部功能'), findsOneWidget);
    expect(find.byKey(const ValueKey('all-features-library')), findsOneWidget);
    expect(find.byKey(const ValueKey('all-features-bot-market')), findsOneWidget);
    expect(find.byKey(const ValueKey('all-features-settings')), findsOneWidget);
    await tester.tapAt(const Offset(200, 80));
    await settle(tester);
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-settings')));
    expect(find.text('账号与设置'), findsOneWidget);
    expect(find.text('鹏宝账号 · first'), findsOneWidget);
    expect(find.byKey(const ValueKey('pengbao-theme-system')), findsOneWidget);
    expect(find.byKey(const ValueKey('pengbao-sign-out')), findsOneWidget);
    expect(find.textContaining('登录 DeepSeek'), findsNothing);
    await tester.tapAt(const Offset(200, 80));
    await settle(tester);
    server.expired = server.denyRefresh = true;
    await expectLater(service.models(), throwsA(isA<PengbaoFailure>()));
    await settle(tester);
    expect(find.byType(PengbaoHome), findsNothing);
    expect(find.text('登录'), findsOneWidget);
  });

  testWidgets('restore both active conversations and keep Bot replies out of cloud history', (tester) async {
    server.webHistory();
    final bots = BotWorkspace(cloud);
    await bots.rememberCloud('c');
    await bots.mode(true);
    await tester.runAsync(() => bots.run('m', 'local only', Completer<void>()).join());
    service.close();
    service = server.service();
    await pumpMobile(tester, service);
    expect(find.text('answer'), findsNothing);
    expect(find.text('local only'), findsNothing);
    await switchTab(tester, 'Bots');
    expect(find.text('local only'), findsOneWidget);
    expect(find.text('answer'), findsNothing);
    await switchTab(tester, '会话');
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('cloud-session-c')));
    await settle(tester);
    expect(find.text('answer'), findsOneWidget);
    expect(find.text('local only'), findsNothing);
    expect(server.creates, 0);
    expect(server.writes, isEmpty);
    expect(jsonEncode(server.completions.single), isNot(contains('web-file')));
  });

  testWidgets('session drawer lists cached local chats beside cloud chats', (tester) async {
    const localRaw = {
      'id': 'local-1',
      'title': '本机缓存会话',
      'chat': {
        'history': {
          'messages': {
            'm1': {'id': 'm1', 'role': 'user', 'content': 'cached question'},
          },
          'currentId': 'm1',
        },
      },
    };
    await pumpMobile(
      tester,
      service,
      seedCache: (cache) async {
        cache.saveChat('first', 'local-1', localRaw);
        cache.saveTitles('first', const [(id: 'c', title: 'Web')]);
      },
    );
    await drawer(tester);
    expect(find.text('云端会话'), findsOneWidget);
    expect(find.text('本地会话'), findsOneWidget);
    expect(find.text('本机缓存会话'), findsOneWidget);
    expect(find.text('Web'), findsOneWidget);
  });

  testWidgets('keyboard inset moves the composer without rebuilding the chat page', (tester) async {
    await pumpMobile(tester, service);
    final chrome = tester.widget<ChatChrome>(find.byType(ChatChrome));
    for (final inset in [80.0, 160.0, 300.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pump();
      expect(identical(tester.widget<ChatChrome>(find.byType(ChatChrome)), chrome), isTrue);
      final composer = tester.getRect(find.byType(Composer));
      expect(composer.bottom, lessThanOrEqualTo(844 - inset + 0.5));
    }
    await settle(tester);
    final composer = tester.getRect(find.byType(Composer));
    expect(composer.bottom, lessThanOrEqualTo(844 - 300 + 0.5));
  });

  testWidgets('device picker lists offline devices and opens cached history read-only', (tester) async {
    await const FlutterSecureStorage().write(key: 'pengbao.device.pengbao.ecombus.net.first', value: 'this-phone');
    server.devices = [
      {'id': 'studio', 'name': 'Studio', 'online': true},
      {'id': 'laptop', 'name': 'Laptop', 'online': false},
    ];
    await cloud.cacheSessions('laptop', [
      SessionSummary.fromJson({
        'sessionId': 'cached-1',
        'updatedAt': 1,
        'running': false,
        'blank': false,
        'agentAvailable': true,
        'projections': {
          'asOfSeq': 1,
          'values': {'title': 'Cached task'},
        },
      }),
    ]);
    await cloud.cacheMessages('laptop', 'cached-1', [
      {'role': 'user', 'content': 'old question'},
      {'role': 'assistant', 'content': 'old answer'},
    ]);
    await pumpMobile(tester, service);
    await openDevices(tester);
    expect(find.text('Studio'), findsOneWidget);
    expect(find.text('Laptop'), findsOneWidget);
    expect(find.textContaining('在线'), findsWidgets);
    expect(find.textContaining('离线'), findsWidgets);
    await tapMobile(tester, find.text('Laptop').last);
    await settle(tester);
    expect(find.byType(ReadOnlyBar), findsOneWidget);
    expect(find.textContaining('Laptop 已离线'), findsOneWidget);
    expect(find.byType(Composer), findsNothing);
    await drawer(tester);
    expect(find.text('Cached task'), findsOneWidget);
    await tapMobile(tester, find.text('Cached task').last);
    await settle(tester);
    expect(find.text('old question'), findsOneWidget);
    expect(find.text('old answer'), findsOneWidget);
  });

  test('device session caches are isolated per account and cleared on switch or sign-out', () async {
    final session = SessionSummary.fromJson({
      'sessionId': 's1',
      'updatedAt': 1,
      'running': false,
      'blank': false,
      'agentAvailable': true,
      'projections': {
        'asOfSeq': 1,
        'values': {'title': 'Cached task'},
      },
    });
    server.devices = [
      {'id': 'd1', 'name': 'Studio', 'online': false},
    ];
    await cloud.devices();
    await cloud.rememberDevice('d1');
    await cloud.cacheSessions('d1', [session]);
    await cloud.cacheMessages('d1', 's1', [
      {'role': 'user', 'content': 'cached'},
    ]);
    expect((await cloud.cachedSessions('d1')).single.title, 'Cached task');
    expect(await cloud.cachedMessages('d1', 's1'), [
      {'role': 'user', 'content': 'cached'},
    ]);

    final store = const FlutterSecureStorage();
    server.account = 'second';
    final next = await service.cloud();
    expect(await store.read(key: 'pengbao.desktop.first.known'), isNull);
    expect(await store.read(key: 'pengbao.desktop.first.device.d1.sessions'), isNull);
    expect(await store.read(key: 'pengbao.desktop.first.device.d1.message.s1'), isNull);
    expect(await next.cachedSessions('d1'), isEmpty);

    await next.cacheSessions('d2', [session]);
    await next.cacheMessages('d2', 's2', [
      {'role': 'user', 'content': 'second'},
    ]);
    await next.rememberDevice('d2');
    await service.signOut();
    expect(await store.read(key: 'pengbao.desktop.second.device.d2.sessions'), isNull);
    expect(await store.read(key: 'pengbao.desktop.second.device.d2.message.s2'), isNull);
    expect(await store.read(key: 'pengbao.device.pengbao.ecombus.net.second'), isNull);
  });

  test('large device histories encode off the main isolate and round-trip through encrypted storage', () async {
    final rows = [
      for (var i = 0; i < 4; i++)
        {'role': 'assistant', 'content': '记录 $i ${'x' * 9000}'},
    ];
    await cloud.cacheMessages('d1', 'large', rows);
    final decoded = await cloud.cachedMessages('d1', 'large');
    expect(decoded, rows);
    final store = const FlutterSecureStorage();
    expect(await store.read(key: 'pengbao.desktop.first.device.d1.message.large'), isNotNull);
    expect(await store.read(key: 'pengbao.desktop.first.device.d1.messages'), isNotNull);

    // The in-memory index avoids rewriting the index row for the same session.
    await cloud.cacheMessages('d1', 'large', rows);
    await cloud.cacheMessages('d1', 'second', [
      {'role': 'user', 'content': 'second'},
    ]);
    await cloud.cacheMessages('d1', 'second', [
      {'role': 'user', 'content': 'second updated'},
    ]);
    expect(await cloud.cachedMessages('d1', 'second'), [
      {'role': 'user', 'content': 'second updated'},
    ]);
    expect(await store.read(key: 'pengbao.desktop.first.device.d1.messages'), contains('large'));
    expect(await store.read(key: 'pengbao.desktop.first.device.d1.messages'), contains('second'));
  });

  testWidgets('select, retry, send, refresh web history and isolate new draft', (tester) async {
    server.failedProcessing = true;
    await pumpMobile(tester, service, picker: _Picker());
    expect(server.uploads, 0);
    Future<void> tapStream(String label) async {
      await tester.tap(find.byTooltip(label));
      // Early SSE cancellation completes outside the binding's fake clock.
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await settle(tester);
    }

    await tapMobile(tester, find.byType(AttachButton));
    await tapMobile(tester, find.text('文件'));
    expect(find.text('文件处理失败'), findsOneWidget);
    server.failedProcessing = false;
    await tapStream('重试上传');
    expect(find.text('已上传'), findsOneWidget);
    await tester.enterText(editor, 'hello');
    server.offlineAppend = true;
    await tapMobile(tester, find.byIcon(AppIcons.send));
    server.offlineAppend = false;
    await tester.tap(find.text('重试保存'));
    await settle(tester);
    expect(server.completions, hasLength(1));
    expect(find.textContaining('demo.txt'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-new-chat')));
    await settle(tester);
    expect(find.textContaining('demo.txt'), findsNothing);
    await drawer(tester);
    await settle(tester);
    await tester.tap(find.text('hello'));
    await settle(tester);
    expect(find.textContaining('demo.txt'), findsOneWidget);
    server.nodes[server.cursor]['content'] = 'from web';
    await drawer(tester);
    await tapDrawerMore(tester, 'session-refresh');
    await tester.tapAt(const Offset(382, 300));
    await settle(tester);
    expect(find.text('from web'), findsOneWidget);
    await service.signOut();
    await settle(tester);
    expect(find.text('from web'), findsNothing);
    expect(find.text('登录'), findsOneWidget);
  });
}

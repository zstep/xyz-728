// The lightweight Pengbao shell: persistent three-tab state, edge-pulled
// drawers, cache-backed instant conversation open, sign-out cleanup and the
// one-shot update check.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/pengbao/pengbao_chat_cache.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/pengbao/pengbao_update.dart';
import 'package:dsh_app/ui/pengbao/pengbao_home.dart';
import 'package:dsh_app/update/installer.dart';
import 'package:dsh_app/update/update_http.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'mobile_harness.dart';

CloudJson _chatRaw(String answer) => {
  'id': 'c',
  'user_id': 'first',
  'title': 'Cached chat',
  'updated_at': 1,
  'chat': {
    'models': ['m'],
    'params': {},
    'history': {
      'messages': {
        'u1': {
          'id': 'u1',
          'role': 'user',
          'content': 'cached question',
          'childrenIds': ['a1'],
        },
        'a1': {
          'id': 'a1',
          'parentId': 'u1',
          'role': 'assistant',
          'content': answer,
          'done': true,
        },
      },
      'currentId': 'a1',
    },
  },
};

class _Server {
  Completer<void>? chatGate;
  bool failChat = false;
  bool failChats = false;
  String answer = 'fresh answer';
  final requested = <String>[];
  int modelCalls = 0;

  Future<http.Response> handle(http.Request req) async {
    final path = req.url.path;
    requested.add(path);
    switch (path) {
      case '/api/v1/auths/signin':
        return _json({'token': 'temporary'});
      case '/api/v1/auths/sessions':
      case '/api/v1/auths/sessions/refresh':
        return _json({'token': 'access', 'refresh_token': 'renew'});
      case '/api/v1/auths/signout':
        return _json(true);
      case '/api/v1/auths/':
        return _json({'id': 'first', 'role': 'user'});
      case '/api/v1/models':
        if (!failChats) modelCalls++;
        return _json({
          'data': [
            {'id': 'm', 'name': 'Model'},
          ],
        });
      case '/api/v1/desktop/devices':
        return _json({'devices': []});
      case '/api/v1/chats/list':
        return _json([
          {'id': 'c', 'title': 'Cached chat'},
        ]);
      case '/api/v1/chats/c':
        await chatGate?.future;
        if (failChat || failChats) return _json({'detail': 'offline'}, 503);
        return _json(_chatRaw(answer));
      case '/api/v1/knowledge/':
      case '/api/v1/webpages/search':
        return _json({'items': <Object?>[], 'total': 0});
      default:
        return _json({'detail': 'not found'}, 404);
    }
  }

  static http.Response _json(Object body, [int status = 200]) =>
      http.Response.bytes(utf8.encode(jsonEncode(body)), status);
}

class _Http implements UpdateHttp {
  _Http(this.onGet);
  final Future<UpdateHttpResponse> Function(Uri url) onGet;
  final calls = <Uri>[];

  @override
  Future<UpdateHttpResponse> get(
    Uri url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 15),
  }) {
    calls.add(url);
    return onGet(url);
  }
}

class _Installer implements UpdateInstaller {
  @override
  Future<InstalledApp> installedApp() async =>
      const InstalledApp(versionName: '2.3.3', versionCode: 100, abi: 'arm64');
  @override
  Future<bool> canRequestInstalls() async => true;
  @override
  Future<bool> openInstallPermission() async => true;
  @override
  Future<ApkInspection> inspect(String path) async => const ApkInspection(valid: true);
  @override
  Future<InstallResult> install(String path) async => const InstallResult(InstallStatus.success);
  @override
  Future<bool> openWithSystemInstaller(String path) async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Server server;
  late PengbaoService service;

  Future<void> signIn() async {
    FlutterSecureStorage.setMockInitialValues({});
    server = _Server();
    service = PengbaoService(client: MockClient(server.handle));
    expect(await service.signIn('', ''), isTrue);
  }

  setUp(signIn);
  tearDown(() => service.close());

  Future<void> seedCachedDebate(PengbaoChatCache cache) async {
    cache.saveTitles('first', const [(id: 'c', title: 'Cached chat')]);
    cache.saveChat('first', 'c', _chatRaw('cached answer'));
    cache.saveLastChat('first', 'c');
  }

  test('chat cache persists per account in SQLite and stays bounded in memory', () async {
    final dir = Directory.systemTemp.createTempSync('pengbao-cache-unit-');
    addTearDown(() {
      PengbaoChatCache.closeInstance();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    var cache = await PengbaoChatCache.openForTest(directory: dir.path, maxEntries: 3);
    cache.saveTitles('alice', const [(id: 'a', title: 'Alice chat')]);
    cache.saveChat('alice', 'a', _chatRaw('alice answer'));
    cache.saveDraft('alice', 'a', 'alice draft');
    cache.saveScrollOffset('alice', 'a', 123.5);
    cache.saveBot('alice', 'last', const {'id': 'pengbao'});
    cache.saveTitles('bob', const [(id: 'b', title: 'Bob chat')]);
    cache.saveDraft('bob', 'b', 'bob draft');

    // Close and reopen the same file: rows survive the process.
    PengbaoChatCache.closeInstance();
    cache = await PengbaoChatCache.openForTest(directory: dir.path, maxEntries: 3);
    expect(cache.titles('alice')!.single.title, 'Alice chat');
    expect(cache.chat('alice', 'a')!.path.last['content'], 'alice answer');
    expect(cache.draft('alice', 'a'), 'alice draft');
    expect(cache.scrollOffset('alice', 'a'), 123.5);
    expect(cache.bot('alice', 'last'), {'id': 'pengbao'});
    expect(cache.titles('bob')!.single.title, 'Bob chat');
    expect(cache.draft('bob', 'b'), 'bob draft');

    cache.clearAccount('alice');
    expect(cache.titles('alice'), isNull);
    expect(cache.chat('alice', 'a'), isNull);
    expect(cache.draft('bob', 'b'), 'bob draft');
    cache.clearAll();
    expect(cache.titles('bob'), isNull);

    for (var i = 0; i < 500; i++) {
      cache.saveDraft('alice', 'conv$i', 'draft $i');
    }
    expect(cache.memoryEntries, lessThanOrEqualTo(3));
  });

  testWidgets('three tabs keep drafts and do not reconnect on switch', (tester) async {
    await pumpMobile(tester, service);
    expect(find.byType(PengbaoHome), findsOneWidget);
    expect(server.modelCalls, 2); // session + bots each load once on first build
    await tester.enterText(editor, 'unsent session draft');
    await switchTab(tester, 'Bots');
    expect(find.text('unsent session draft'), findsNothing);
    await tester.enterText(editor, 'unsent bot draft');
    await switchTab(tester, '发现');
    expect(find.text('资料库'), findsOneWidget);
    expect(find.text('最近'), findsOneWidget);
    expect(find.text('我的资料'), findsOneWidget);
    expect(find.text('团队空间'), findsOneWidget);
    await switchTab(tester, '会话');
    expect(tester.widget<TextField>(editor).controller!.text, 'unsent session draft');
    await switchTab(tester, 'Bots');
    expect(tester.widget<TextField>(editor).controller!.text, 'unsent bot draft');
    expect(server.modelCalls, 2);
  });

  testWidgets('left edge swipe opens drawers and right edge opens the task panel', (tester) async {
    await pumpMobile(tester, service);
    await tester.dragFrom(const Offset(8, 320), const Offset(160, 320));
    await settle(tester);
    expect(find.byKey(const ValueKey('session-drawer')), findsOneWidget);
    expect(find.byKey(const ValueKey('pengbao-all-features')), findsOneWidget);
    expect(find.byKey(const ValueKey('pengbao-settings')), findsOneWidget);
    await closeDrawer(tester);

    await switchTab(tester, 'Bots');
    await tester.dragFrom(const Offset(382, 320), const Offset(-160, 0));
    await settle(tester);
    expect(find.byKey(const ValueKey('bots-tasks-panel')), findsOneWidget);
    expect(find.text('暂无任务'), findsOneWidget);
  });

  testWidgets('Bots drawer combines phone and cached desktop rows and offline creation prompts', (tester) async {
    await pumpMobile(tester, service);
    await switchTab(tester, 'Bots');
    await tapMobile(tester, find.byKey(const ValueKey('bots-create')));
    expect(find.text('创建 Bot'), findsOneWidget);
    expect(find.text('创建群聊'), findsOneWidget);
    expect(find.text('从 Bot 市场选用'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('create-group')));
    expect(find.byKey(const ValueKey('bots-title')), findsOneWidget);
    expect(find.text('桌面离线，创建群聊需要桌面在线'), findsOneWidget);
    await botsDrawer(tester);
    expect(find.text('Bot 与群聊会话'), findsOneWidget);
    expect(find.byKey(const ValueKey('desk-room-empty')), findsOneWidget);
    expect(find.byKey(const ValueKey('bots-memory')), findsOneWidget);
    expect(find.byKey(const ValueKey('bots-market')), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('bots-memory')));
    expect(find.textContaining('记忆'), findsWidgets);
    expect(find.textContaining('手机 Bot 的本机记忆'), findsOneWidget);
  });

  testWidgets('session opens cached conversation instantly, refreshes silently and keeps cache on failure', (tester) async {
    server.chatGate = Completer<void>();
    late PengbaoChatCache cache;
    await pumpMobile(tester, service, seedCache: (c) async {
      cache = c;
      await seedCachedDebate(c);
    });
    // The refresh is still blocked on the server; the cached thread is already visible.
    expect(find.text('cached answer'), findsOneWidget);
    expect(find.text('cached question'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(cache.titles('first')!.single.id, 'c');

    server.answer = 'fresh answer';
    server.chatGate!.complete();
    server.chatGate = null;
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await settle(tester);
    expect(find.text('fresh answer'), findsOneWidget);
    expect(find.text('cached answer'), findsNothing);

    // A later refresh failure keeps the already-shown content and explains it.
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('session-refresh')));
    await closeDrawer(tester);
    server.failChat = true;
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('session-refresh')));
    await closeDrawer(tester);
    await settle(tester);
    expect(find.text('fresh answer'), findsOneWidget);
    expect(find.text('刷新失败，已显示缓存内容'), findsOneWidget);
  });

  testWidgets('signing out from settings clears the account cache', (tester) async {
    late PengbaoChatCache cache;
    await pumpMobile(tester, service, seedCache: (c) async {
      cache = c;
      await seedCachedDebate(c);
    });
    expect(cache.titles('first'), isNotNull);
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-settings')));
    expect(find.text('账号与设置'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-sign-out')));
    expect(find.text('退出登录？'), findsOneWidget);
    await tapMobile(tester, find.widgetWithText(FilledButton, '退出登录'));
    await settle(tester);
    expect(find.text('使用鹏宝账号登录'), findsOneWidget);
    expect(cache.titles('first'), isNull);
    expect(cache.chats('first'), isEmpty);
    expect(cache.lastChat('first'), isNull);
  });

  testWidgets('the update check runs once after launch and still works', (tester) async {
    final http = _Http((url) async {
      final bytes = utf8.encode(jsonEncode({'available': false, 'platforms': []}));
      return UpdateHttpResponse(
        status: 200,
        headers: const {'content-type': 'application/json'},
        contentLength: bytes.length,
        body: Stream.value(bytes),
      );
    });
    final updater = PengbaoUpdateController(
      http: http,
      installer: _Installer(),
      origin: Uri.parse(pengbaoUpdateOrigin),
      directory: () async => Directory.systemTemp.createTempSync('pengbao-update-'),
    );
    addTearDown(updater.dispose);
    await pumpMobile(tester, service, updater: updater);
    expect(http.calls, isEmpty);
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await settle(tester);
    expect(http.calls, hasLength(1));
    expect(updater.phase, PengbaoUpdatePhase.upToDate);
    await tester.pump(const Duration(seconds: 10));
    await settle(tester);
    expect(http.calls, hasLength(1));
  });
}

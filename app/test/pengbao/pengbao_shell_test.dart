// The lightweight Pengbao shell: persistent three-tab state, edge-pulled
// drawers, cache-backed instant conversation open, sign-out cleanup and the
// one-shot update check.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/pengbao/pengbao_chat_cache.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/pengbao/pengbao_update.dart';
import 'package:dsh_app/ui/chat/chat_header.dart';
import 'package:dsh_app/ui/chat/composer.dart';
import 'package:dsh_app/ui/common/pressable.dart';
import 'package:dsh_app/ui/pengbao/pengbao_home.dart';
import 'package:dsh_app/ui/pengbao/pengbao_widgets.dart';
import 'package:dsh_app/ui/settings/appearance/appearance_page.dart' show PalettePicker;
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_app/update/installer.dart';
import 'package:dsh_app/update/update_http.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import 'mobile_harness.dart';

CloudJson _chatRaw(String answer, {String account = 'first'}) => {
  'id': 'c',
  'user_id': account,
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
  String account = 'first';
  List<CloudJson> chatRows = [
    {'id': 'c', 'title': 'Cached chat'},
  ];
  Completer<void>? chatGate;
  Completer<void>? completionGate;
  Completer<void>? completionArrived;
  StreamController<String>? completionStream;
  CloudJson? chatPayload;
  bool failChat = false;
  bool failChats = false;
  String answer = 'fresh answer';
  final requested = <String>[];
  int modelCalls = 0;

  Future<http.StreamedResponse> handleStreamed(http.BaseRequest request, http.ByteStream body) async {
    final bytes = await body.toBytes();
    if (request.url.path == '/api/v1/chat/completions' && completionStream != null) {
      completionArrived?.complete();
      await completionGate?.future;
      return http.StreamedResponse(
        completionStream!.stream.map(utf8.encode),
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    }
    final req = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = bytes;
    final response = await handle(req);
    return http.StreamedResponse(http.ByteStream.fromBytes(response.bodyBytes), response.statusCode, headers: response.headers);
  }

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
        return _json({'id': account, 'role': 'user'});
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
        return _json(chatRows);
      case '/api/v1/chats/c':
        await chatGate?.future;
        if (failChat || failChats) return _json({'detail': 'offline'}, 503);
        return _json(chatPayload ?? _chatRaw(answer, account: account));
      case '/api/v1/chat/completions':
        completionArrived?.complete();
        await completionGate?.future;
        return http.Response(
          'data: {"choices":[{"delta":{"content":"streamed reply"}}]}\n\ndata: [DONE]\n\n',
          200,
        );
      case '/api/v1/chats/new':
        return _json({
          'id': 'c',
          'user_id': account,
          'title': 'New chat',
          'chat': {
            'models': ['m'],
            'history': {'messages': {}, 'currentId': null},
          },
          'write_access': true,
        });
      case '/api/v1/chats/c/messages':
        return _json(true);
      case '/api/v1/knowledge/spaces':
        return _json({'spaces': <Object?>[], 'total': 0});
      case '/api/v1/knowledge/items':
        return _json({'items': <Object?>[], 'total': 0, 'has_more': false});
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

/// A long conversation whose messages each span several lines, so the newest
/// message starts far below the top of the viewport.
CloudJson _longChatRaw({int count = 24}) {
  final messages = <String, CloudJson>{};
  for (var i = 0; i < count; i++) {
    final id = 'm$i';
    final role = i.isEven ? 'user' : 'assistant';
    final content = i == count - 1
        ? '[最新消息]\n\n${'这是最新的回复内容，需要保持在屏幕底部。' * 6}'
        : '[消息-$i]\n\n${'较早的历史内容片段。' * 8}';
    messages[id] = {
      'id': id,
      'role': role,
      if (i > 0) 'parentId': 'm${i - 1}',
      'content': content,
      'timestamp': 1,
      if (role == 'assistant') 'done': true,
    };
  }
  return {
    'id': 'c',
    'user_id': 'first',
    'title': 'Long chat',
    'updated_at': 1,
    'chat': {
      'models': ['m'],
      'params': {},
      'history': {'messages': messages, 'currentId': 'm${count - 1}'},
    },
    'write_access': true,
  };
}

Finder get _messageList => find.byKey(const ValueKey('pengbao-message-list'));

ScrollPosition _messageScroll(WidgetTester tester) =>
    tester.state<ScrollableState>(find.descendant(of: _messageList, matching: find.byType(Scrollable))).position;

Future<void> _waitUntil(WidgetTester tester, bool Function() ready, {int attempts = 200}) async {
  for (var i = 0; i < attempts && !ready(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue);
}

/// A fully visible history marker inside the message viewport.
String? _visibleMarker(WidgetTester tester) {
  final list = tester.getRect(_messageList);
  for (var i = 0; i < 23; i++) {
    final marker = '[消息-$i]';
    final finder = find.textContaining(marker);
    if (finder.evaluate().isEmpty) continue;
    final rect = tester.getRect(finder.first);
    if (rect.top >= list.top && rect.bottom <= list.bottom) return marker;
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Server server;
  late PengbaoService service;

  Future<void> signIn() async {
    FlutterSecureStorage.setMockInitialValues({});
    server = _Server();
    service = PengbaoService(client: MockClient.streaming(server.handleStreamed));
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

  test('chat cache memory LRU is byte bounded and evicted rows stay readable', () async {
    final dir = Directory.systemTemp.createTempSync('pengbao-cache-bytes-');
    addTearDown(() {
      PengbaoChatCache.closeInstance();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final cache = await PengbaoChatCache.openForTest(directory: dir.path, maxEntries: 100, maxBytes: 1200);
    final slice = 'x' * 700;
    for (var i = 0; i < 5; i++) {
      cache.saveDraft('alice', 'c$i', slice);
    }
    expect(cache.memoryEntries, 1);
    expect(cache.memoryBytes, lessThanOrEqualTo(1200));
    // SQLite still has every row after memory eviction.
    expect(cache.draft('alice', 'c0'), slice);
    expect(cache.draft('alice', 'c4'), slice);
    expect(cache.memoryBytes, lessThanOrEqualTo(1200));
    // A single row larger than the byte budget never enters memory.
    cache.saveDraft('alice', 'huge', 'y' * 5000);
    expect(cache.draft('alice', 'huge'), 'y' * 5000);
    expect(cache.memoryBytes, lessThanOrEqualTo(1200));
  });

  test('chat cache writes large payloads off the main isolate and keeps format compatibility', () async {
    final dir = Directory.systemTemp.createTempSync('pengbao-cache-large-');
    addTearDown(() {
      PengbaoChatCache.closeInstance();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    var cache = await PengbaoChatCache.openForTest(
      directory: dir.path,
      maxEntries: 10,
      maxBytes: 16 * 1024 * 1024,
    );
    final big = <String, dynamic>{
      'id': 'big',
      'user_id': 'first',
      'title': '大历史',
      'updated_at': 2,
      'chat': {
        'models': ['m'],
        'history': {
          'messages': {
            'u1': {'id': 'u1', 'role': 'user', 'content': '长问题 ' * 4000, 'childrenIds': ['a1']},
            'a1': {
              'id': 'a1',
              'parentId': 'u1',
              'role': 'assistant',
              'content': '长回答 ' * 4000,
              'done': true,
            },
          },
          'currentId': 'a1',
        },
      },
    };
    expect(pengbaoJsonBytesEstimate(big), greaterThan(PengbaoChatCache.largeWriteThreshold));
    cache.saveChat('first', 'big', big);
    expect(cache.chat('first', 'big')!.path.last['content'], '长回答 ' * 4000);
    await cache.flush();
    PengbaoChatCache.closeInstance();
    cache = await PengbaoChatCache.openForTest(directory: dir.path, maxEntries: 10, maxBytes: 16 * 1024 * 1024);
    final loaded = cache.chat('first', 'big');
    expect(loaded, isNotNull);
    expect(loaded!.path.last['content'], '长回答 ' * 4000);
    expect(cache.chats('first').map((chat) => chat.id), contains('big'));
    expect(cache.chats('first').single.revision, isNotEmpty);

    // A large write cleared before flush never comes back after restart.
    final gone = {...big, 'id': 'gone', 'title': '已清除'};
    cache.saveChat('first', 'gone', gone);
    cache.clearAccount('first');
    await cache.flush();
    PengbaoChatCache.closeInstance();
    cache = await PengbaoChatCache.openForTest(directory: dir.path);
    expect(cache.chat('first', 'gone'), isNull);
    expect(cache.chat('first', 'big'), isNull);
  });

  test('chat cache lets a newer small write win over an older large snapshot', () async {
    final dir = Directory.systemTemp.createTempSync('pengbao-cache-order-');
    addTearDown(() {
      PengbaoChatCache.closeInstance();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    var cache = await PengbaoChatCache.openForTest(
      directory: dir.path,
      maxEntries: 10,
      maxBytes: 16 * 1024 * 1024,
    );
    final big = <String, dynamic>{
      'items': [for (var i = 0; i < 4000; i++) '第 $i 条资料 ${'内容' * 8}'],
    };
    expect(pengbaoJsonBytesEstimate(big), greaterThan(PengbaoChatCache.largeWriteThreshold));

    // Superseded while the large write is still debounced.
    cache.saveLibrary('alice', big);
    cache.saveLibrary('alice', {
      'items': ['small'],
    });
    await cache.flush();
    PengbaoChatCache.closeInstance();
    cache = await PengbaoChatCache.openForTest(
      directory: dir.path,
      maxEntries: 10,
      maxBytes: 16 * 1024 * 1024,
    );
    expect(cache.library('alice'), {
      'items': ['small'],
    });

    // Superseded after the debounce fired and the old snapshot is in flight.
    cache.saveLibrary('alice', big);
    await Future<void>.delayed(const Duration(milliseconds: 70));
    cache.saveLibrary('alice', {
      'items': ['newer'],
    });
    await cache.flush();
    PengbaoChatCache.closeInstance();
    cache = await PengbaoChatCache.openForTest(directory: dir.path);
    expect(cache.library('alice'), {
      'items': ['newer'],
    });
  });

  test('chat cache reads rows written in the legacy schema format', () async {
    final dir = Directory.systemTemp.createTempSync('pengbao-cache-legacy-');
    addTearDown(() {
      PengbaoChatCache.closeInstance();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final legacy = sqlite3.open('${dir.path}/chat_cache.sqlite3');
    legacy.execute('''
      CREATE TABLE cache (
        account TEXT NOT NULL,
        kind TEXT NOT NULL,
        key TEXT NOT NULL,
        value TEXT NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (account, kind, key)
      )
    ''');
    void insert(String kind, String key, String value) => legacy.execute(
      'INSERT INTO cache (account, kind, key, value, updated_at) VALUES (?, ?, ?, ?, ?)',
      ['legacy', kind, key, value, 1],
    );
    insert('chat', 'c1', jsonEncode({..._chatRaw('legacy answer'), 'id': 'c1'}));
    insert('titles', 'list', jsonEncode([{'id': 'c1', 'title': 'Cached chat'}]));
    insert('draft', 'c1', 'legacy draft');
    legacy.close();

    final cache = await PengbaoChatCache.openForTest(directory: dir.path);
    expect(cache.titles('legacy')!.single.title, 'Cached chat');
    expect(cache.chat('legacy', 'c1')!.path.last['content'], 'legacy answer');
    expect(cache.chats('legacy').single.id, 'c1');
    expect(cache.draft('legacy', 'c1'), 'legacy draft');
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
    expect(find.text('团队资料'), findsOneWidget);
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
    await tapDrawerMore(tester, 'session-refresh');
    await closeDrawer(tester);
    server.failChat = true;
    await drawer(tester);
    await tapDrawerMore(tester, 'session-refresh');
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

  testWidgets('bottom navigation shows only compact icons with accessibility labels', (tester) async {
    await pumpMobile(tester, service);
    const keys = ['pengbao-nav-bots', 'pengbao-nav-sessions', 'pengbao-nav-discover'];
    for (final key in keys) {
      final finder = find.byKey(ValueKey(key));
      expect(finder, findsOneWidget);
      expect(find.descendant(of: finder, matching: find.byType(Text)), findsNothing);
    }
    // Compact bar height (52 + bottom safe area handled by SafeArea).
    expect(tester.getSize(find.byKey(const ValueKey('pengbao-nav-sessions'))).height, closeTo(52, 0.01));
    final semantics = tester.ensureSemantics();
    expect(tester.getSemantics(find.byKey(const ValueKey('pengbao-nav-bots'))).label, 'Bots');
    expect(tester.getSemantics(find.byKey(const ValueKey('pengbao-nav-sessions'))).label, '会话');
    expect(tester.getSemantics(find.byKey(const ValueKey('pengbao-nav-discover'))).label, '发现');
    semantics.dispose();
  });

  testWidgets('composer sits directly above the bottom bar and respects bottom safe area once', (tester) async {
    tester.view.padding = const FakeViewPadding(bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(bottom: 34);
    await pumpMobile(tester, service);
    final navTop = tester.getRect(find.byKey(const ValueKey('pengbao-nav-sessions'))).top;
    final composer = tester.getRect(find.byType(Composer));
    expect(composer.bottom, lessThanOrEqualTo(navTop));
    expect(navTop - composer.bottom, lessThanOrEqualTo(18));
    expect(find.byType(Composer), findsOneWidget);

    await switchTab(tester, 'Bots');
    final botsNavTop = tester.getRect(find.byKey(const ValueKey('pengbao-nav-bots'))).top;
    final botsComposer = tester.getRect(find.byType(Composer));
    expect(botsComposer.bottom, lessThanOrEqualTo(botsNavTop));
    expect(botsNavTop - botsComposer.bottom, lessThanOrEqualTo(12));
  });

  testWidgets('full-content horizontal swipes open both drawers on Bots and sessions', (tester) async {
    await pumpMobile(tester, service);
    // Session: swipe right anywhere on the content opens the session drawer.
    await tester.dragFrom(const Offset(120, 320), const Offset(180, 0));
    await settle(tester);
    expect(find.byKey(const ValueKey('session-drawer')), findsOneWidget);
    await closeDrawer(tester);

    // Session: swipe left opens the right panel.
    await tester.dragFrom(const Offset(270, 320), const Offset(-180, 0));
    await settle(tester);
    expect(find.byKey(const ValueKey('session-tasks-panel')), findsOneWidget);
    await closeDrawer(tester);

    await switchTab(tester, 'Bots');
    await tester.dragFrom(const Offset(100, 260), const Offset(180, 0));
    await settle(tester);
    expect(find.byKey(const ValueKey('bots-drawer')), findsOneWidget);
    await closeDrawer(tester);
    await tester.dragFrom(const Offset(290, 260), const Offset(-180, 0));
    await settle(tester);
    expect(find.byKey(const ValueKey('bots-tasks-panel')), findsOneWidget);
  });

  testWidgets('cloud generation keeps the composer, removes progress bars and exposes stop', (tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('dsh/diagnostics'), (call) async {
      if (call.method != 'info') return null;
      return {
        'app': {'versionName': '2.3.3', 'versionCode': 1, 'abi': 'arm64-v8a'},
        'device': {'platform': 'android'},
      };
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('dsh/app'),
      (call) async => call.method == 'getTimeZoneId' ? 'Asia/Shanghai' : null,
    );
    addTearDown(() {
      messenger.setMockMethodCallHandler(const MethodChannel('dsh/diagnostics'), null);
      messenger.setMockMethodCallHandler(const MethodChannel('dsh/app'), null);
    });
    server.completionGate = Completer<void>();
    await pumpMobile(tester, service);
    await tester.enterText(editor, 'hello');
    await tapMobile(tester, find.byIcon(AppIcons.send));
    for (var i = 0; i < 100 && !server.requested.contains('/api/v1/chat/completions'); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(server.requested, contains('/api/v1/chat/completions'));
    await tester.pump();
    expect(find.byType(Composer), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byKey(const ValueKey('pengbao-generating-hint')), findsOneWidget);
    expect(find.byIcon(AppIcons.stopGenerating), findsOneWidget);

    // Typing while it runs keeps the field editable and shows a visible stop action.
    await tester.enterText(editor, 'follow up');
    await tester.pump();
    expect(tester.widget<TextField>(editor).controller!.text, 'follow up');
    expect(find.byKey(const ValueKey('session-stop')), findsOneWidget);

    server.completionGate!.complete();
    for (var i = 0; i < 60 && find.textContaining('streamed reply').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.textContaining('streamed reply'), findsWidgets);
  });

  testWidgets('switching account clears cached conversations and reloads the new account', (tester) async {
    server.chatGate = Completer<void>();
    late PengbaoChatCache cache;
    await pumpMobile(
      tester,
      service,
      seedCache: (c) async {
        cache = c;
        await seedCachedDebate(c);
      },
    );
    expect(find.text('cached answer'), findsOneWidget);
    // Sign out through settings.
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-settings')));
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-sign-out')));
    await tapMobile(tester, find.widgetWithText(FilledButton, '退出登录'));
    await settle(tester);
    expect(find.text('使用鹏宝账号登录'), findsOneWidget);
    expect(cache.titles('first'), isNull);
    expect(cache.chats('first'), isEmpty);

    server.account = 'second';
    server.chatRows = [
      {'id': 'c2', 'title': 'Second chat'},
    ];
    await tester.enterText(find.byType(TextField).first, 'second@example.com');
    await tester.enterText(find.byType(TextField).last, 'secret');
    await tapMobile(tester, find.text('登录'));
    expect(find.byType(PengbaoHome), findsOneWidget);
    expect(find.text('cached answer'), findsNothing);
    await drawer(tester);
    expect(find.text('Second chat'), findsOneWidget);
    expect(find.text('Cached chat'), findsNothing);
  });

  testWidgets('theme selection applies live, persists, and defaults to translucent glass', (tester) async {
    await pumpMobile(tester, service);
    BuildContext shellContext() => tester.element(find.byKey(const ValueKey('pengbao-nav-sessions')));
    final surfaces = DshSurfaces.of(shellContext());
    expect(surfaces.blurEnabled, isTrue);
    expect(surfaces.chrome.fill.a, lessThan(255));
    expect(DshThemeStyle.of(shellContext()).packId, isNull);

    await tapMobile(tester, find.byKey(const ValueKey('pengbao-nav-sessions')));
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-all-features')));
    await tapMobile(tester, find.byKey(const ValueKey('all-features-appearance')));
    expect(find.text('外观与主题'), findsOneWidget);

    // Theme mode switches the whole shell immediately.
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-theme-dark')));
    await settle(tester);
    expect(Theme.of(shellContext()).brightness, Brightness.dark);

    // Palette selection persists and applies.
    final swatches = find.descendant(of: find.byType(PalettePicker), matching: find.byType(Pressable));
    expect(swatches, findsAtLeastNWidgets(4));
    await tapMobile(tester, swatches.at(1));
    await settle(tester);
    final empty = await tester.runAsync(() => SharedPreferences.getInstance());
    expect(empty!.getString('appearance.preset'), 'daiqing');

    // Built-in theme pack applies on top of the selected palette.
    final pack = find.byKey(const ValueKey('theme-pack-paper'));
    await tester.ensureVisible(pack);
    await settle(tester);
    await tapMobile(tester, pack);
    await settle(tester);
    expect(DshThemeStyle.of(shellContext()).packId, 'paper');

    // Glass blur toggle persists and turns the surfaces opaque.
    final blur = find.byKey(const ValueKey('pengbao-glass-blur'));
    await tester.ensureVisible(blur);
    await settle(tester);
    await tapMobile(tester, blur);
    await settle(tester);
    expect(DshSurfaces.of(shellContext()).blurEnabled, isFalse);
    expect((await tester.runAsync(() => SharedPreferences.getInstance()))!.getBool('performance.blur'), isFalse);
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

  testWidgets('long cloud chat opens at the newest message and streaming keeps pinned or holds history', (tester) async {
    final long = _longChatRaw();
    server.chatPayload = long;
    server.chatRows = [
      {'id': 'c', 'title': 'Long chat'},
    ];
    final stream = server.completionStream = StreamController<String>();
    server.completionArrived = Completer<void>();
    addTearDown(() async {
      if (!stream.isClosed) await stream.close();
    });
    await pumpMobile(
      tester,
      service,
      seedCache: (cache) async {
        cache.saveTitles('first', const [(id: 'c', title: 'Long chat')]);
        cache.saveChat('first', 'c', long);
        cache.saveLastChat('first', 'c');
      },
    );
    await _waitUntil(tester, () => _messageList.evaluate().isNotEmpty);
    await settle(tester);
    var position = _messageScroll(tester);
    expect(position.maxScrollExtent, greaterThan(600));
    // Reversed list: offset zero is the newest message at the bottom.
    expect(position.pixels, closeTo(0, 0.01));
    final latest = find.textContaining('[最新消息]');
    expect(latest, findsOneWidget);
    expect(tester.getRect(latest).top, greaterThanOrEqualTo(tester.getRect(_messageList).top));
    expect(tester.getRect(latest).bottom, lessThanOrEqualTo(tester.getRect(_messageList).bottom + 1));
    expect(find.textContaining('[消息-0]'), findsNothing);

    // A streamed reply keeps the bottom pinned while its bubble grows.
    await tester.enterText(editor, '继续');
    await tapMobile(tester, find.byIcon(AppIcons.send));
    await _waitUntil(tester, () => server.completionArrived?.isCompleted == true);
    void write(String text) =>
        stream.add('data: ${jsonEncode({'choices': [{'delta': {'content': text}}]})}\n\n');
    write('流式开头\n\n');
    await tester.pump();
    await settle(tester);
    expect(find.textContaining('流式开头'), findsWidgets);
    position = _messageScroll(tester);
    expect(position.pixels, closeTo(0, 0.01));
    expect(
      tester.getRect(find.textContaining('流式开头').last).bottom,
      lessThanOrEqualTo(tester.getRect(_messageList).bottom + 1),
    );

    // A small scroll keeps the streaming bubble in view: its growth still
    // rebuilds only the tail, yet must hold the visible history in place.
    await tester.drag(_messageList, const Offset(0, 80));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(_messageScroll(tester).pixels, greaterThan(30));
    final nearAnchor = find.textContaining('[最新消息]');
    expect(nearAnchor, findsOneWidget);
    final nearAnchorY = tester.getRect(nearAnchor).top;
    for (var i = 0; i < 4; i++) {
      write('近底部流式 $i\n\n');
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await settle(tester);
    expect(_messageScroll(tester).pixels, greaterThan(30));
    expect(nearAnchor, findsOneWidget);
    expect(tester.getRect(nearAnchor).top, closeTo(nearAnchorY, 1.5));
    await tester.drag(_messageList, const Offset(0, -5000));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.5));

    // Scroll back into history while the reply is still streaming.
    await tester.drag(_messageList, const Offset(0, 360));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    position = _messageScroll(tester);
    expect(position.pixels, greaterThan(100));
    final anchor = _visibleMarker(tester);
    expect(anchor, isNotNull);
    final anchorY = tester.getRect(find.textContaining(anchor!).first).top;

    for (var i = 0; i < 12; i++) {
      write('流式段落 $i\n\n${'这是不断增长的流式回复内容。' * 6}\n\n');
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await settle(tester);
    position = _messageScroll(tester);
    expect(position.pixels, greaterThan(100));
    expect(find.textContaining(anchor), findsWidgets);
    expect(tester.getRect(find.textContaining(anchor).first).top, closeTo(anchorY, 1.5));
    expect(find.textContaining('流式段落 11'), findsNothing);

    // Returning to the bottom resumes following.
    await tester.drag(_messageList, const Offset(0, -5000));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await settle(tester);
    position = _messageScroll(tester);
    expect(position.pixels, closeTo(0, 0.5));
    write('尾部追加内容\n\n');
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 100));
    position = _messageScroll(tester);
    expect(position.pixels, closeTo(0, 0.5));
    expect(find.textContaining('尾部追加内容'), findsOneWidget);
    expect(
      tester.getRect(find.textContaining('尾部追加内容')).bottom,
      lessThanOrEqualTo(tester.getRect(_messageList).bottom + 1),
    );

    stream.add('data: [DONE]\n\n');
    await stream.close();
    await settle(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('cloud refresh rebuilds in place and reopening from the list lands at the bottom', (tester) async {
    final long = _longChatRaw();
    server.chatPayload = long;
    server.chatRows = [
      {'id': 'c', 'title': 'Long chat'},
    ];
    await pumpMobile(
      tester,
      service,
      seedCache: (cache) async {
        cache.saveTitles('first', const [(id: 'c', title: 'Long chat')]);
        cache.saveChat('first', 'c', long);
        cache.saveLastChat('first', 'c');
      },
    );
    await _waitUntil(tester, () => _messageList.evaluate().isNotEmpty);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.01));

    await tester.drag(_messageList, const Offset(0, 360));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final held = _messageScroll(tester).pixels;
    expect(held, greaterThan(100));
    final anchor = _visibleMarker(tester);
    expect(anchor, isNotNull);
    final anchorY = tester.getRect(find.textContaining(anchor!).first).top;

    // Refreshing the conversation rebuilds the body without moving the reader.
    await drawer(tester);
    await tapDrawerMore(tester, 'session-refresh');
    await closeDrawer(tester);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(held, 1));
    expect(tester.getRect(find.textContaining(anchor).first).top, closeTo(anchorY, 1.5));

    // Re-opening the same conversation from the drawer starts at the newest message.
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('cloud-session-c')));
    await closeDrawer(tester);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.01));
    expect(find.textContaining('[最新消息]'), findsOneWidget);
  });

  testWidgets('keyboard inset keeps the cloud chat pinned and holds scrolled history', (tester) async {
    final long = _longChatRaw();
    server.chatPayload = long;
    server.chatRows = [
      {'id': 'c', 'title': 'Long chat'},
    ];
    await pumpMobile(
      tester,
      service,
      seedCache: (cache) async {
        cache.saveTitles('first', const [(id: 'c', title: 'Long chat')]);
        cache.saveChat('first', 'c', long);
        cache.saveLastChat('first', 'c');
      },
    );
    await _waitUntil(tester, () => _messageList.evaluate().isNotEmpty);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.01));

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.5));
    expect(
      tester.getRect(find.textContaining('[最新消息]')).bottom,
      lessThanOrEqualTo(tester.getRect(_messageList).bottom + 1),
    );
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.5));

    await tester.drag(_messageList, const Offset(0, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final held = _messageScroll(tester).pixels;
    expect(held, greaterThan(100));
    final anchor = _visibleMarker(tester);
    expect(anchor, isNotNull);
    final anchorY = tester.getRect(find.textContaining(anchor!).first).top;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    await settle(tester);
    expect(_messageScroll(tester).pixels, greaterThan(100));
    expect(tester.getRect(find.textContaining(anchor).first).top, closeTo(anchorY, 1.5));
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    await settle(tester);
    expect(tester.getRect(find.textContaining(anchor).first).top, closeTo(anchorY, 1.5));
  });
  testWidgets('shell drawers are full-height overlays that cover and block the bottom bar', (tester) async {
    await pumpMobile(tester, service);
    final headerBefore = tester.widget<ChatHeader>(find.byType(ChatHeader));
    // Full-content swipe also starts on the header area.
    await tester.dragFrom(const Offset(180, 70), const Offset(180, 0));
    await settle(tester);
    final rect = tester.getRect(find.byKey(const ValueKey('session-drawer')));
    expect(rect.top, 0);
    expect(rect.bottom, 844);
    expect(rect.left, 0);
    expect(rect.width, closeTo((390 * 0.86).clamp(320.0, 380.0), 0.5));
    // Opening the drawer does not rebuild the chat page.
    expect(identical(tester.widget<ChatHeader>(find.byType(ChatHeader)), headerBefore), isTrue);
    // The bottom bar is covered by the drawer and the scrim: not hit-testable,
    // and tapping its old spot neither switches tab nor dismisses via the bar.
    expect(find.byKey(const ValueKey('pengbao-nav-sessions')).hitTestable(), findsNothing);
    await tester.tapAt(const Offset(195, 818));
    await settle(tester);
    expect(find.byKey(const ValueKey('session-drawer')), findsOneWidget);
    expect(find.byKey(const ValueKey('bots-title')), findsNothing);
    await closeDrawer(tester);
    expect(find.byKey(const ValueKey('session-drawer')), findsNothing);

    // Typing in the drawer rebuilds the tab while it is open; closing it must
    // leave content swipes and edge strips working.
    await drawer(tester);
    await tester.enterText(find.byKey(const ValueKey('session-search')), '会话');
    await settle(tester);
    await closeDrawer(tester);
    expect(find.byKey(const ValueKey('session-drawer')), findsNothing);
    await tester.dragFrom(const Offset(180, 320), const Offset(180, 0));
    await settle(tester);
    expect(find.byKey(const ValueKey('session-drawer')), findsOneWidget);
    await closeDrawer(tester);

    // System back closes the drawer first.
    await drawer(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byKey(const ValueKey('session-drawer')), findsNothing);

    // The right task panel is a full-height overlay too.
    await tester.dragFrom(const Offset(270, 320), const Offset(-180, 0));
    await settle(tester);
    final tasks = tester.getRect(find.byKey(const ValueKey('session-tasks-panel')));
    expect(tasks.top, 0);
    expect(tasks.bottom, 844);
    expect(tasks.right, 390);
    await closeDrawer(tester);
    expect(find.byKey(const ValueKey('session-tasks-panel')), findsNothing);

    await switchTab(tester, 'Bots');
    await botsDrawer(tester);
    final botsRect = tester.getRect(find.byKey(const ValueKey('bots-drawer')));
    expect(botsRect.top, 0);
    expect(botsRect.bottom, 844);
    expect(find.byKey(const ValueKey('pengbao-nav-bots')).hitTestable(), findsNothing);
    await closeDrawer(tester);
    await tester.dragFrom(const Offset(382, 320), const Offset(-160, 0));
    await settle(tester);
    final botTasks = tester.getRect(find.byKey(const ValueKey('bots-tasks-panel')));
    expect(botTasks.top, 0);
    expect(botTasks.bottom, 844);
    expect(botTasks.right, 390);
  });

  testWidgets('switching tabs keeps the cached theme and hidden tabs skip stream rebuilds', (tester) async {
    await pumpMobile(tester, service);
    final ctx = tester.element(find.byKey(const ValueKey('pengbao-nav-sessions')));
    final themeBefore = Theme.of(ctx);
    final surfacesBefore = DshSurfaces.of(ctx);
    await switchTab(tester, '发现');
    await switchTab(tester, 'Bots');
    await switchTab(tester, '会话');
    final after = tester.element(find.byKey(const ValueKey('pengbao-nav-sessions')));
    expect(identical(Theme.of(after), themeBefore), isTrue);
    expect(identical(DshSurfaces.of(after), surfacesBefore), isTrue);
  });

  testWidgets('hidden tabs do not rebuild for streaming ticks until visible again', (tester) async {
    final tick = ValueNotifier<int>(0);
    addTearDown(tick.dispose);
    var builds = 0;
    var live = false;
    late StateSetter setOuter;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            setOuter = setState;
            return TickerMode(
              enabled: live,
              child: PengbaoLiveValueListenableBuilder<int>(
                valueListenable: tick,
                builder: (context, value) {
                  builds++;
                  return Text('value $value', textDirection: TextDirection.ltr);
                },
              ),
            );
          },
        ),
      ),
    );
    final hiddenBuilds = builds;
    tick.value++;
    await tester.pump();
    expect(builds, hiddenBuilds, reason: 'offstage tab ignores stream ticks');
    live = true;
    setOuter(() {});
    await tester.pump();
    expect(builds, greaterThan(hiddenBuilds));
    expect(find.text('value 1'), findsOneWidget);
    final visibleBuilds = builds;
    tick.value++;
    await tester.pump();
    expect(builds, visibleBuilds + 1);
    expect(find.text('value 2'), findsOneWidget);
  });

  testWidgets('shell drawer blurs only after it settles', (tester) async {
    await pumpMobile(tester, service);
    await tester.tap(find.byKey(const ValueKey('chat-menu')));
    await tester.pump();
    final drawer = find.byKey(const ValueKey('session-drawer'));
    expect(drawer, findsOneWidget);
    BackdropFilter filter() =>
        tester.widget<BackdropFilter>(find.descendant(of: drawer, matching: find.byType(BackdropFilter)));
    expect(filter().enabled, isFalse, reason: 'the opening motion stays opaque');
    await tester.pump(const Duration(milliseconds: 120));
    expect(filter().enabled, isFalse, reason: 'sampling stays off while moving');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 40));
    expect(filter().enabled, isTrue, reason: 'glass appears after the drawer settles');
    await settle(tester);

    // Closing drops the blur on the first moving frame.
    await tester.tapAt(const Offset(382, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(filter().enabled, isFalse, reason: 'closing motion drops the blur');
    await settle(tester);
    expect(find.byKey(const ValueKey('session-drawer')), findsNothing);
  });

  test('pengbao phone UI copy has no desktop-parity design notes', () {
    final root = Directory('lib/ui/pengbao');
    for (final entity in root.listSync().whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final text = entity.readAsStringSync();
      for (final phrase in ['与桌面端一致', '与电脑端一致', '和桌面端一致']) {
        expect(text.contains(phrase), isFalse, reason: '${entity.path}: $phrase');
      }
    }
  });


}

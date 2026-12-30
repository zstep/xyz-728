// The lightweight Pengbao shell: persistent three-tab state, edge-pulled
// drawers, cache-backed instant conversation open, sign-out cleanup and the
// one-shot update check.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/pengbao/pengbao_chat_cache.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/pengbao/pengbao_update.dart';
import 'package:dsh_app/ui/chat/composer.dart';
import 'package:dsh_app/ui/common/pressable.dart';
import 'package:dsh_app/ui/pengbao/pengbao_home.dart';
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
        return _json(_chatRaw(answer, account: account));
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
}

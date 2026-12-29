import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory;

import 'package:dsh_app/pengbao/pengbao_chat_cache.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'mobile_harness.dart';

http.Response _json(Object data, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(data)), status);

class _LibraryServer {
  String account = 'one';
  Completer<void>? gate;
  bool failLibrary = false;
  final completions = <CloudJson>[];
  final requests = <String>[];

  CloudJson knowledgeItem(String id, String name, String owner, int seconds) => {
    'id': id,
    'user_id': owner,
    'name': name,
    'description': '$name 的描述',
    'updated_at': seconds,
    'created_at': seconds,
    'write_access': owner == account,
  };

  CloudJson webItem(String id, String title, String owner, String token, int seconds) => {
    'id': id,
    'user_id': owner,
    'title': title,
    'token': token,
    'url': 'https://link.pengbao.ecombus.net/p/$token',
    'public': {'token': token, 'url': 'https://link.pengbao.ecombus.net/p/$token'},
    'user': {'id': owner, 'name': owner == 'one' ? '我' : '同事'},
    'updated_at': seconds * 1000000000,
    'created_at': seconds * 1000000000,
    'resource': {'description': token == '8f2c9a4d' ? '快速了解资料库的 100 种用法。' : '我的网页简介' },
  };

  Future<http.Response> handle(http.Request req) async {
    final path = req.url.path;
    requests.add(path);
    switch (path) {
      case '/api/v1/auths/sessions/refresh':
        return _json({'token': 'access', 'refresh_token': 'renew'});
      case '/api/v1/auths/signout':
        return _json(true);
      case '/api/v1/auths/':
        return _json({'id': account, 'role': 'user'});
      case '/api/v1/models':
        return _json({
          'data': [
            {'id': 'm', 'name': 'Model'},
          ],
        });
      case '/api/v1/desktop/devices':
        return _json({'devices': []});
      case '/api/v1/knowledge/':
        await gate?.future;
        if (failLibrary) return _json({'detail': 'offline'}, 503);
        return _json({
          'items': [
            knowledgeItem('k1', '产品知识库', account, 1700000150),
            knowledgeItem('k2', '客户案例库', 'other', 1700000200),
          ],
          'total': 2,
        });
      case '/api/v1/webpages/search':
        await gate?.future;
        if (failLibrary) return _json({'detail': 'offline'}, 503);
        return _json({
          'items': [
            webItem('w1', '一分钟玩转资料库.html', 'other', '8f2c9a4d', 1700000300),
            webItem('w2', '我的网页.html', account, 'aabbccdd', 1700000100),
          ],
          'total': 2,
        });
      case '/api/v1/knowledge/k1':
        await gate?.future;
        return _json({...knowledgeItem('k1', '产品知识库', account, 1700000150), 'description': '产品资料与常见问题'});
      case '/api/v1/knowledge/k1/files':
        await gate?.future;
        return _json({
          'items': [
            {
              'id': 'f1',
              'filename': '产品介绍.pdf',
              'meta': {'size': 2048, 'content_type': 'application/pdf'},
            },
          ],
          'total': 1,
        });
      case '/api/v1/chats/list':
        return _json(<Object?>[]);
      case '/api/v1/chat/completions':
        completions.add(jsonDecode(req.body) as CloudJson);
        return http.Response.bytes(
          utf8.encode(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': '好的'},
                },
              ],
            })}\n\ndata: [DONE]\n\n',
          ),
          200,
        );
      default:
        return _json({'detail': 'not found'}, 404);
    }
  }

  PengbaoService service(AppSecureStorage storage) =>
      PengbaoService(client: MockClient(handle), storage: storage);
}

CloudJson _cachedItem(String id, String title, {bool mine = true, bool web = false}) => {
  'id': id,
  'kind': web ? 'web' : 'knowledge',
  'title': title,
  'description': '',
  'ownerId': 'one',
  'ownerName': '',
  'mine': mine,
  'updatedAt': 1700000000000,
  if (web) 'url': 'https://link.pengbao.ecombus.net/p/cached',
  if (web) 'token': 'cached',
  'writeAccess': false,
};

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dsh/secrets');
  late _LibraryServer server;
  late AppSecureStorage storage;
  late PengbaoService service;
  late Directory cacheDir;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final vault = <String, String>{};
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      final key = call.arguments['key'] as String;
      switch (call.method) {
        case 'read':
          return vault[key];
        case 'write':
          vault[key] = call.arguments['value'];
          return null;
        case 'delete':
          vault.remove(key);
          return null;
        default:
          fail('Unexpected method');
      }
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('dsh/diagnostics'), (call) async {
      return {
        'device': {'platform': 'android', 'model': 'Test'},
        'app': {'versionName': '2.3.3'},
      };
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('dsh/app'), (call) async {
      return call.method == 'getTimeZoneId' ? 'Asia/Shanghai' : null;
    });
    server = _LibraryServer();
    storage = AppSecureStorage.forPlatform('android');
    await storage.write(key: 'pengbao.refresh', value: 'renew');
    cacheDir = Directory.systemTemp.createTempSync('pengbao-library-');
    await PengbaoChatCache.openForTest(directory: cacheDir.path);
  });

  tearDown(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('dsh/diagnostics'), null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('dsh/app'), null);
    service.close();
    PengbaoChatCache.closeInstance();
    if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
  });

  Future<(PengbaoService, PengbaoCloud)> connect() async {
    service = server.service(storage);
    await service.restore();
    return (service, await service.cloud());
  }

  test('knowledge bases and shared pages merge, classify and filter', () async {
    final (_, cloud) = await connect();
    final items = await cloud.fetchLibrary();
    expect(items.map((item) => item.title), ['一分钟玩转资料库.html', '客户案例库', '产品知识库', '我的网页.html']);
    final web = items.firstWhere((item) => item.id == 'w1');
    expect(web.kind, LibraryKind.web);
    expect(web.mine, isFalse);
    expect(web.subtitle, '共享网页 · 团队空间');
    expect(web.url, 'https://link.pengbao.ecombus.net/p/8f2c9a4d');
    expect(web.token, '8f2c9a4d');
    final mine = items.firstWhere((item) => item.id == 'k1');
    expect(mine.kind, LibraryKind.knowledge);
    expect(mine.mine, isTrue);
    expect(mine.subtitle, '知识库 · 我的资料');

    expect(
      filterLibraryItems(items, tab: LibraryTab.recent, query: '用法').map((item) => item.id),
      ['w1'],
    );
    expect(filterLibraryItems(items, tab: LibraryTab.mine).map((item) => item.id).toSet(), {'k1', 'w2'});
    expect(filterLibraryItems(items, tab: LibraryTab.team).map((item) => item.id).toSet(), {'w1', 'k2'});
    expect(
      filterLibraryItems(items, tab: LibraryTab.recent, query: '团队空间').map((item) => item.id).toSet(),
      {'w1', 'k2'},
    );

    // Cached rows survive for the same account, and an account switch drops them.
    expect(cloud.cachedLibrary()?.map((item) => item.id), containsAll(['k1', 'w1']));
    server.account = 'two';
    final next = await service.cloud();
    expect(next.account, 'two');
    expect(next.cachedLibrary(), isNull);
    expect(PengbaoChatCache.instance!.library('one'), isNull);
  });

  test('knowledge detail loads files, caches them, and chat carries the reference', () async {
    final (_, cloud) = await connect();
    final detail = await cloud.knowledgeDetail('k1');
    expect(detail.item.title, '产品知识库');
    expect(detail.item.description, '产品资料与常见问题');
    expect(detail.files.single.name, '产品介绍.pdf');
    expect(detail.files.single.size, 2048);
    expect(cloud.cachedKnowledgeDetail('k1')?.files.single.name, '产品介绍.pdf');

    final turn = cloud.start(
      null,
      'm',
      '总结知识库',
      const [],
      reference: const LibraryReference(id: 'k1', type: 'collection', name: '产品知识库'),
    );
    expect(messageFiles(turn.user).single, {'id': 'k1', 'type': 'collection', 'name': '产品知识库'});
    await cloud.generate(turn, Completer<void>().future).toList();
    final body = server.completions.last;
    expect(body['files'], [
      {'id': 'k1', 'type': 'collection', 'name': '产品知识库'},
    ]);
    expect(jsonEncode(body['messages']), contains('总结知识库'));

    final page = cloud.start(
      null,
      'm',
      '总结网页',
      const [],
      reference: const LibraryReference(id: 'w1', type: 'webpage', name: '一分钟玩转资料库.html'),
    );
    await cloud.generate(page, Completer<void>().future).toList();
    expect(server.completions.last['files'], [
      {'id': 'w1', 'type': 'webpage', 'name': '一分钟玩转资料库.html'},
    ]);
  });

  testWidgets('library page shows cache first, refreshes, searches, opens details and references chat', (tester) async {
    server.gate = Completer<void>();
    late PengbaoChatCache cache;
    await pumpMobile(
      tester,
      () {
        service = server.service(storage);
        return service;
      }(),
      seedCache: (c) async {
        cache = c;
        c.saveLibrary('one', {
          'items': [_cachedItem('cached', '缓存知识库')],
        });
      },
    );
    // The cached row is visible while the server refresh is blocked.
    expect(cache.library('one'), isNotNull);

    await switchTab(tester, '发现');
    expect(find.text('资料库'), findsOneWidget);
    expect(find.text('缓存知识库'), findsOneWidget);

    server.gate!.complete();
    server.gate = null;
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await settle(tester);
    expect(find.text('缓存知识库'), findsNothing);
    expect(find.text('产品知识库'), findsOneWidget);
    expect(find.text('一分钟玩转资料库.html'), findsOneWidget);

    await tapMobile(tester, find.byKey(const ValueKey('library-tab-mine')));
    expect(find.text('产品知识库'), findsOneWidget);
    expect(find.text('客户案例库'), findsNothing);
    await tapMobile(tester, find.byKey(const ValueKey('library-tab-team')));
    expect(find.text('客户案例库'), findsOneWidget);
    expect(find.text('产品知识库'), findsNothing);
    await tapMobile(tester, find.byKey(const ValueKey('library-tab-recent')));

    await tapMobile(tester, find.byKey(const ValueKey('library-search')));
    final searchField = find.byKey(const ValueKey('library-search-field'));
    expect(searchField, findsOneWidget);
    await tester.enterText(searchField, '用法');
    await settle(tester);
    expect(find.text('一分钟玩转资料库.html'), findsOneWidget);
    expect(find.text('产品知识库'), findsNothing);
    expect(tester.widget<TextField>(searchField).focusNode!.hasFocus, isTrue);
    await tapMobile(tester, find.byKey(const ValueKey('library-search')));
    expect(find.text('产品知识库'), findsOneWidget);

    // Knowledge detail and its files.
    await tapMobile(tester, find.byKey(const ValueKey('library-item-k1')));
    expect(find.text('产品知识库'), findsWidgets);
    expect(find.text('产品资料与常见问题'), findsOneWidget);
    expect(find.text('产品介绍.pdf'), findsOneWidget);
    expect(find.textContaining('已索引'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('library-use-knowledge')));
    expect(find.byKey(const ValueKey('session-library-ref')), findsOneWidget);
    expect(find.textContaining('已引用知识库：产品知识库'), findsOneWidget);

    await tester.enterText(editor, '总结知识库');
    await tapMobile(tester, find.byIcon(AppIcons.send));
    expect(server.completions, hasLength(1));
    expect(server.completions.single['files'], [
      {'id': 'k1', 'type': 'collection', 'name': '产品知识库'},
    ]);

    // Web page opens in the lightweight in-app view and can start a chat.
    await switchTab(tester, '发现');
    await tapMobile(tester, find.byKey(const ValueKey('library-detail-back')));
    await tapMobile(tester, find.byKey(const ValueKey('library-item-w1')));
    expect(find.byKey(const ValueKey('library-web-url')), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('library-web-url'))).data,
      'https://link.pengbao.ecombus.net/p/8f2c9a4d',
    );
    expect(find.text('在浏览器打开'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('library-use-web')));
    expect(find.textContaining('已引用网页：一分钟玩转资料库.html'), findsOneWidget);

    // The plus sheet explains that creation happens on the web.
    await switchTab(tester, '发现');
    await tapMobile(tester, find.byKey(const ValueKey('library-detail-back')));
    await tapMobile(tester, find.byKey(const ValueKey('library-add')));
    expect(find.text('新建知识库'), findsOneWidget);
    expect(find.text('新建共享网页'), findsOneWidget);
    expect(find.text('上传文件'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('library-new-knowledge')));
    expect(find.textContaining('请在鹏宝网页端的知识库页面创建'), findsOneWidget);
    expect(find.text('打开网页端'), findsOneWidget);
  });

  testWidgets('a failed library refresh keeps the cached list with a notice', (tester) async {
    server.failLibrary = true;
    await pumpMobile(
      tester,
      () {
        service = server.service(storage);
        return service;
      }(),
      seedCache: (c) async {
        c.saveLibrary('one', {
          'items': [_cachedItem('cached', '缓存知识库')],
        });
      },
    );
    await switchTab(tester, '发现');
    expect(find.text('缓存知识库'), findsOneWidget);
    expect(find.text('刷新失败，已显示缓存内容'), findsOneWidget);
  });
}

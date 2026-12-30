import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' show Archive, ArchiveFile, TarEncoder;
import 'package:crypto/crypto.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:dsh_app/ui/chat/widgets/attachments.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'mobile_harness.dart';

http.Response _json(Object value) => http.Response.bytes(utf8.encode(jsonEncode(value)), 200);

class _Market {
  String account = 'one';
  int status = 200;
  int downloads = 0;
  bool visible = true;
  bool truncated = false;
  bool expire = false;
  String? tool;
  final requests = <CloudJson>[];
  late List<int> data;
  late CloudJson row;
  _Market() {
    pack();
  }

  void pack({CloudJson overrides = const {}}) {
    final archive = Archive()
      ..add(
        ArchiveFile.string(
          'package/bot.json',
          jsonEncode({
            'schemaVersion': 1,
            'id': 'demo.bot',
            'version': '1.0.0',
            'name': 'Editor',
            'description': 'Proofread',
            'identityPrompt': 'Review the grammar.',
            'recommendedModel': {'model': 'm'},
            'skills': [
              {'name': 'style'},
            ],
            ...overrides,
          }),
        ),
      )
      ..add(ArchiveFile.string('package/skills/style/SKILL.md', '---\nname: style\n---\nUse short sentences.'))
      ..add(ArchiveFile.string('package/skills/style/tool.js', 'ignored-script'));
    data = gzip.encode(TarEncoder().encodeBytes(archive));
    row = {
      'id': 'team-demo',
      'packageId': 'demo.bot',
      'title': 'Editor',
      'descriptionZh': 'Proofread',
      'category': 'writing',
      'sourceType': 'team',
      'teamName': 'Demo',
      'owner': 'Author',
      'version': '1.0.0',
      'summary': {'skills': 1, 'tasks': 0, 'connectors': 0, 'workdirInit': 0},
      'distribution': {
        'url': 'team-demo/download/1.0.0',
        'sha256': sha256.convert(data).toString(),
        'bytes': data.length,
      },
    };
  }

  http.Response _stream(CloudJson body) {
    requests.add(body);
    final deltas = <CloudJson>[];
    if (tool != null && body['tools'].isNotEmpty) {
      for (final fragment in ['{', '"name":"style"}']) {
        deltas.add({
          'tool_calls': [
            {
              'index': 0,
              if (fragment == '{') 'id': 'read',
              'function': {if (fragment == '{') 'name': tool, 'arguments': fragment},
            },
          ],
        });
      }
    } else {
      deltas.addAll([
        {'content': 'hello'},
        {'content': ' world'},
      ]);
    }
    return http.Response(
      [
        for (final delta in deltas)
          'data: ${jsonEncode({
            'choices': [
              {'delta': delta},
            ],
          })}\n\n',
        if (!truncated) 'data: [DONE]\n\n',
      ].join(),
      200,
    );
  }

  PengbaoService service(AppSecureStorage storage) => PengbaoService(
    storage: storage,
    client: MockClient((request) async {
      expect(request.url.origin, anyOf('https://pengbao.ecombus.net', 'https://data.ecombus.net'));
      expect(request.followRedirects, isFalse);
      final path = request.url.path;
      if (path == '/api/v1/auths/sessions/refresh') {
        return expire ? http.Response('', 401) : _json({'token': 'access', 'refresh_token': 'rotated'});
      }
      if (path == '/api/v1/auths/signout') return _json({});
      expect(request.headers['authorization'], 'Bearer access');
      switch (path) {
        case '/api/v1/auths/':
          return _json({'id': account, 'role': 'user'});
        case '/api/v1/desktop/devices':
          return _json({'devices': []});
        case '/api/v1/models':
          return _json({
            'data': [
              {'id': 'm'},
            ],
          });
        case '/api/v1/knowledge/spaces':
          return _json({'spaces': <Object?>[], 'total': 0});
        case '/api/v1/knowledge/items':
          return _json({'items': <Object?>[], 'total': 0, 'has_more': false});
        case '/api/desktop/bots':
          expect(request.url.queryParameters['force'], '1');
          if (status != 200) return http.Response('', status);
          return _json({
            'schemaVersion': 1,
            'kind': 'bot-catalog',
            'source': 'pengbao',
            'bots': [if (visible) row],
          });
        case '/api/desktop/bots/team-demo/download/1.0.0':
          downloads++;
          return http.Response.bytes(data, 200);
        case '/api/v1/chat/completions':
          return _stream(jsonDecode(request.body));
        default:
          fail('Unexpected request to $path');
      }
    }),
  );
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dsh/secrets');
  late _Market server;
  late AppSecureStorage storage;
  late PengbaoService service;
  late PengbaoCloud cloud;
  late BotWorkspace bots;
  final failure = isA<PengbaoFailure>();

  Future<void> connect(String platform) async {
    storage = AppSecureStorage.forPlatform(platform);
    await storage.write(key: 'pengbao.refresh', value: 'renew');
    service = server.service(storage);
    await service.restore();
    cloud = await service.cloud();
    bots = BotWorkspace(cloud);
    await bots.restore();
  }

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
    server = _Market();
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    service.close();
  });

  Future<String> send(String text) => bots.run('m', text, Completer<void>()).join();
  for (final platform in ['android', 'ios', 'ohos']) {
    test('$platform main and market bots use scoped tools, threads and credentials', () async {
      await connect(platform);
      await bots.rememberCloud('ordinary');
      await bots.mode(true);
      server.tool = 'list_bots';
      expect(await send('find a bot'), 'hello world');
      expect(server.requests.last['messages'].last['content'], contains('Editor'));
      final mainId = bots.active;
      final mainChat = bots.current;
      final item = (await cloud.market()).single;
      expect(item.source, 'Demo');
      await bots.use(item);
      expect(bots.model, 'm');
      expect(bots.history, isEmpty);
      server.tool = 'read_skill';
      await expectLater(bots.run('m', 'review', Completer<void>()), emitsInOrder(['hello', ' world', emitsDone]));
      final request = server.requests.last;
      expect(request['messages'].first['content'], contains('Review the grammar.'));
      expect(request['messages'].last['role'], 'tool');
      expect(request['messages'].last['content'], contains('Use short sentences.'));
      expect(jsonEncode(request), isNot(contains('ignored-script')));
      expect(jsonEncode(request), isNot(contains('find a bot')));
      expect(await cloud.pending(), isNull);
      final original = bots.current;
      await bots.open(null);
      await send('second');
      expect(bots.history.map((item) => item.title), ['second', 'review']);
      await bots.open(original);
      await bots.mode(false);
      expect(bots.cloudId, 'ordinary');
      await bots.mode(true);
      service.close();
      service = server.service(storage);
      await service.restore();
      cloud = await service.cloud();
      bots = BotWorkspace(cloud);
      await bots.restore();
      expect(bots.botMode, isTrue);
      expect(bots.current, original);
      expect(bots.messages.first['content'], 'review');
      expect(bots.cloudId, 'ordinary');
      await send('again');
      expect(server.downloads, 2);
      expect(jsonEncode(server.requests.last), isNot(contains('second')));
      await bots.select(mainId);
      expect(bots.current, mainChat);
      expect(bots.messages.first['content'], 'find a bot');
      await bots.select(item.id);
      expect(bots.current, original);
      await bots.remove(item.id);
      expect(bots.choices, hasLength(1));
      expect(bots.main, isTrue);
      final old = bots;
      await service.signOut();
      expect(await storage.read(key: 'pengbao.refresh'), isNull);
      await expectLater(old.restore(), throwsA(failure));
      service.close();
      server.account = 'two';
      await connect(platform);
      expect(bots.botMode, isFalse);
      expect(bots.history, isEmpty);
      expect(bots.cloudId, isNull);
    });
  }

  test('invalid packages, desktop dependencies and foreign URLs cannot be activated', () async {
    await connect('android');
    server.row['distribution']['url'] = 'https://example.invalid/p';
    await expectLater(cloud.market(), throwsA(failure));
    server.pack();
    server.row['summary']['connectors'] = 1;
    await expectLater(bots.use((await cloud.market()).single), throwsA(failure));
    expect(server.downloads, 0);
    for (final fields in [
      {'id': 'other'},
      {'version': '2.0.0'},
      {'agentPreset': 'local'},
      {
        'tasks': [{}],
      },
      {
        'workdirInit': [{}],
      },
      {'identityPrompt': ''},
    ]) {
      server.pack(overrides: fields);
      await expectLater(bots.use((await cloud.market()).single), throwsA(failure));
    }
    server.pack();
    server.data[0] ^= 1;
    await expectLater(bots.use((await cloud.market()).single), throwsA(failure));
    expect(bots.choices, hasLength(1));
    expect(server.requests, isEmpty);
  });

  test('permission loss, package update and refresh rejection block cached bots', () async {
    await connect('ohos');
    await bots.use((await cloud.market()).single);
    await expectLater(bots.run('unavailable', 'blocked', Completer<void>()).join(), throwsA(failure));
    server.visible = false;
    await expectLater(send('hello'), throwsA(failure));
    server.visible = true;
    server.pack(overrides: {'identityPrompt': 'different identity'});
    await expectLater(send('hello'), throwsA(failure));
    server.status = 403;
    await expectLater(send('hello'), throwsA(failure));
    expect(service.signedIn, isTrue);
    server.status = 401;
    server.expire = true;
    await expectLater(send('hello'), throwsA(failure));
    expect(service.signedIn, isFalse);
    expect(await storage.read(key: 'pengbao.refresh'), isNull);
    expect(server.requests, isEmpty);
  });

  test('tool rejection, cancellation and truncated streams leave history unchanged', () async {
    await connect('ios');
    await bots.mode(true);
    server.tool = 'run_script';
    await expectLater(send('unsafe'), throwsA(failure));
    expect(server.requests, hasLength(1));
    server.tool = null;
    final cancel = Completer<void>();
    await expectLater(
      bots.run('m', 'cancel', cancel).map((text) {
        cancel.complete();
        return text;
      }),
      emitsInOrder(['hello', emitsError(failure)]),
    );
    server.truncated = true;
    await expectLater(send('truncated'), throwsA(failure));
    expect(bots.history, isEmpty);
  });

  testWidgets('switching tabs preserves drafts, Bot history and independent model requests', (tester) async {
    await connect('android');
    await pumpMobile(tester, service);
    Future<void> tap(Finder finder) async {
      await tester.pump();
      await tester.tap(finder);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await settle(tester);
    }

    await tester.enterText(editor, 'unsent cloud');
    await switchTab(tester, 'Bots');
    expect(find.byType(AttachButton), findsNothing);
    expect(find.text('unsent cloud'), findsNothing);
    await botsDrawer(tester);
    await tap(find.byKey(const ValueKey('bots-market')));
    await tap(find.byKey(const ValueKey('market-bot-team-demo')));
    expect(find.text('选用并对话'), findsOneWidget);
    await tester.tap(find.text('选用并对话'));
    await tester.pump();
    await settle(tester);
    // The package decoder runs in a real isolate, outside the widget clock.
    for (var i = 0; i < 100 && find.text('Editor').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await settle(tester);
    expect(find.byKey(const ValueKey('bots-title')), findsOneWidget);
    expect(find.text('Editor'), findsWidgets);
    await tester.enterText(editor, 'local');
    await tap(find.byIcon(AppIcons.send));
    expect(find.text('hello world'), findsWidgets);
    await switchTab(tester, '会话');
    expect(find.text('unsent cloud'), findsOneWidget);
    expect(find.text('hello world'), findsNothing);
    await switchTab(tester, 'Bots');
    expect(find.text('hello world'), findsWidgets);
    await botsDrawer(tester);
    await tap(find.byKey(const ValueKey('bots-new-thread')));
    expect(find.text('hello world'), findsNothing);
    await botsDrawer(tester);
    await tap(find.text('local'));
    expect(find.text('hello world'), findsWidgets);
    expect(jsonEncode(server.requests), isNot(contains('unsent cloud')));
  });
}

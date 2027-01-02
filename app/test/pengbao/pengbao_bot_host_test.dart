// Contract and controller tests for the desktop DS Bot tunnel over the
// Pengbao account relay (`dsBot/call` + `dsBot/feed`) using a loopback fake
// desktop that speaks the 0.16.0.19 frame shapes.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/pengbao/pengbao_bot_host.dart';
import 'package:dsh_app/pengbao/pengbao_chat_cache.dart';
import 'package:dsh_app/pengbao/pengbao_computer.dart';
import 'package:dsh_app/pengbao/pengbao_relay.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:dsh_app/ui/chat/composer.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'mobile_harness.dart';

http.Response _json(Object value, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(value)), status);

const _deviceId = '6f1c9b6e-2b5a-4c9f-8f0e-1d2b3c4d5e6f';
const _session = '00000000-0000-4000-8000-000000000001';
const _photo = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

class _BotDesk {
  _BotDesk() {
    unawaited(_serve());
  }

  final dsBotCalls = <({String endpoint, CloudJson payload})>[];
  final others = <String>[];
  final opened = <({String endpoint, CloudJson payload})>[];
  final cancels = <String>[];
  List<DesktopDevice> known = [const DesktopDevice(id: _deviceId, name: 'Studio')];
  bool unavailable = false;
  bool old = false;
  bool approvalAlwaysRefused = true;
  int _createCount = 0;
  int _roomCount = 0;
  HttpServer? _server;
  WebSocket? _socket;
  int _received = 0;
  int _sent = 0;
  String? _events;
  String? _feed;
  final _chats = <String, List<CloudJson>>{
    'm1': [
      {'kind': 'user', 'text': '你好', 'time': 1700000000000, 'id': 'u1'},
      {'kind': 'bot', 'text': '你好，我是总管', 'time': 1700000001000, 'id': 'a1'},
    ],
    'b2': [
      {'kind': 'user', 'text': '新消息', 'time': 1700000002000},
    ],
  };
  final _roomItems = <CloudJson>[
    {'kind': 'user', 'text': '群里好', 'time': 1700000003000},
    {'kind': 'bot', 'text': '收到', 'time': 1700000004000, 'name': '写手'},
  ];
  CloudJson memory = {
    'summary': {'text': '总管记住的偏好'},
    'entries': <CloudJson>[
      {'scope': 'own', 'topic': '偏好', 'text': '回答简洁', 'added': '2026-01-01', 'by': 'user'},
    ],
  };
  CloudJson state = {
    'revision': 7,
    'mainBotId': 'm1',
    'mainBotIds': ['m1'],
    'bots': <CloudJson>[
      {
        'id': 'm1',
        'name': '总管',
        'role': '统筹',
        'color': 'blue',
        'sessionId': 'm1c',
        'parts': <String>[],
        'model': 'deepseek/deepseek-v4-flash',
        'createdAt': 1000,
        'tasks': <CloudJson>[
          {
            'id': 't1',
            'title': '整理周报',
            'status': 'running',
            'sessionId': 'm1c',
            'startedAt': 1700000000000,
            'updatedAt': 1700000005000,
            'summary': '进行中',
          },
        ],
      },
      {
        'id': 'b2',
        'name': '写手',
        'role': '写手',
        'color': 'violet',
        'avatar': {'imageRef': 'avatar-ref-1'},
        'sessionId': 'b2c',
        'parts': <String>[],
        'model': 'deepseek/deepseek-v4-flash',
        'createdAt': 2000,
        'tasks': <CloudJson>[
          {
            'id': 't2',
            'title': '写文案',
            'status': 'completed',
            'sessionId': 'b2c',
            'updatedAt': 1700000006000,
          },
        ],
      },
    ],
    'rooms': <CloudJson>[
      {
        'id': 'r1',
        'name': '发布会',
        'members': ['m1', 'b2'],
        'admin': 'm1',
        'mode': 'admin',
        'notice': '',
        'parts': <String>[],
        'createdAt': 3000,
      },
    ],
    'questions': {
      'b2c': {
        'id': 'q1',
        'question': '继续吗？',
        'options': [
          {'label': '继续'},
          {'label': '暂停'},
        ],
      },
    },
    'views': <String, Object?>{},
    'models': [
      {'ref': 'deepseek/deepseek-v4-flash', 'name': 'DeepSeek-V4-Flash', 'providerName': 'DeepSeek'},
    ],
    'defaultModel': 'deepseek/deepseek-v4-flash',
    'memory': true,
    'readOnly': null,
    'work': {
      'bots': {
        'm1': {'tool': 'bash', 'note': '运行测试', 'since': 1700000000000},
      },
      'rooms': <String, Object?>{},
      'approvals': <CloudJson>[
        {
          'id': 'a1',
          'sessionId': 'm1c',
          'botId': 'm1',
          'tool': 'bash',
          'reason': '运行测试命令',
          'answerable': true,
        },
      ],
    },
    'activity': {'m1': 'thinking'},
  };

  String get url => 'ws://127.0.0.1:${_server!.port}/relay';
  int get sockets => _socket == null ? 0 : 1;

  Future<void> _serve() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen((request) => unawaited(_accept(request)));
  }

  Future<void> _accept(HttpRequest request) async {
    final socket = await WebSocketTransformer.upgrade(request);
    _socket = socket;
    _received = _sent = 0;
    try {
      await for (final raw in socket) {
        final frame = jsonDecode(raw as String) as CloudJson;
        switch (frame['type']) {
          case 'hello':
            socket.add(jsonEncode({'type': 'pending', 'session_id': _session}));
            socket.add(jsonEncode({'type': 'connected', 'session_id': _session}));
          case 'ping':
            socket.add(jsonEncode({'type': 'pong'}));
          case 'auth':
            socket.add(jsonEncode({'type': 'authenticated'}));
          case 'data':
            if (frame['seq'] != ++_received) continue;
            final payload = _obj(frame['payload']);
            switch (payload['type']) {
              case 'client-request':
                final method = payload['method'] as String;
                final args = _obj(_obj(payload['payload'])['args']);
                if (method == 'dsBot/call') {
                  final endpoint = args['endpoint'] as String;
                  final body = _obj(args['payload'] ?? const <String, Object?>{});
                  dsBotCalls.add((endpoint: endpoint, payload: body));
                  final Object result;
                  if (unavailable) {
                    result = {
                      'ok': false,
                      'error': {
                        'code': 'gateway/invocation-unavailable',
                        'message': 'DS Bot is not reachable on this host',
                        'details': <String, Object?>{},
                      },
                    };
                  } else if (old) {
                    result = {
                      'ok': false,
                      'error': {
                        'code': 'METHOD_NOT_ALLOWED',
                        'message': 'Operation unavailable on this link',
                        'details': <String, Object?>{},
                      },
                    };
                  } else {
                    result = {'ok': true, 'value': _dsBot(endpoint, body)};
                  }
                  _data({
                    'type': 'server-response',
                    'rpcId': payload['rpcId'],
                    'result': result,
                  });
                } else {
                  others.add(method);
                  _data({
                    'type': 'server-response',
                    'rpcId': payload['rpcId'],
                    'result': {'ok': true, 'value': something(method, args)},
                  });
                }
              case 'open':
                final endpoint = payload['endpoint'] as String;
                final stream = payload['streamId'] as String;
                opened.add((endpoint: endpoint, payload: _obj(payload['payload'])));
                if (endpoint == r'$events') {
                  _events = stream;
                  _item(_events, {'type': 'ready', 'clientId': 'desk', 'host': <String, Object?>{}});
                } else if (endpoint == 'dsBot/feed') {
                  _feed = stream;
                  _item(_feed, {
                    'event': 'hello',
                    'data': {'revision': state['revision'], 'api': 1, 'boot': 'boot-1', 'seq': 0},
                  });
                } else {
                  _item(stream, {'type': 'snapshot', 'records': <Object?>[], 'hasMore': false});
                }
              case 'cancel':
                cancels.add(payload['streamId'] as String);
            }
        }
      }
    } finally {
      if (identical(_socket, socket)) _socket = null;
    }
  }

  Object? something(String method, CloudJson args) {
    return switch (method) {
      'session/list' => {'items': <Object?>[]},
      'session/create' => {'sessionId': _session},
      _ => null,
    };
  }

  CloudJson _dsBot(String endpoint, CloudJson body) {
    if (endpoint == 'approval-answer' && body['choice'] == 'always' && approvalAlwaysRefused) {
      return _fail('Always allow is available on the computer', 'bot/refused');
    }
    switch (endpoint) {
      case 'hello':
        return _ok({
          'api': 1,
          'apiMin': 1,
          'apiMax': 1,
          'plugin': {'name': 'ds-bot', 'version': '0.4.15'},
          'capabilities': [
            'state',
            'avatar',
            'chat',
            'room-chat',
            'send',
            'feed',
            'memory',
            'memory-edit',
            'approvals',
            'questions',
          ],
          'boot': 'boot-1',
          'seq': 0,
          'revision': state['revision'],
          'readOnly': null,
          'memory': true,
        });
      case 'state':
        return _ok(state);
      case 'avatar':
        return _ok({'ref': 'avatar-ref-1', 'image': _photo});
      case 'chat':
        final botId = body['botId'] as String;
        final cursor = body['cursor'];
        if (botId == 'b2' && cursor == null) {
          return _ok({
            'sessionId': 'b2c',
            'items': _chats['b2'],
            'cursor': 'older',
          });
        }
        if (botId == 'b2' && cursor == 'older') {
          return _ok({
            'sessionId': 'b2c',
            'items': [
              {'kind': 'bot', 'text': '旧消息', 'time': 1700000002500},
            ],
            'cursor': null,
          });
        }
        return _ok({
          'sessionId': botId == 'm1' ? 'm1c' : '${botId}c',
          'items': _chats[botId] ?? <CloudJson>[],
          'cursor': null,
        });
      case 'room-chat':
        return _ok({'roomId': body['roomId'], 'items': _roomItems, 'cursor': null, 'running': false, 'speaking': null});
      case 'send':
        return _ok(true);
      case 'stop-chat':
      case 'stop-room-work':
      case 'stop-member-work':
        return _ok(true);
      case 'approval-answer':
        final approvals = (state['work'] as Map)['approvals'] as List;
        approvals.removeWhere((entry) => (entry as Map)['id'] == body['id']);
        return _ok(true);
      case 'answer-question':
      case 'dismiss-question':
        return _ok(true);
      case 'memory-view':
        return _ok(memory);
      case 'memory-add':
        (memory['entries'] as List).add({'scope': 'own', 'text': body['text'], 'topic': '新记忆'});
        (memory['entries'] as List).sort((a, b) => ((b as Map)['text'] as String).compareTo((a as Map)['text'] as String));
        return _ok(memory);
      case 'memory-edit':
        for (final entry in memory['entries'] as List) {
          if ((entry as Map)['text'] == body['text']) entry['text'] = body['next'];
        }
        return _ok(memory);
      case 'memory-forget':
        (memory['entries'] as List).removeWhere((entry) => (entry as Map)['text'] == body['text']);
        return _ok(memory);
      case 'create-bot':
        final id = 'new-${++_createCount}';
        final bot = {
          'id': id,
          'name': body['name'],
          'role': body['role'] ?? '',
          'color': body['color'] ?? 'blue',
          'sessionId': '${id}c',
          'parts': <String>[],
          'model': body['model'] ?? 'deepseek/deepseek-v4-flash',
          'createdAt': 9000,
        };
        (state['bots'] as List).add(bot);
        state['revision'] = (state['revision'] as int) + 1;
        return _ok(bot);
      case 'create-room':
        final id = 'room-new-${++_roomCount}';
        final room = {
          'id': id,
          'name': body['name'] ?? '新群聊',
          'members': body['members'],
          'admin': body['admin'],
          'mode': 'admin',
          'parts': <String>[],
          'createdAt': 9500,
        };
        (state['rooms'] as List).add(room);
        state['revision'] = (state['revision'] as int) + 1;
        return _ok(room);
      default:
        return _fail('Unknown endpoint $endpoint', 'bot/not-found');
    }
  }

  CloudJson _ok(Object? value) => {'ok': true, 'value': value};
  CloudJson _fail(String message, String code) => {'ok': false, 'error': {'code': code, 'message': message}};

  void _item(String? stream, Object value) => _data({'type': 'item', 'streamId': stream, 'value': value});

  void _data(CloudJson payload) {
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) return;
    try {
      socket.add(jsonEncode({'type': 'data', 'session_id': _session, 'seq': ++_sent, 'payload': payload}));
    } on Object {
      // Closed first.
    }
  }

  void emitFeed(String event, CloudJson data) => _item(_feed, {'event': event, 'data': data});

  Future<void> drop() async {
    final socket = _socket;
    _socket = null;
    await socket?.close(4404, 'offline');
  }

  Future<void> close() async {
    _socket?.close();
    await _server?.close(force: true);
  }
}

CloudJson _obj(Object? value) =>
    value is Map ? value.map((key, v) => MapEntry(key.toString(), v)) : fail('unexpected frame value $value');

Future<void> _until(bool Function() ready, [String Function()? why]) async {
  for (var tick = 0; tick < 800 && !ready(); tick++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(ready(), isTrue, reason: why?.call());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dsh/secrets');
  late _BotDesk desk;
  late AppSecureStorage storage;
  late PengbaoService service;
  late PengbaoCloud cloud;
  late Directory cacheDir;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final vault = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dsh/diagnostics'),
      (call) async => {
        'device': {'platform': 'android', 'model': 'Test'},
        'app': {'versionName': '2.3.3'},
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dsh/app'),
      (call) async => call.method == 'getTimeZoneId' ? 'Asia/Shanghai' : null,
    );
    desk = _BotDesk();
    cacheDir = Directory.systemTemp.createTempSync('pengbao-bot-host-');
    await PengbaoChatCache.openForTest(directory: cacheDir.path);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dsh/diagnostics'),
      null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dsh/app'),
      null,
    );
    service.close();
    PengbaoChatCache.closeInstance();
    await desk.close();
    if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
  });

  Future<PengbaoService> buildService() async {
    storage = AppSecureStorage.forPlatform('android');
    await storage.write(key: 'pengbao.refresh', value: 'renew');
    return service = PengbaoService(
      storage: storage,
      client: MockClient((request) async {
        switch (request.url.path) {
          case '/api/v1/auths/sessions/refresh':
            return _json({'token': 'access', 'refresh_token': 'renewed'});
          case '/api/v1/auths/signout':
            return _json(true);
          case '/api/v1/auths/':
            return _json({'id': 'owner', 'role': 'user'});
          case '/api/v1/models':
            return _json({
              'data': [
                {'id': 'm', 'name': 'Model'},
              ],
            });
          case '/api/v1/desktop/devices':
            return _json({
              'devices': [
                for (final device in desk.known) {'id': device.id, 'name': device.name, 'online': device.online},
              ],
            });
          case '/api/v1/knowledge/spaces':
            return _json({'spaces': <Object?>[], 'total': 0});
          case '/api/v1/knowledge/items':
            return _json({'items': <Object?>[], 'total': 0, 'has_more': false});
          case '/api/v1/chats/list':
            return _json(<Object?>[]);
        }
        fail('Unexpected request ${request.url.path}');
      }),
      socket: (_) => WebSocket.connect(desk.url),
    );
  }

  Future<(PengbaoService, PengbaoCloud)> connect() async {
    final created = await buildService();
    await created.restore();
    cloud = await created.cloud();
    return (created, cloud);
  }

  Future<void> pumpUntil(WidgetTester tester, bool Function() ready, {int ticks = 600}) async {
    for (var i = 0; i < ticks && !ready(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(ready(), isTrue);
  }

  test('relay allows dsBot/call and dsBot/feed with desktop contract shapes', () async {
    await connect();
    final relay = PengbaoRelay(const DesktopDevice(id: _deviceId, name: 'Studio'));
    await cloud.connect(relay);
    final client = await DshClient.connectCarrier(relay);
    addTearDown(client.close);
    expect(relay.allowsEndpoint('dsBot/call'), isTrue);
    expect(relay.allowsEndpoint('dsBot/feed'), isTrue);
    expect(DsBotRpcTransport.reachable(client), isTrue);

    final api = DsBotApi(DsBotRpcTransport(client));
    final hello = await api.hello(client: 'pengbao-go');
    expect(hello.compatible, isTrue);
    expect(hello.capabilities, contains('state'));
    final call = desk.dsBotCalls.firstWhere((entry) => entry.endpoint == 'hello');
    expect(call.payload['client'], containsPair('name', 'pengbao-go'));
    expect(call.payload['api'], [1]);
    expect(desk.opened.single.endpoint, r'$events');

    // A refused endpoint never reaches the desktop.
    final refused = await relay.call('files/read', {'path': 'secret'});
    expect((refused as RpcError).error.code, 'METHOD_NOT_ALLOWED');
    expect(desk.others, isEmpty);
    expect(desk.dsBotCalls.map((entry) => entry.endpoint), ['hello']);

    final rawState = await client.rpc.callResult('dsBot/call', {
      'endpoint': 'state',
      'payload': <String, Object?>{},
    });
    expect(rawState, isA<RpcOk>());
    final wrapped = (rawState as RpcOk).value as Map;
    expect(wrapped['ok'], isTrue);
    expect(wrapped['value'], isA<Map>());
    expect((wrapped['value'] as Map)['revision'], 7);

    final state = await api.state();
    expect(state.team!.bots.map((bot) => bot.name), ['总管', '写手']);
    expect(state.live.approvals.single.id, 'a1');

    final events = <DsBotFeedEvent>[];
    final feed = api.feed(backoff: const [Duration(milliseconds: 20)]);
    final sub = feed.events.listen(events.add);
    feed.start();
    await _until(() => desk.opened.any((entry) => entry.endpoint == 'dsBot/feed') && events.any((event) => event is DsBotFeedHello));
    final feedOpen = desk.opened.firstWhere((entry) => entry.endpoint == 'dsBot/feed');
    expect(feedOpen.payload, {'args': <String, Object?>{}});
    desk.emitFeed('stream', {
      'botId': 'm1',
      'sessionId': 'm1c',
      'attemptId': 'a1',
      'phase': 'text',
      'text': 'hi',
    });
    desk.emitFeed('message', {
      'botId': 'm1',
      'sessionId': 'm1c',
      'item': {'kind': 'bot', 'text': 'hi', 'time': 1700000009000},
    });
    await _until(() => events.length >= 3);
    expect(events[1], isA<DsBotFeedStream>());
    expect(events[2], isA<DsBotFeedMessage>());

    await feed.close();
    await sub.cancel();
    await _until(() => desk.cancels.isNotEmpty);

    // Desktop error mappings surface as the DS Bot transport expects.
    desk.unavailable = true;
    await expectLater(
      api.call('state'),
      throwsA(isA<DshHttpException>().having((error) => error.statusCode, 'status', 404)),
    );
    desk.unavailable = false;
    desk.old = true;
    await expectLater(
      api.call('state'),
      throwsA(isA<DshRemoteException>().having((error) => error.code, 'code', 'METHOD_NOT_ALLOWED')),
    );
    desk.old = false;
    await expectLater(
      api.call('approval-answer', {'id': 'a1', 'choice': 'always'}),
      throwsA(isA<DshRemoteException>().having((error) => error.code, 'code', 'bot/refused')),
    );

    await service.signOut();
    expect(relay.connected, isFalse);
    await _until(() => desk.sockets == 0);
  });

  test('host controller parses state, streams, stops, approves, remembers and creates', () async {
    final (_, cloud) = await connect();
    final computer = PengbaoComputer(cloud);
    final host = PengbaoBotHost(cloud, computer);
    addTearDown(() {
      host.dispose();
      computer.dispose();
    });
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);
    await _until(() => host.ready && host.team != null);

    expect(host.hello!.pluginVersion, '0.4.15');
    expect(host.bots.map((bot) => bot.name), ['总管', '写手']);
    expect(host.rooms.single.name, '发布会');
    expect(host.team!.mainBotIds, ['m1']);
    expect(host.approvals.single.id, 'a1');
    expect(host.tasks.map((task) => task.title), ['写文案', '整理周报']);
    expect(host.tasks.last.statusLabel, '进行中');
    expect(host.activeBotId, 'm1');
    await _until(() => host.items.length == 2);
    expect(host.items.last.text, '你好，我是总管');
    await _until(() => host.avatarFor(botId: 'b2') == _photo);

    // Cache holds state, tasks, chat, from the connected device.
    final cache = PengbaoChatCache.instance!;
    expect(cache.desktopBot('owner', 'state:$_deviceId')?['revision'], 7);
    expect(cache.desktopBot('owner', 'tasks:$_deviceId'), isNotNull);
    expect(cache.desktopBot('owner', 'chat:$_deviceId:bot:m1'), isNotNull);

    // Room conversation and member stop.
    await host.selectRoom('r1');
    await _until(() => host.items.length == 2);
    expect(host.items.last.text, '收到');
    await host.stopActive();
    expect(desk.dsBotCalls.last.endpoint, 'stop-room-work');
    expect(desk.dsBotCalls.last.payload, {'roomId': 'r1'});
    await host.stopMemberWork('r1', 'b2');
    expect(desk.dsBotCalls.last.endpoint, 'stop-member-work');
    expect(desk.dsBotCalls.last.payload, {'roomId': 'r1', 'botId': 'b2'});

    // Bot chat, older page, send, streaming and message dedupe.
    await host.selectBot('b2');
    await _until(() => host.items.any((item) => item.text == '新消息'));
    expect(host.hasOlder, isTrue);
    await host.loadOlder();
    expect(host.items.first.text, '旧消息');
    expect(host.hasOlder, isFalse);

    final ok = await host.send('帮我写一段');
    expect(ok, isTrue);
    final sent = desk.dsBotCalls.last;
    expect(sent.endpoint, 'send');
    expect(sent.payload['sessionId'], 'b2c');
    expect(sent.payload['text'], '帮我写一段');
    expect(sent.payload['requestId'], isA<String>());
    expect(host.items.last.text, '帮我写一段');

    desk.emitFeed('stream', {'botId': 'b2', 'sessionId': 'b2c', 'attemptId': 'x1', 'phase': 'start'});
    desk.emitFeed('stream', {'botId': 'b2', 'sessionId': 'b2c', 'attemptId': 'x1', 'text': '写'});
    desk.emitFeed('stream', {'botId': 'b2', 'sessionId': 'b2c', 'attemptId': 'x1', 'text': '好了'});
    await _until(() => host.streamingText == '写好了');
    expect(host.streaming, isTrue);
    desk.emitFeed('stream', {'botId': 'b2', 'sessionId': 'b2c', 'attemptId': 'x1', 'phase': 'end'});
    desk.emitFeed('message', {
      'botId': 'b2',
      'sessionId': 'b2c',
      'item': {'kind': 'user', 'text': '帮我写一段', 'time': 1700000010000},
    });
    desk.emitFeed('message', {
      'botId': 'b2',
      'sessionId': 'b2c',
      'item': {'kind': 'bot', 'text': '写好了', 'time': 1700000011000},
    });
    await _until(() => host.items.last.text == '写好了' && !host.streaming);
    expect(host.items.where((item) => item.text == '帮我写一段'), hasLength(1));
    expect(host.items.where((item) => item.text == '写好了'), hasLength(1));

    await host.stopActive();
    expect(desk.dsBotCalls.last.endpoint, 'stop-chat');
    expect(desk.dsBotCalls.last.payload, {'botId': 'b2'});

    // Questions answer/dismiss on the active bot.
    final question = host.activeQuestion;
    expect(question?.id, 'q1');
    expect(await host.answerQuestion(question!, selected: ['继续']), isTrue);
    expect(desk.dsBotCalls.last.endpoint, 'answer-question');
    expect(desk.dsBotCalls.last.payload, {
      'sessionId': 'b2c',
      'questionId': 'q1',
      'answer': {'selected': ['继续']},
    });
    expect(await host.dismissQuestion(), isTrue);
    expect(desk.dsBotCalls.last.endpoint, 'dismiss-question');
    expect(desk.dsBotCalls.last.payload, {'sessionId': 'b2c'});

    // Approvals only allow/reject.
    expect(await host.answerApproval('a1', allow: true), isTrue);
    expect(desk.dsBotCalls.last.payload, {'id': 'a1', 'choice': 'allow'});
    expect(await host.answerApproval('a1', allow: false), isTrue);
    expect(desk.dsBotCalls.last.payload, {'id': 'a1', 'choice': 'reject'});

    // Memory view and mutations.
    final view = await host.loadMemory(botId: 'b2');
    expect(view!.entries.single.text, '回答简洁');
    expect(cache.desktopBot('owner', 'memory:$_deviceId:bot:b2'), isNotNull);
    expect((await host.addMemory('喜欢表格', botId: 'b2'))!.entries.map((entry) => entry.text), contains('喜欢表格'));
    expect(desk.dsBotCalls.last.endpoint, 'memory-add');
    expect(desk.dsBotCalls.last.payload, {'botId': 'b2', 'text': '喜欢表格'});
    final entry = view.entries.first;
    final edited = await host.editMemory(entry, '回答简洁直接', botId: 'b2');
    expect(edited!.entries.map((e) => e.text), contains('回答简洁直接'));
    expect(desk.dsBotCalls.last.endpoint, 'memory-edit');
    expect(desk.dsBotCalls.last.payload, {
      'botId': 'b2',
      'scope': 'own',
      'topic': '偏好',
      'text': '回答简洁',
      'next': '回答简洁直接',
    });
    final forgot = await host.forgetMemory(entry, botId: 'b2');
    expect(forgot!.entries.map((e) => e.text), isNot(contains('回答简洁')));
    expect(desk.dsBotCalls.last.endpoint, 'memory-forget');

    // Creating a Bot and a group goes to the real endpoints and refreshes state.
    final created = await host.createBot(name: '新助手', role: '资料', color: 'green', model: 'deepseek/deepseek-v4-flash');
    expect(created?.id, 'new-1');
    expect(desk.dsBotCalls.lastWhere((entry) => entry.endpoint == 'create-bot').payload, {
      'name': '新助手',
      'role': '资料',
      'color': 'green',
      'model': 'deepseek/deepseek-v4-flash',
    });
    await _until(() => host.bots.any((bot) => bot.id == 'new-1') && host.activeBotId == 'new-1');

    final room = await host.createRoom(members: ['m1', 'b2'], admin: 'm1', name: '新项目');
    expect(room?.id, 'room-new-1');
    expect(desk.dsBotCalls.lastWhere((entry) => entry.endpoint == 'create-room').payload, {
      'members': ['m1', 'b2'],
      'name': '新项目',
      'admin': 'm1',
      'greet': true,
    });
    await _until(() => host.rooms.any((item) => item.id == 'room-new-1') && host.activeRoomId == 'room-new-1');

    // Dropping the desktop keeps the cache readable and degrades gracefully.
    await desk.drop();
    await _until(() => !computer.ready && !host.ready);
    expect(host.team!.bots.map((bot) => bot.name), contains('写手'));
    expect(host.tasks.map((task) => task.title), contains('整理周报'));
    expect(host.cachedItems('bot:m1'), isNotEmpty);
    expect(host.cachedMemory(botId: 'b2')?.entries, isNotEmpty);

    // Rows are scoped per account; switching clears the old account, sign-out clears all.
    cache.saveDesktopBot('other', 'state:$_deviceId', {'revision': 1});
    cache.clearAccount('owner');
    expect(cache.desktopBot('owner', 'state:$_deviceId'), isNull);
    expect(cache.desktopBot('other', 'state:$_deviceId'), isNotNull);
    await service.signOut();
    expect(cache.desktopBot('other', 'state:$_deviceId'), isNull);
  });

  test('a desktop without ds-bot or with an old relay reports unavailable', () async {
    final (_, cloud) = await connect();
    desk.unavailable = true;
    final computer = PengbaoComputer(cloud);
    final host = PengbaoBotHost(cloud, computer);
    addTearDown(() {
      host.dispose();
      computer.dispose();
    });
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);
    await _until(() => host.phase != PengbaoBotHostPhase.connecting && host.phase != PengbaoBotHostPhase.idle);
    expect(host.ready, isFalse);
    expect(host.phase, PengbaoBotHostPhase.unavailable);
    expect(host.problem, contains('未安装或未启用 DS Bot'));

    await desk.drop();
    await _until(() => !computer.ready);
    desk.unavailable = false;
    desk.old = true;
    await computer.connect(const DesktopDevice(id: _deviceId, name: 'Studio'));
    await _until(() => computer.ready && !computer.loading);
    await _until(() => host.phase == PengbaoBotHostPhase.unavailable && (host.problem ?? '').contains('版本过旧'));
  });


  test('host coalesces stream chunks per frame and keeps echo/dedupe behavior', () async {
    final (_, cloud) = await connect();
    final computer = PengbaoComputer(cloud);
    final host = PengbaoBotHost(cloud, computer);
    addTearDown(() {
      host.dispose();
      computer.dispose();
    });
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);
    await _until(() => host.ready && host.team != null);
    await host.selectBot('b2');
    await _until(() => host.items.any((item) => item.text == '新消息'));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    var hostNotifies = 0;
    var textUpdates = 0;
    host.addListener(() => hostNotifies++);
    host.streamingTextListenable.addListener(() => textUpdates++);
    desk.emitFeed('stream', {'botId': 'b2', 'sessionId': 'b2c', 'attemptId': 'x1', 'phase': 'start'});
    final parts = [for (var i = 0; i < 200; i++) '[$i]'];
    for (final part in parts) {
      desk.emitFeed('stream', {'botId': 'b2', 'sessionId': 'b2c', 'attemptId': 'x1', 'text': part});
    }
    final expected = parts.join();
    await _until(() => host.streamingText == expected);
    expect(host.streaming, isTrue);
    expect(textUpdates, lessThan(60), reason: '$textUpdates updates for ${parts.length} chunks');
    expect(hostNotifies, lessThan(10));
    expect(host.streamingText, expected);

    desk.emitFeed('stream', {'botId': 'b2', 'sessionId': 'b2c', 'attemptId': 'x1', 'phase': 'end'});
    await _until(() => !host.streaming && host.streamingText.isEmpty);

    // Echo validation still replaces the optimistic user row exactly once.
    expect(await host.send('回显检查'), isTrue);
    final requestId = desk.dsBotCalls.lastWhere((call) => call.endpoint == 'send').payload['requestId'] as String;
    expect(host.items.where((item) => item.kind == DsBotItemKind.user && item.text == '回显检查'), hasLength(1));
    desk.emitFeed('message', {
      'botId': 'b2',
      'sessionId': 'b2c',
      'item': {
        'kind': 'user',
        'text': '回显检查',
        'time': 1700000012000,
        'id': 'u-echo',
        'requestId': requestId,
      },
    });
    await _until(() => host.items.any((item) => item.id == 'u-echo'));
    expect(host.items.where((item) => item.text == '回显检查'), hasLength(1));
    expect(host.wasDelivered(requestId), isTrue);
    desk.emitFeed('message', {
      'botId': 'b2',
      'sessionId': 'b2c',
      'item': {'kind': 'bot', 'text': '收到', 'time': 1700000013000, 'id': 'a-echo'},
    });
    await _until(() => host.items.last.text == '收到');
    expect(host.items.where((item) => item.text == '收到'), hasLength(1));
  });

  testWidgets('Bots tab shows the real desktop Host, streams, approves, lists tasks, creates and caches offline', (tester) async {
    final svc = await buildService();
    await pumpMobile(tester, svc);
    await switchTab(tester, 'Bots');
    await pumpUntil(
      tester,
      () => desk.dsBotCalls.any((call) => call.endpoint == 'state') && find.text('总管').evaluate().isNotEmpty,
    );
    await pumpUntil(tester, () => find.text('你好，我是总管').evaluate().isNotEmpty);
    expect(find.textContaining('桌面在线 · 桌面 ds-bot Host'), findsOneWidget);
    desk.emitFeed('message', {
      'botId': 'm1',
      'sessionId': 'm1c',
      'item': {
        'kind': 'view',
        'id': 'v1',
        'title': '预算表',
        'callId': 'call-v1',
        'time': 1700000001500,
        'view': {
          'type': 'table',
          'columns': ['项目', '费用'],
          'rows': [
            ['Weekend', 42],
          ],
        },
      },
    });
    await pumpUntil(tester, () => find.text('预算表', findRichText: true).evaluate().isNotEmpty);
    expect(find.text('Weekend', findRichText: true), findsOneWidget);

    // Left drawer: real Bots (with main marker) and groups in one list.
    await tapMobile(tester, find.byKey(const ValueKey('chat-menu')));
    expect(find.byKey(const ValueKey('bots-drawer')), findsOneWidget);
    expect(find.byKey(const ValueKey('desk-bot-row-m1')), findsOneWidget);
    expect(find.byKey(const ValueKey('desk-bot-row-b2')), findsOneWidget);
    expect(find.byKey(const ValueKey('desk-room-row-r1')), findsOneWidget);
    expect(find.text('总管 · 主理'), findsOneWidget);
    expect(find.byKey(const ValueKey('bots-memory')), findsOneWidget);
    expect(find.byKey(const ValueKey('bots-market')), findsOneWidget);

    await tapMobile(tester, find.byKey(const ValueKey('desk-room-row-r1')));
    await pumpUntil(
      tester,
      () => find.text('发布会').evaluate().isNotEmpty && find.text('群里好').evaluate().isNotEmpty,
    );
    expect(find.textContaining('群聊 · 桌面 Host 在线'), findsOneWidget);
    expect(find.text('收到'), findsOneWidget);

    await tapMobile(tester, find.byKey(const ValueKey('chat-menu')));
    await tapMobile(tester, find.byKey(const ValueKey('desk-bot-row-m1')));
    await pumpUntil(tester, () => find.text('你好，我是总管').evaluate().isNotEmpty);

    // Memory sheet shows the real Host entries.
    await tapMobile(tester, find.byKey(const ValueKey('chat-menu')));
    await tapMobile(tester, find.byKey(const ValueKey('bots-memory')));
    await pumpUntil(tester, () => find.text('回答简洁').evaluate().isNotEmpty);
    expect(desk.dsBotCalls.any((call) => call.endpoint == 'memory-view'), isTrue);
    await tester.tapAt(const Offset(195, 20));
    await settle(tester);

    // Send, streaming merge, stop and final message dedupe.
    await tester.enterText(editor, '帮我看看');
    await tapMobile(tester, find.byIcon(AppIcons.send));
    await pumpUntil(tester, () => desk.dsBotCalls.any((call) => call.endpoint == 'send'));
    final sent = desk.dsBotCalls.lastWhere((call) => call.endpoint == 'send');
    expect(sent.payload['sessionId'], 'm1c');
    expect(sent.payload['text'], '帮我看看');

    desk.emitFeed('stream', {'botId': 'm1', 'sessionId': 'm1c', 'attemptId': 's1', 'phase': 'start'});
    desk.emitFeed('stream', {'botId': 'm1', 'sessionId': 'm1c', 'attemptId': 's1', 'text': '流式'});
    desk.emitFeed('stream', {'botId': 'm1', 'sessionId': 'm1c', 'attemptId': 's1', 'text': '回复'});
    await pumpUntil(tester, () => find.textContaining('流式回复', findRichText: true).evaluate().isNotEmpty);
    // Desktop generation keeps the composer visible with a stop key and no
    // spinning progress bar.
    expect(find.byType(Composer), findsOneWidget);
    expect(find.byTooltip('桌面 Bot 当前仅支持文本消息'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byKey(const ValueKey('pengbao-generating-hint')), findsOneWidget);
    await tapMobile(tester, find.byIcon(AppIcons.stopGenerating));
    await pumpUntil(tester, () => desk.dsBotCalls.any((call) => call.endpoint == 'stop-chat'));
    expect(desk.dsBotCalls.lastWhere((call) => call.endpoint == 'stop-chat').payload, {'botId': 'm1'});

    desk.emitFeed('stream', {'botId': 'm1', 'sessionId': 'm1c', 'attemptId': 's1', 'phase': 'end'});
    desk.emitFeed('message', {
      'botId': 'm1',
      'sessionId': 'm1c',
      'item': {'kind': 'user', 'text': '帮我看看', 'time': 1700000010000},
    });
    desk.emitFeed('message', {
      'botId': 'm1',
      'sessionId': 'm1c',
      'item': {'kind': 'bot', 'text': '最终回复', 'time': 1700000011000},
    });
    await pumpUntil(tester, () => find.text('最终回复').evaluate().isNotEmpty);
    expect(find.text('帮我看看'), findsOneWidget);

    // Approval capsule and allow/reject only.
    expect(find.byKey(const ValueKey('bots-approval-chip')), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('bots-approval-chip')));
    expect(find.text('运行测试命令'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('approval-allow-a1')));
    await pumpUntil(tester, () => desk.dsBotCalls.any((call) => call.endpoint == 'approval-answer'));
    expect(desk.dsBotCalls.lastWhere((call) => call.endpoint == 'approval-answer').payload, {
      'id': 'a1',
      'choice': 'allow',
    });
    await pumpUntil(tester, () => find.byKey(const ValueKey('bots-approval-chip')).evaluate().isEmpty);
    await tester.tapAt(const Offset(195, 20));
    await settle(tester);

    // Right swipe: real tasks from state.
    await tester.dragFrom(const Offset(382, 320), const Offset(-160, 0));
    await settle(tester);
    expect(find.byKey(const ValueKey('bots-tasks-panel')), findsOneWidget);
    expect(find.text('整理周报'), findsOneWidget);
    expect(find.text('写文案'), findsOneWidget);
    expect(find.text('进行中'), findsOneWidget);
    await tapMobile(tester, find.text('关闭'));

    // Create Bot through create-bot and group through create-room.
    await tapMobile(tester, find.byKey(const ValueKey('bots-create')));
    await tapMobile(tester, find.byKey(const ValueKey('create-bot')));
    await tester.enterText(find.byKey(const ValueKey('create-bot-name')), '新助手');
    await tapMobile(tester, find.byKey(const ValueKey('create-bot-confirm')));
    await pumpUntil(
      tester,
      () =>
          desk.dsBotCalls.any((call) => call.endpoint == 'create-bot') &&
          desk.dsBotCalls.any((call) => call.endpoint == 'chat' && call.payload['botId'] == 'new-1') &&
          find.byKey(const ValueKey('create-bot-name')).evaluate().isEmpty &&
          find.text('新助手').evaluate().isNotEmpty,
    );
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(desk.dsBotCalls.lastWhere((call) => call.endpoint == 'create-bot').payload['name'], '新助手');

    await tapMobile(tester, find.byKey(const ValueKey('bots-create')));
    await tapMobile(tester, find.byKey(const ValueKey('create-group')));
    await tapMobile(tester, find.byKey(const ValueKey('create-group-pick-m1')));
    await tapMobile(tester, find.byKey(const ValueKey('create-group-pick-b2')));
    await tapMobile(tester, find.byKey(const ValueKey('create-group-confirm')));
    await pumpUntil(
      tester,
      () =>
          desk.dsBotCalls.any((call) => call.endpoint == 'create-room') &&
          desk.dsBotCalls.any((call) => call.endpoint == 'room-chat' && call.payload['roomId'] == 'room-new-1') &&
          find.byKey(const ValueKey('create-group-confirm')).evaluate().isEmpty &&
          find.text('新群聊').evaluate().isNotEmpty,
    );
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    final createdRoom = desk.dsBotCalls.lastWhere((call) => call.endpoint == 'create-room');
    expect(createdRoom.payload['members'], ['m1', 'b2']);
    expect(createdRoom.payload['admin'], 'm1');
    expect(createdRoom.payload['greet'], true);

    // Offline: phone Bot takes over, desktop rows stay as read-only cache.
    unawaited(desk.drop());
    await pumpUntil(tester, () => find.text('手机 Bot · 桌面离线').evaluate().isNotEmpty);
    expect(find.text('鹏宝'), findsWidgets);
    expect(find.textContaining('桌面端离线，已切换到手机 Bot'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('chat-menu')));
    expect(find.byKey(const ValueKey('desk-room-row-r1')), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('desk-room-row-r1')));
    await pumpUntil(tester, () => find.textContaining('桌面离线，群聊暂不可发送').evaluate().isNotEmpty);
    expect(find.text('群里好'), findsOneWidget);
    expect(find.text('收到'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('chat-menu')));
    await tapMobile(tester, find.byKey(const ValueKey('bot-row-pengbao')));
    await pumpUntil(tester, () => find.text('鹏宝').evaluate().isNotEmpty && find.byType(Composer).evaluate().isNotEmpty);
  });

  testWidgets('a desktop without ds-bot falls back to the phone Bot and says why', (tester) async {
    desk.unavailable = true;
    final svc = await buildService();
    await pumpMobile(tester, svc);
    await switchTab(tester, 'Bots');
    await pumpUntil(
      tester,
      () =>
          desk.dsBotCalls.any((call) => call.endpoint == 'hello') &&
          find.text('手机 Bot · 桌面端未启用 DS Bot').evaluate().isNotEmpty,
    );
    expect(find.text('鹏宝'), findsWidgets);
    expect(find.textContaining('桌面端未安装或未启用 DS Bot'), findsOneWidget);
    await tester.dragFrom(const Offset(382, 320), const Offset(-160, 0));
    await settle(tester);
    expect(find.byKey(const ValueKey('bots-tasks-panel')), findsOneWidget);
    expect(find.text('暂无任务'), findsOneWidget);
    expect(find.textContaining('桌面离线且无缓存'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  });
}

// The frames below are what the desktop relay forwards between a phone and the
// desktop host. Transport is a loopback socket because the product only dials the main site over TLS.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/pengbao/pengbao_computer.dart';
import 'package:dsh_app/pengbao/pengbao_relay.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/pengbao/pengbao_voice.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_app/ui/pengbao/pengbao_mobile.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'mobile_harness.dart';

http.Response _json(Object value, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(value)), status);

const _uuid = '6f1c9b6e-2b5a-4c9f-8f0e-1d2b3c4d5e6f';
const _session = '00000000-0000-4000-8000-000000000001';

class _Desk {
  _Desk() {
    unawaited(_serve());
  }
  final hellos = <CloudJson>[];
  final tokens = <String>[];
  final methods = <String>[];
  final opened = <String>[];
  final prompts = <CloudJson>[];
  List<DesktopDevice> known = [const DesktopDevice(id: _uuid, name: 'Studio')];
  List<CloudJson> sessionRows = [
    {
      'sessionId': _session,
      'updatedAt': 1,
      'running': false,
      'blank': false,
      'agentAvailable': true,
      'projections': {
        'asOfSeq': 1,
        'values': {'title': 'Phone task'},
      },
    },
  ];
  bool approve = true;
  bool acceptPrompt = true;
  bool echoPrompt = true;
  bool failList = false;
  bool liveDuringPage = false;
  bool rejectOversized = false;
  bool shrinkPages = false;
  final frameSizes = <int>[];
  final windows = <int>[];
  final pageRequests = <CloudJson>[];

  bool offline = false;
  HttpServer? _server;
  WebSocket? _socket;
  int _received = 0;
  int _sent = 0;
  String? _events;
  String? _follow;
  final _records = <CloudJson>[];
  int _delivered = 0;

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
    _follow = null;
    try {
      await for (final raw in socket) {
        final frame = jsonDecode(raw as String) as CloudJson;
        switch (frame['type']) {
          case 'hello':
            hellos.add(frame);
            if (offline) {
              await socket.close(4404, 'offline');
              continue;
            }
            socket.add(jsonEncode({'type': 'pending', 'session_id': _session}));
            if (approve) {
              socket.add(jsonEncode({'type': 'connected', 'session_id': _session}));
            } else {
              socket.add(jsonEncode({'type': 'disconnected', 'session_id': _session, 'reason': 'rejected'}));
            }
          case 'auth':
            tokens.add(frame['token'] as String);
            socket.add(jsonEncode({'type': 'authenticated'}));
          case 'ping':
            socket.add(jsonEncode({'type': 'pong'}));
          case 'data':
            if (frame['seq'] != ++_received) continue;
            final payload = _object(frame['payload']);
            switch (payload['type']) {
              case 'client-request':
                final method = payload['method'] as String;
                methods.add(method);
                final args = _object(_object(payload['payload'])['args']);
                if (method == 'session/prompt') prompts.add(_object(args['request']));
                final value = switch (method) {
                  'session/list' => {'items': sessionRows},
                  'session/page' => _page(_object(args['request'])),
                  'session/prompt' => {'accepted': acceptPrompt},
                  'session/create' => {'sessionId': _session},
                  _ => null,
                };
                _data({
                  'type': 'server-response',
                  'rpcId': payload['rpcId'],
                  'result': method == 'session/list' && failList
                      ? {'ok': false, 'error': {'code': 'HOST_ERROR', 'message': 'Desktop request failed'}}
                      : {'ok': true, 'value': value},
                });
                if (method == 'session/prompt' && acceptPrompt && echoPrompt) await _reply();
              case 'open':
                final endpoint = payload['endpoint'] as String;
                opened.add(endpoint);
                final stream = payload['streamId'] as String;
                if (endpoint == r'$events') {
                  _events = stream;
                  _item(_events, {'type': 'ready', 'clientId': 'desk', 'host': {}});
                } else if (endpoint == 'session/follow') {
                  _follow = stream;
                  _delivered = _records.length;
                  _streamRevision = 0;
                  _item(_follow, {
                    'type': 'snapshot',
                    'header': {'version': 4, 'id': _session, 'createdAt': 1},
                    'projections': {'asOfSeq': _records.length - 1, 'values': {}},
                    'assistantStream': {'revision': 0},
                    ..._page(_object(_object(payload['payload'])['args'])['request'] as CloudJson),
                  });
                }
              case 'cancel':
                methods.add('stream/${payload['streamId']}');
            }
        }
      }
    } finally {
      if (identical(_socket, socket)) _socket = null;
    }
  }

  bool _isMessage(CloudJson record) {
    final type = _object(record['event'])['type'];
    return type == 'user/message' || type == 'assistant/message';
  }

  // Matches 0.16.0.22 for an append-only, single-turn log. `shrinkPages` mirrors
  // the post-c4e619b relay: an over-budget page keeps only the newest message
  // group as a suffix, reports hasMore and preserves the original cursor.
  CloudJson _page(CloudJson request) {
    expect(request['address'], containsPair('kind', 'session'));
    pageRequests.add(Map<String, Object?>.from(request));
    final limit = request['maxMessages'] as int;
    windows.add(limit);
    final cursor = request['throughSeq'] as int? ?? _records.length - 1;
    final end = request['beforeSeq'] as int? ?? cursor + 1;
    var start = end;
    var count = 0;
    while (start > 0 && count < limit) {
      final type = _records[--start]['event']['type'];
      if (type == 'user/message' || type == 'assistant/message') count++;
    }
    if (request.containsKey('beforeSeq') && liveDuringPage) {
      liveDuringPage = false;
      addText('live');
      _item(_follow, _records.last);
      _delivered = _records.length;
    }
    var rows = _records.sublist(start, end);
    if (shrinkPages && rows.length > 1) {
      var cut = rows.length - 1;
      while (cut > 0 && !_isMessage(rows[cut])) {
        cut--;
      }
      if (cut > 0 && _isMessage(rows[cut])) {
        rows = rows.sublist(cut);
        start += cut;
      }
    }
    return {'cursor': cursor, 'records': rows, 'hasMore': start > 0};
  }

  void addText(String text, {int padding = 0}) {
    _event('assistant/message', _records.length, {
      'turn': 1,
      'step': 1,
      'message': {
        'role': 'assistant',
        'content': [
          if (padding > 0) {'type': 'reasoning', 'text': 'x' * padding},
          {'type': 'text', 'text': text},
        ],
        'source': {'kind': 'model'},
      },
    });
  }

  // What the desktop host emits once a phone prompt is accepted. A phone that
  // is not following yet reads them from its next snapshot.
  Future<void> _reply() async {
    final seq = _records.length;
    _event('user/message', seq, {
      'content': prompts.last['content'],
      'role': 'user',
      'source': {'kind': 'user', 'rpcId': prompts.last['requestId']},
    });
    _event('turn/start', seq + 1, {'turn': 1});
    _event('assistant/message', seq + 2, {
      'turn': 1,
      'step': 1,
      'message': {
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': 'done'},
        ],
        'source': {'kind': 'model'},
      },
    });
    _event('turn/end', seq + 3, {
      'turn': 1,
      'reason': {'kind': 'completed'},
    });
    for (; _delivered < _records.length; _delivered++) {
      _item(_follow, _records[_delivered]);
    }
  }

  void _event(String type, int seq, CloudJson data) => _records.add({
    'type': 'event',
    'event': {'type': type, 'seq': seq, 'time': 1, 'data': data},
  });

  void seedHistory(String question, String answer) {
    _event('user/message', 0, {
      'content': [
        {'type': 'text', 'text': question},
      ],
      'role': 'user',
      'source': {'kind': 'user'},
    });
    _event('assistant/message', 1, {
      'turn': 1,
      'step': 1,
      'message': {
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': answer},
        ],
        'source': {'kind': 'model'},
      },
    });
  }

  void hostEvent(String event, List<Object?> args) => _item(_events, {'type': 'emit', 'event': event, 'args': args});

  int _streamRevision = 0;

  void emitStreamStart({String attemptId = 'a1'}) => _data({
    'type': 'item',
    'streamId': _follow,
    'value': {
      'type': 'assistant-stream',
      'frame': {
        'type': 'start',
        'attemptId': attemptId,
        'revision': ++_streamRevision,
        'turn': 1,
        'step': 1,
        'startedAfterSeq': _records.length - 1,
      },
    },
  });

  void emitStreamText(String text, {String attemptId = 'a1'}) => _data({
    'type': 'item',
    'streamId': _follow,
    'value': {
      'type': 'assistant-stream',
      'frame': {
        'type': 'chunk',
        'attemptId': attemptId,
        'revision': ++_streamRevision,
        'index': _streamRevision,
        'time': 1700000000000 + _streamRevision,
        'chunk': {'type': 'text-delta', 'index': 0, 'text': text},
      },
    },
  });

  void failFollow(String code) => _data({
    'type': 'error',
    'streamId': _follow,
    'error': {'code': code, 'message': 'gone', 'details': <String, Object?>{}},
  });

  void _item(String? stream, Object value) => _data({'type': 'item', 'streamId': stream, 'value': value});

  // c4e619b keeps the newest complete message group of an over-budget history
  // frame; anything else indivisible becomes a scoped FRAME_TOO_LARGE error.
  CloudJson? _smaller(CloudJson payload) {
    Map<String, Object?>? shrink(Map value) {
      final records = value['records'];
      if (records is! List || records.length < 2 || value['hasMore'] is! bool) return null;
      var cut = records.length - 1;
      while (cut > 0 && !_isMessage(_object(records[cut]))) {
        cut--;
      }
      if (cut == 0 || !_isMessage(_object(records[cut]))) return null;
      return {...Map<String, Object?>.from(value), 'records': records.sublist(cut), 'hasMore': true};
    }

    final value = payload['value'];
    if (payload['type'] == 'item' && value is Map && value['type'] == 'snapshot') {
      final next = shrink(value);
      return next == null ? null : {...payload, 'value': next};
    }
    final result = payload['result'];
    if (payload['type'] == 'server-response' && result is Map && result['ok'] == true) {
      final body = result['value'];
      if (body is Map && body['cursor'] is int) {
        final next = shrink(body);
        return next == null
            ? null
            : {
                ...payload,
                'result': {...Map<String, Object?>.from(result), 'value': next},
              };
      }
    }
    return null;
  }

  CloudJson? _rejected(CloudJson payload) {
    const error = {'code': 'FRAME_TOO_LARGE', 'message': 'Desktop response exceeds the mobile frame limit'};
    final stream = payload['streamId'];
    if (payload['type'] == 'item' && stream is String) {
      if (stream == _follow) _follow = null;
      return {'type': 'error', 'streamId': stream, 'error': error};
    }
    if (payload['type'] == 'server-response' && payload['rpcId'] is String) {
      return {
        'type': 'server-response',
        'rpcId': payload['rpcId'],
        'result': {'ok': false, 'error': error},
      };
    }
    return null;
  }

  void _data(CloudJson original) {
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) return;
    try {
      var payload = original;
      while (true) {
        final seq = _sent + 1;
        final frame = jsonEncode({'type': 'data', 'session_id': _session, 'seq': seq, 'payload': payload});
        final size = utf8.encode(frame).length;
        frameSizes.add(size);
        if (size <= 1024 * 1024) {
          _sent = seq;
          socket.add(frame);
          return;
        }
        if (!rejectOversized) {
          socket.add(jsonEncode({'type': 'disconnected', 'session_id': _session, 'reason': 'offline'}));
          unawaited(socket.close(1000));
          return;
        }
        final smaller = _smaller(payload);
        if (smaller != null) {
          payload = smaller;
          continue;
        }
        _sent = seq;
        final rejected = _rejected(payload);
        if (rejected == null) {
          socket.add(jsonEncode({'type': 'disconnected', 'session_id': _session, 'reason': 'offline'}));
          unawaited(socket.close(1000));
          return;
        }
        socket.add(jsonEncode({'type': 'data', 'session_id': _session, 'seq': seq, 'payload': rejected}));
        return;
      }
    } on Object {
      // The phone hung up first.
    }
  }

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

CloudJson _object(Object? value) => value is CloudJson ? value : fail('unexpected frame $value');

Future<void> _until(bool Function() ready, [String Function()? why]) async {
  for (var tick = 0; tick < 500 && !ready(); tick++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(ready(), isTrue, reason: why?.call());
}


Finder get _messageList => find.byKey(const ValueKey('pengbao-message-list'));

ScrollPosition _messageScroll(WidgetTester tester) =>
    tester.state<ScrollableState>(find.descendant(of: _messageList, matching: find.byType(Scrollable))).position;

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dsh/secrets');
  late _Desk desk;
  late AppSecureStorage storage;
  late PengbaoService service;
  late PengbaoCloud cloud;

  Future<void> connect(
    String platform, {
    CloudJson audio = const {},
    List<Map<String, Object?>> chatRows = const [],
    Map<String, Object?>? cloudChat,
  }) async {
    storage = AppSecureStorage.forPlatform(platform);
    await storage.write(key: 'pengbao.refresh', value: 'renew');
    service = PengbaoService(
      client: MockClient((request) async {
        switch (request.url.path) {
          case '/api/v1/auths/sessions/refresh':
            return _json({'token': 'access', 'refresh_token': 'renewed'});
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
          case '/api/v1/chats/list':
            return _json(chatRows);
          case '/api/v1/chats/cloud-1':
            return _json(cloudChat ?? {});
          case '/api/v1/chats/cloud-1/messages':
            return _json(true);
          case '/api/v1/chats/cloud-1/new':
            return _json({'id': 'cloud-1', 'user_id': 'owner', 'title': 'Cloud chat', 'chat': {'history': {'messages': {}, 'currentId': null}}});
          case '/api/config':
            return _json({'audio': audio});
          case '/api/v1/audio/transcriptions':
            return _json({'text': ' 你好 '});
          case '/api/v1/audio/speech':
            return http.Response.bytes(Uint8List(8), 200, headers: {'content-type': 'audio/wav'});
        }
        fail('Unexpected request ${request.url.path}');
      }),
      storage: storage,
      socket: (_) => WebSocket.connect(desk.url),
    );
    await service.restore();
    cloud = await service.cloud();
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
          vault[key] = call.arguments['value'] as String;
          return null;
        case 'delete':
          vault.remove(key);
          return null;
        default:
          fail('Unexpected method');
      }
    });
    desk = _Desk();
  });

  tearDown(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    service.close();
    await desk.close();
  });

  test('the relay forwards only phone calls and pairs with one desktop', () async {
    await connect('android');
    final relay = PengbaoRelay(const DesktopDevice(id: _uuid, name: 'Studio'));
    await cloud.connect(relay);
    expect(relay.connected, isTrue);
    expect(desk.hellos.single, {'type': 'hello', 'role': 'mobile', 'device_id': _uuid, 'token': 'access'});
    final listed = await relay.call('session/list', {});
    expect((listed as RpcOk).value, containsPair('items', anything));
    expect(desk.methods, ['session/list']);

    final refused = await relay.call('files/read', {'path': 'secret'});
    expect((refused as RpcError).error.code, 'METHOD_NOT_ALLOWED');
    relay.start(
      onFrame: (frame) => expect((frame['error'] as CloudJson)['code'], 'METHOD_NOT_ALLOWED'),
      onLost: (_, _) {},
    );
    relay.open('stream', 'terminal/exec', {});
    expect(desk.methods, ['session/list']);
    expect(desk.opened, isEmpty);

    relay.renew('rotated');
    await _until(() => desk.tokens.contains('rotated'));
    await relay.close();
    expect(relay.connected, isFalse);
  });

  test('desktop rejection, offline desktop and invalid frames end the link', () async {
    await connect('ios');
    final rejected = PengbaoRelay(const DesktopDevice(id: _uuid, name: 'Studio'));
    desk.approve = false;
    await expectLater(cloud.connect(rejected), throwsA(isA<DshCarrierLostException>()));
    expect(await rejected.disconnected, '电脑拒绝了连接');

    desk.offline = true;
    final offline = PengbaoRelay(const DesktopDevice(id: _uuid, name: 'Studio'));
    await expectLater(cloud.connect(offline), throwsA(isA<DshCarrierLostException>()));
    expect(await offline.disconnected, '电脑已离线');
  });

  for (final platform in ['android', 'ios', 'ohos']) {
    test('$platform runs a phone prompt on the same-account computer and can switch to this phone', () async {
      await connect(platform);
      final computer = PengbaoComputer(cloud);
      await computer.discover(auto: true);
      await _until(
        () => computer.ready && !computer.loading || computer.notice == '连接失败，请检查电脑是否在线后重试',
        () => '${computer.notice} ${desk.hellos} ${desk.methods} ${desk.opened} ${desk.sockets}',
      );
      expect(
        computer.ready,
        isTrue,
        reason: '${computer.notice} ${desk.hellos} ${desk.methods} ${desk.opened} ${desk.sockets}',
      );
      expect(computer.device, const DesktopDevice(id: _uuid, name: 'Studio'));
      expect(computer.sessions.single.title, 'Phone task');

      var accepted = false;
      await computer.send('hi', () => accepted = true);
      await _until(() => !computer.running && computer.messages.length == 2);
      expect(accepted, isTrue);
      final prompt = desk.prompts.single;
      expect(prompt.keys, unorderedEquals(['requestId', 'sessionId', 'mode', 'content']));
      expect(prompt['sessionId'], _session);
      expect(prompt['content'], [
        {'type': 'text', 'text': 'hi'},
      ]);
      expect(computer.messages, [
        {'role': 'user', 'content': 'hi'},
        {'role': 'assistant', 'content': 'done'},
      ]);
      expect(desk.methods, isNot(contains('files/read')));

      await computer.cancel();
      expect(desk.methods.last, 'session/cancel');
      computer.switchToLocal();
      expect(computer.local, isTrue);
      expect(computer.ready, isFalse);
      expect(computer.messages, isEmpty);
      await _until(() => desk.sockets == 0);

      const second = DesktopDevice(id: '0f1c9b6e-2b5a-4c9f-8f0e-1d2b3c4d5e6f', name: 'Laptop');
      desk.known = [second, const DesktopDevice(id: _uuid, name: 'Studio')];
      desk.approve = true;
      // A later launch stays on this phone until the user picks a computer again.
      final again = PengbaoComputer(cloud);
      await again.discover(auto: true);
      expect(again.local, isTrue);
      expect(desk.hellos, hasLength(1));
      await again.connect(second);
      final later = PengbaoComputer(cloud);
      await later.discover(auto: true);
      await _until(() => later.ready || later.notice == '连接失败，请检查电脑是否在线后重试');
      expect(later.device?.name, 'Laptop');
      computer.dispose();
      again.dispose();
      later.dispose();
    });
  }

  test('an ambiguous account chooses a computer only after the user picks one', () async {
    await connect('ohos');
    desk.known = [
      const DesktopDevice(id: _uuid, name: 'Studio'),
      const DesktopDevice(id: '0f1c9b6e-2b5a-4c9f-8f0e-1d2b3c4d5e6f', name: 'Laptop'),
    ];
    final computer = PengbaoComputer(cloud);
    await computer.discover(auto: true);
    expect(computer.ready, isFalse);
    expect(computer.local, isTrue);
    expect(computer.devices.map((device) => device.name), ['Studio', 'Laptop']);
    expect(desk.hellos, isEmpty);
    computer.dispose();
  });

  test('without a computer online the phone talks to Pengbao itself', () async {
    await connect('ios');
    desk.known = [];
    final computer = PengbaoComputer(cloud);
    await computer.discover(auto: true);
    expect(computer.local, isTrue);
    expect(desk.hellos, isEmpty);
    computer.dispose();
  });

  test('discovery keeps known devices offline and honors explicit online flags', () async {
    await connect('ios');
    const studio = DesktopDevice(id: _uuid, name: 'Studio');
    const laptop = DesktopDevice(id: '0f1c9b6e-2b5a-4c9f-8f0e-1d2b3c4d5e6f', name: 'Laptop');
    final computer = PengbaoComputer(cloud);
    desk.known = [studio, laptop];
    await computer.discover();
    expect(computer.devices.map((device) => device.name), ['Studio', 'Laptop']);
    expect(computer.devices.every((device) => device.online), isTrue);

    desk.known = [studio];
    await computer.discover();
    expect(computer.devices.firstWhere((device) => device.id == laptop.id).online, isFalse);
    expect(computer.devices.firstWhere((device) => device.id == studio.id).online, isTrue);

    desk.known = [studio, laptop.copyWith(online: false)];
    await computer.discover();
    expect(computer.devices.firstWhere((device) => device.id == laptop.id).online, isFalse);
    computer.dispose();
  });

  test('offline devices keep cached history read-only and reconnect when they return', () async {
    await connect('android');
    const studio = DesktopDevice(id: _uuid, name: 'Studio');
    desk.known = [studio];
    final computer = PengbaoComputer(cloud);
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);
    expect(computer.sessions.single.title, 'Phone task');
    await computer.send('hi', () {});
    await _until(() => !computer.running && computer.messages.length == 2);

    await desk.drop();
    await _until(() => computer.offline);
    expect(computer.ready, isFalse);
    expect(computer.sessions.single.title, 'Phone task');
    expect(computer.messages, hasLength(2));
    expect(computer.device?.online, isFalse);
    var accepted = false;
    await computer.send('offline', () => accepted = true);
    expect(accepted, isFalse);
    expect(desk.prompts, hasLength(1));

    desk.known = [studio.copyWith(online: false)];
    final offline = PengbaoComputer(cloud);
    await offline.discover();
    expect(offline.devices.single.online, isFalse);
    await offline.openOffline(offline.devices.single);
    expect(offline.offline, isTrue);
    expect(offline.sessions.single.title, 'Phone task');
    offline.open(_session);
    await _until(() => offline.messages.length == 2);
    expect(offline.messages, computer.messages);
    var rejected = false;
    await offline.send('again', () => rejected = true);
    expect(rejected, isFalse);
    expect(desk.prompts, hasLength(1));

    desk.known = [studio];
    await offline.discover();
    await _until(
      () => offline.ready && !offline.loading && offline.active == _session && offline.messages.length == 2,
    );
    expect(offline.offline, isFalse);
    expect(offline.device?.online, isTrue);
    computer.dispose();
    offline.dispose();
  });

  test('a failed reconnect is retried automatically by later discovery', () async {
    await connect('android');
    const studio = DesktopDevice(id: _uuid, name: 'Studio');
    desk.known = [studio];
    final computer = PengbaoComputer(cloud);
    addTearDown(computer.dispose);
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);

    desk.offline = true;
    await desk.drop();
    await _until(() => computer.offline);
    final before = desk.hellos.length;
    await computer.discover();
    await _until(() => desk.hellos.length > before && computer.offline && !computer.pending);

    // The device is listed online again: the next quiet discovery retries and
    // reconnects without the user opening the picker or tapping connect.
    desk.offline = false;
    await computer.discover();
    await _until(() => computer.ready && !computer.loading);
    expect(computer.device, const DesktopDevice(id: _uuid, name: 'Studio'));
    expect(computer.offline, isFalse);
  });

  test('desktop initial list failure keeps the channel, without opening an unselected session', () async {
    await connect('android');
    desk.failList = true;
    final computer = PengbaoComputer(cloud);
    addTearDown(computer.dispose);
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);
    expect(computer.problem, isNotNull);
    var sent = false;
    await computer.send('not synchronized', () => sent = true);
    expect(sent, isFalse);
    expect(desk.prompts, isEmpty);
    desk.failList = false;
    await computer.refresh();
    expect(computer.sessions.single.title, 'Phone task');
    expect(desk.opened, [r'$events']);
    expect(desk.hellos, hasLength(1));
  });

  test('desktop paged history survives three reconnects and live events during paging', () async {
    await connect('android');
    final computer = PengbaoComputer(cloud);
    addTearDown(computer.dispose);
    final expected = [for (var i = 0; i < 20; i++) 'row-$i'];
    for (final text in expected) {
      desk.addText(text, padding: 96000);
    }
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);
    expect(desk.windows, isEmpty);
    desk.liveDuringPage = true;
    computer.open(_session);
    expected.add('live');
    await _until(() => computer.offline || computer.messages.length == expected.length);
    expect(computer.ready, isTrue, reason: 'frame bytes: ${desk.frameSizes}');
    expect(computer.messages.map((m) => m['content']), expected);
    final selected = <String?>[];
    computer.addListener(() => selected.add(computer.active));
    for (var i = 0; i < 3; i++) {
      await desk.drop();
      await _until(() => computer.offline);
      final before = desk.windows.length;
      await computer.discover();
      await _until(() => desk.windows.length > before && computer.ready && !computer.syncing &&
          computer.messages.length == expected.length);
      expect(computer.messages.map((m) => m['content']), expected);
    }
    expect(desk.frameSizes, everyElement(lessThanOrEqualTo(1024 * 1024)));
    expect(desk.hellos, hasLength(4));
    expect(selected, everyElement(_session));
    var accepted = false;
    await computer.send('after reconnect', () => accepted = true);
    await _until(() => !computer.running && computer.messages.length == expected.length + 2);
    expect(accepted, isTrue);
    expect(desk.prompts.single['sessionId'], _session);
    expect(desk.hellos.last['device_id'], _uuid);
    expect(desk._records[expected.length]['event']['data']['source']['rpcId'], desk.prompts.single['requestId']);
    computer.open(null);
    computer.open(_session);
    await _until(() => computer.messages.length == expected.length + 2);
    expect(computer.messages.map((m) => m['content']), [...expected, 'after reconnect', 'done']);
  });

  test('desktop oversized single event stops automatic replay, retains cached selection', () async {
    await connect('android');
    final computer = PengbaoComputer(cloud);
    addTearDown(computer.dispose);
    desk.addText('oversized', padding: 1024 * 1024);
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);
    computer.open(_session);
    await _until(() => computer.offline);
    for (var i = 0; i < 3; i++) {
      await computer.discover();
      await _until(() => !computer.pending && !computer.loading && (computer.offline || computer.problem != null));
    }
    expect(desk.windows, [6, 1]);
    expect(computer.active, _session);
    expect(computer.problem, isNotNull);
    expect(computer.ready, isTrue);
  });

  test('desktop prompt requires acceptance and the matching stored user event', () async {
    await connect('android');
    final computer = PengbaoComputer(cloud);
    addTearDown(computer.dispose);
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);
    var accepted = false;
    desk.acceptPrompt = false;
    await computer.send('rejected', () => accepted = true);
    expect(accepted, isFalse);
    expect(computer.problem, isNotNull);
    expect(desk._records.where((row) => _object(row['event'])['type'] == 'user/message'), isEmpty);
    await _until(() => computer.canSend);
    desk.acceptPrompt = true;
    desk.echoPrompt = false;
    final pending = computer.send('unconfirmed', () => accepted = true);
    await _until(() => desk.prompts.length == 2);
    desk.addText('other');
    desk._item(desk._follow, desk._records.last);
    await _until(() => computer.messages.isNotEmpty);
    expect(accepted, isFalse);
    expect(desk._records.where((row) => _object(row['event'])['type'] == 'user/message'), isEmpty);
    await desk.drop();
    await pending;
    expect(accepted, isFalse);
    await _until(() => computer.offline);
    expect(computer.problem, isNotNull);
  });

  test('desktop shrunken history pages with hasMore and original cursor still restore every message', () async {
    await connect('android');
    final computer = PengbaoComputer(cloud);
    addTearDown(computer.dispose);
    final expected = [for (var i = 0; i < 20; i++) 'row-$i'];
    for (final text in expected) {
      desk.addText(text, padding: 96000);
    }
    desk.shrinkPages = true;
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);
    computer.open(_session);
    await _until(() => computer.ready && !computer.syncing && computer.messages.length == expected.length);
    expect(computer.messages.map((m) => m['content']), expected);
    expect(computer.active, _session);
    expect(desk.hellos, hasLength(1));
    expect(desk.frameSizes, everyElement(lessThanOrEqualTo(1024 * 1024)));
    final pages = [
      for (final request in desk.pageRequests)
        if (request.containsKey('beforeSeq')) request,
    ];
    expect(
      pages.every((request) => request['throughSeq'] == 19 && request['maxMessages'] == 6),
      isTrue,
      reason: '$pages',
    );
    expect([for (final request in pages) request['beforeSeq']], [for (var seq = 19; seq > 0; seq--) seq]);
  });

  test('desktop oversized snapshot reports frame limit, keeps selection and stops automatic follow', () async {
    await connect('android');
    final computer = PengbaoComputer(cloud);
    addTearDown(computer.dispose);
    desk.addText('oversized', padding: 1024 * 1024);
    desk.rejectOversized = true;
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);
    computer.open(_session);
    await _until(() => computer.problem != null && !computer.syncing);
    expect(computer.ready, isTrue);
    expect(computer.active, _session);
    expect(computer.canSend, isFalse);
    expect(computer.problem, contains('过大'));
    expect(desk.opened.where((entry) => entry == 'session/follow'), hasLength(1));
    expect(desk.hellos, hasLength(1));
    expect(desk.sockets, 1);
    for (var i = 0; i < 3; i++) {
      await computer.refresh();
      expect(computer.loading, isFalse);
      expect(computer.problem, contains('过大'));
      expect(computer.active, _session);
    }
    expect(desk.opened.where((entry) => entry == 'session/follow'), hasLength(1));
    expect(desk.hellos, hasLength(1));
    expect(desk.sockets, 1);
  });

  test('desktop oversized older page keeps channel and selection, reports it and still sends', () async {
    await connect('android');
    final computer = PengbaoComputer(cloud);
    addTearDown(computer.dispose);
    desk.addText('huge', padding: 1024 * 1024);
    final recent = [for (var i = 0; i < 7; i++) 'row-$i'];
    for (final text in recent) {
      desk.addText(text);
    }
    desk.rejectOversized = true;
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);
    computer.open(_session);
    await _until(() => !computer.syncing && computer.problem != null);
    expect(computer.ready, isTrue);
    expect(computer.active, _session);
    expect(computer.problem, contains('过大'));
    expect(computer.messages.map((m) => m['content']), recent);
    expect(desk.hellos, hasLength(1));
    expect(desk.sockets, 1);
    var accepted = false;
    await computer.send('still works', () => accepted = true);
    await _until(() => accepted && !computer.running);
    expect(desk.prompts.single['sessionId'], _session);
    expect(computer.messages.last, {'role': 'assistant', 'content': 'done'});
    expect(desk.sockets, 1);
  });

  test('host events refresh the desktop session list and stale sessions are dropped', () async {
    await connect('android');
    const studio = DesktopDevice(id: _uuid, name: 'Studio');
    desk.known = [studio];
    final computer = PengbaoComputer(cloud);
    addTearDown(computer.dispose);
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);
    expect(computer.sessions.single.title, 'Phone task');
    computer.open(_session);
    await _until(() => desk.opened.contains('session/follow'));

    // The desktop reports the session removed: the list refreshes and the stale
    // active id is cleared instead of being kept for further requests.
    desk.sessionRows = [];
    desk.hostEvent('api-session/removed', [_session]);
    await _until(() => computer.sessions.isEmpty && computer.active == null && !computer.loading);

    // A new session added on the desktop appears without a manual refresh.
    const second = '00000000-0000-4000-8000-000000000002';
    desk.sessionRows = [
      {
        'sessionId': second,
        'updatedAt': 2,
        'running': false,
        'blank': false,
        'agentAvailable': true,
        'projections': {
          'asOfSeq': 1,
          'values': {'title': 'Added on desktop'},
        },
      },
    ];
    desk.hostEvent('api-session/added', [
      desk.sessionRows.single,
    ]);
    await _until(() => computer.sessions.length == 1 && computer.sessions.single.sessionId == second);
    expect(computer.sessions.single.title, 'Added on desktop');

    // A follow error for a vanished session is mapped and does not leave a
    // stuck stale active session.
    final listsBefore = desk.methods.where((method) => method == 'session/list').length;
    computer.open(second);
    await _until(() => desk.opened.where((endpoint) => endpoint == 'session/follow').length >= 2);
    desk.failFollow('session/not-found');
    await _until(
      () =>
          computer.active == null &&
          computer.problem == null &&
          desk.methods.where((method) => method == 'session/list').length > listsBefore,
    );
  });

  testWidgets('switching between the computer and this phone swaps sessions, messages and caches', (tester) async {
    const cloudRaw = {
      'id': 'cloud-1',
      'user_id': 'owner',
      'title': 'Cloud chat',
      'updated_at': 1,
      'chat': {
        'models': ['m'],
        'params': {},
        'history': {
          'messages': {
            'c1': {
              'id': 'c1',
              'role': 'user',
              'content': 'cloud question',
              'childrenIds': ['c2'],
            },
            'c2': {
              'id': 'c2',
              'parentId': 'c1',
              'role': 'assistant',
              'content': 'cloud answer',
              'done': true,
            },
          },
          'currentId': 'c2',
        },
      },
      'write_access': true,
    };
    await connect(
      'android',
      chatRows: [
        {'id': 'cloud-1', 'title': 'Cloud chat'},
      ],
      cloudChat: cloudRaw,
    );
    desk.known = [const DesktopDevice(id: _uuid, name: 'Studio')];
    desk.seedHistory('desk question', 'desk answer');
    await pumpMobile(tester, service);
    Future<void> pumpUntil(bool Function() ready) async {
      for (var i = 0; i < 400 && !ready(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(ready(), isTrue);
    }

    await pumpUntil(() => find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    await drawer(tester);
    expect(find.text('电脑会话'), findsWidgets);
    expect(find.text('Phone task'), findsOneWidget);
    expect(find.text('Cloud chat'), findsNothing);
    await tapMobile(tester, find.byKey(const ValueKey('remote-session-$_session')));
    await pumpUntil(() => find.text('desk answer').evaluate().isNotEmpty);
    expect(find.text('desk question'), findsOneWidget);
    expect(find.text('cloud answer'), findsNothing);

    await tester.enterText(editor, 'unsent');
    await tester.runAsync(() => desk.drop());
    await pumpUntil(() => find.textContaining('仅可查看已缓存').evaluate().isNotEmpty);
    final before = desk.hellos.length;
    await tester.pump(const Duration(seconds: 15));
    await pumpUntil(() => desk.hellos.length > before && find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    expect(find.text('Phone task'), findsOneWidget);
    expect(tester.widget<TextField>(editor).controller!.text, 'unsent');
    await tester.enterText(editor, '');

    // Switching back to this phone restores the cloud list and its messages.
    await openDevices(tester);
    await tapMobile(tester, find.text('使用本机'));
    await settle(tester);
    await pumpUntil(() => true);
    await drawer(tester);
    await pumpUntil(() => find.text('Cloud chat').evaluate().isNotEmpty);
    expect(find.text('Phone task'), findsNothing);
    await tapMobile(tester, find.byKey(const ValueKey('cloud-session-cloud-1')));
    await pumpUntil(() => find.text('cloud answer').evaluate().isNotEmpty);
    expect(find.text('desk answer'), findsNothing);

    // Switching to the desktop from the drawer drops the cloud conversation.
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('drawer-device-$_uuid')));
    await pumpUntil(() => find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    expect(find.text('cloud answer'), findsNothing);
    await drawer(tester);
    await pumpUntil(() => find.text('Phone task').evaluate().isNotEmpty);
    expect(find.text('Cloud chat'), findsNothing);
    await tapMobile(tester, find.byKey(const ValueKey('remote-session-$_session')));
    await pumpUntil(() => find.text('desk answer').evaluate().isNotEmpty);
    expect(find.text('cloud answer'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  });

  test('voice uses the web configuration and reports what the site has not set up', () async {
    await connect('android');
    await expectLater(
      cloud.transcribe(Uint8List(8)),
      throwsA(isA<PengbaoFailure>().having((error) => error.message, 'message', '网页端未提供语音配置')),
    );
    service.close();
    await connect(
      'android',
      audio: {
        'stt': {'engine': 'whisper'},
        'tts': {'engine': 'openai', 'voice': 'alloy'},
      },
    );
    expect(await PengbaoRecognizer(cloud).transcribe(Uint8List(8)), '你好');
    final clip = await cloud.speak('hello');
    expect(clip.mime, 'audio/wav');
    expect(clip.bytes, hasLength(8));
    service.close();
    // A closed session no longer reaches the site.
    await expectLater(cloud.transcribe(Uint8List(8)), throwsA(isA<PengbaoFailure>()));
  });

  testWidgets('the phone app opens on Pengbao sign-in', (tester) async {
    final signedOut = PengbaoService(client: MockClient((_) async => fail('no request before sign-in')));
    addTearDown(signedOut.close);
    await tester.pumpWidget(MaterialApp(home: PengbaoMobile(service: signedOut)));
    await tester.pumpAndSettle();
    expect(find.text('使用鹏宝账号登录'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(find.text('登录'), findsOneWidget);
    expect(find.textContaining('DeepSeek'), findsNothing);
    expect(find.textContaining('API Key'), findsNothing);
  });

  testWidgets('switching between the computer and cloud conversations starts each at its newest message', (tester) async {
    final cloudRaw = {
      'id': 'cloud-1',
      'user_id': 'owner',
      'title': 'Cloud long',
      'updated_at': 1,
      'chat': {
        'models': ['m'],
        'params': {},
        'history': {
          'messages': {
            for (var i = 0; i < 18; i++)
              'c$i': {
                'id': 'c$i',
                'role': i.isEven ? 'user' : 'assistant',
                if (i > 0) 'parentId': 'c${i - 1}',
                'content': i == 17 ? '[云端最新]\n\n${'云端最新内容。' * 12}' : '[云端-$i]\n\n${'云端历史内容。' * 12}',
                if (i.isOdd) 'done': true,
              },
          },
          'currentId': 'c17',
        },
      },
      'write_access': true,
    };
    await connect(
      'android',
      chatRows: [
        {'id': 'cloud-1', 'title': 'Cloud long'},
      ],
      cloudChat: cloudRaw,
    );
    desk.known = [const DesktopDevice(id: _uuid, name: 'Studio')];
    for (var i = 0; i < 18; i++) {
      desk.addText('[desk-$i]\n\n${'电脑历史内容。' * 12}');
    }
    await pumpMobile(tester, service);
    Future<void> pumpUntil(bool Function() ready) async {
      for (var i = 0; i < 400 && !ready(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(ready(), isTrue);
    }

    await pumpUntil(() => find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('remote-session-$_session')));
    await pumpUntil(() => find.textContaining('[desk-17]').evaluate().isNotEmpty);
    await pumpUntil(() => desk.pageRequests.where((row) => row.containsKey('beforeSeq')).length >= 2);
    await pumpUntil(() => find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.5));
    expect(
      tester.getRect(find.textContaining('[desk-17]')).bottom,
      lessThanOrEqualTo(tester.getRect(_messageList).bottom + 1),
    );

    // Leaving a scrolled remote conversation and opening a cloud one starts at the latest.
    await tester.drag(_messageList, const Offset(0, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(_messageScroll(tester).pixels, greaterThan(100));
    await openDevices(tester);
    await tapMobile(tester, find.text('使用本机'));
    await settle(tester);
    await drawer(tester);
    await pumpUntil(() => find.byKey(const ValueKey('cloud-session-cloud-1')).evaluate().isNotEmpty);
    await tapMobile(tester, find.byKey(const ValueKey('cloud-session-cloud-1')));
    await pumpUntil(() => find.textContaining('[云端最新]').evaluate().isNotEmpty);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.5));
    expect(find.textContaining('[云端-0]'), findsNothing);
    expect(
      tester.getRect(find.textContaining('[云端最新]')).bottom,
      lessThanOrEqualTo(tester.getRect(_messageList).bottom + 1),
    );

    // Coming back to the same remote session also lands at its newest message.
    await tester.drag(_messageList, const Offset(0, 250));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(_messageScroll(tester).pixels, greaterThan(100));
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('drawer-device-$_uuid')));
    await pumpUntil(() => find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    await drawer(tester);
    await pumpUntil(() => find.text('Phone task').evaluate().isNotEmpty);
    await tapMobile(tester, find.byKey(const ValueKey('remote-session-$_session')));
    await pumpUntil(() => find.textContaining('[desk-17]').evaluate().isNotEmpty);
    await pumpUntil(() => find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.5));
    expect(
      tester.getRect(find.textContaining('[desk-17]')).bottom,
      lessThanOrEqualTo(tester.getRect(_messageList).bottom + 1),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  });

  test('computer stream chunks coalesce into frame batches while keeping order', () async {
    await connect('android');
    final computer = PengbaoComputer(cloud);
    addTearDown(computer.dispose);
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);
    computer.open(_session);
    await _until(() => desk.opened.contains('session/follow'));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    var notified = 0;
    computer.addListener(() => notified++);
    final chunks = [for (var i = 0; i < 300; i++) '[$i]'];
    desk.emitStreamStart();
    for (final chunk in chunks) {
      desk.emitStreamText(chunk);
    }
    final expected = chunks.join();
    await _until(() => computer.partial == expected);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(notified, greaterThan(0));
    expect(notified, lessThan(60), reason: '$notified notifications for ${chunks.length} chunks');
    expect(computer.partial, expected);

    // The durable assistant event still clears the live tail in order.
    desk.addText('final');
    desk._item(desk._follow, desk._records.last);
    await _until(() => computer.messages.isNotEmpty && computer.messages.last['content'] == 'final');
    expect(computer.partial, isEmpty);
    expect(computer.messages.last, {'role': 'assistant', 'content': 'final'});
  });
}

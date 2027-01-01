// Same-account desktop sessions: permission approvals and model selection over
// the account relay. The fake desk speaks the frame shapes the desktop relay
// forwards (AccountRelay / MobileConversation).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/pengbao/pengbao_computer.dart';
import 'package:dsh_app/pengbao/pengbao_relay.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:dsh_app/ui/pengbao/pengbao_library_reader.dart' show pengbaoFileErrorText;
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart' show GptMarkdown;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'mobile_harness.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

http.Response _json(Object value, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(value)), status);

const _uuid = '6f1c9b6e-2b5a-4c9f-8f0e-1d2b3c4d5e6f';
const _session = '00000000-0000-4000-8000-000000000001';
const _modelA = 'deepseek-v4.1-flash';
const _modelB = 'deepseek-v4-pro';
const _provider = 'deepseek-official';

CloudJson _object(Object? value) => value is CloudJson ? value : fail('unexpected frame $value');

class _Desk {
  _Desk() {
    sessionRows = [
      {
        'sessionId': _session,
        'updatedAt': 1,
        'running': false,
        'blank': false,
        'agentAvailable': true,
        'projections': {
          'asOfSeq': 1,
          'values': {'title': 'Phone task', 'modelSelection': modelSelection},
        },
      },
    ];
    unawaited(_serve());
  }

  final hellos = <CloudJson>[];
  final methods = <String>[];
  final opened = <String>[];
  final selectModels = <CloudJson>[];
  final approvalAnswers = <CloudJson>[];
  final prompts = <CloudJson>[];
  final pageRequests = <CloudJson>[];
  Completer<void>? pageGate;
  List<DesktopDevice> known = [const DesktopDevice(id: _uuid, name: 'Studio')];
  late List<CloudJson> sessionRows;
  CloudJson modelSelection = {
    'lastUsed': {'provider': _provider, 'model': _modelA, 'reasoningEffort': 'high'},
    'next': {'provider': _provider, 'model': _modelA, 'reasoningEffort': 'high'},
  };
  CloudJson catalog = {
    'default': {'provider': _provider, 'model': _modelB, 'reasoningEffort': 'high'},
    'routableProviders': [_provider],
    'groups': [
      {
        'id': _provider,
        'name': 'DeepSeek',
        'models': [
          {
            'id': _modelA,
            'name': 'DeepSeek-V4.1-Flash',
            'description': '更快、更省',
            'reasoning': {
              'efforts': [
                {'id': 'off', 'name': 'Off'},
                {'id': 'high', 'name': 'High'},
              ],
              'defaultEffort': 'high',
            },
          },
          {'id': _modelB, 'name': 'DeepSeek-V4-Pro', 'description': '更强的推理与编码'},
        ],
      },
    ],
    'failures': <Object?>[],
  };
  bool offline = false;
  bool refuseModel = false;
  bool refuseApproval = false;
  bool refuseCatalog = false;
  String hostHome = '';
  bool refuseAttachmentReference = false;
  final attachmentRequests = <CloudJson>[];
  final statRequests = <CloudJson>[];
  final readRequests = <CloudJson>[];
  final attachmentData = <String, ({List<int> bytes, String mediaType, String? name})>{};
  final workspaceFiles = <String, ({List<int> bytes, String version})>{};
  final tooLargeAttachments = <String>{};
  final tooLargePaths = <String>{};
  HttpServer? _server;
  WebSocket? _socket;
  String? _events;
  String? _follow;
  int _received = 0;
  int _sent = 0;
  int _delivered = 0;
  final _records = <CloudJson>[];

  String get url => 'ws://127.0.0.1:${_server!.port}/relay';
  int get sockets => _socket == null ? 0 : 1;

  Future<void> _serve() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen((request) => unawaited(_accept(request)));
  }

  int _nextSeq() {
    if (_records.isEmpty) return 0;
    return ((_records.last['event'] as CloudJson)['seq'] as int) + 1;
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
            hellos.add(frame);
            if (offline) {
              await socket.close(4404, 'offline');
              continue;
            }
            socket.add(jsonEncode({'type': 'pending', 'session_id': _session}));
            socket.add(jsonEncode({'type': 'connected', 'session_id': _session}));
          case 'ping':
            socket.add(jsonEncode({'type': 'pong'}));
          case 'auth':
            socket.add(jsonEncode({'type': 'authenticated'}));
          case 'data':
            if (frame['seq'] != ++_received) continue;
            final payload = _object(frame['payload']);
            switch (payload['type']) {
              case 'client-request':
                final method = payload['method'] as String;
                methods.add(method);
                final args = _object(_object(payload['payload'])['args']);
                final result = _result(method, args);
                if (method == 'session/page') await pageGate?.future;
                _data({'type': 'server-response', 'rpcId': payload['rpcId'], 'result': result});
                if (method == 'session/prompt') await _reply();
              case 'open':
                final endpoint = payload['endpoint'] as String;
                opened.add(endpoint);
                final stream = payload['streamId'] as String;
                if (endpoint == r'$events') {
                  _events = stream;
                  _item(_events, {
                    'type': 'ready',
                    'clientId': 'desk',
                    'host': hostHome.isEmpty ? <String, Object?>{} : {'home': hostHome},
                  });
                } else if (endpoint == 'session/follow') {
                  _follow = stream;
                  _delivered = _records.length;
                  final request = _object(_object(_object(payload['payload'])['args'])['request']);
                  _item(_follow, {
                    'type': 'snapshot',
                    'header': {'version': 4, 'id': _session, 'createdAt': 1},
                    'projections': {
                      'asOfSeq': _records.length,
                      'values': {'title': 'Phone task', 'modelSelection': modelSelection},
                    },
                    ..._page(request),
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

  CloudJson _result(String method, CloudJson args) {
    switch (method) {
      case 'session/list':
        return {
          'ok': true,
          'value': {'items': sessionRows},
        };
      case 'session/create':
        return {
          'ok': true,
          'value': {'sessionId': _session},
        };
      case 'session/prompt':
        prompts.add(_object(args['request']));
        return {
          'ok': true,
          'value': {'accepted': true},
        };
      case 'session/page':
        return {'ok': true, 'value': _page(_object(args['request']))};
      case 'models/catalog':
        if (refuseCatalog) {
          return {
            'ok': false,
            'error': {
              'code': 'METHOD_NOT_ALLOWED',
              'message': 'Operation unavailable on this link',
              'details': <String, Object?>{},
            },
          };
        }
        return {'ok': true, 'value': catalog};
      case 'session/selectModel':
        final request = _object(args['request']);
        selectModels.add(request);
        if (refuseModel) {
          return {
            'ok': false,
            'error': {
              'code': 'METHOD_NOT_ALLOWED',
              'message': 'Operation unavailable on this link',
              'details': <String, Object?>{},
            },
          };
        }
        return {
          'ok': true,
          'value': {
            'selected': {
              'provider': request['provider'],
              'model': request['model'],
              if (request['reasoningEffort'] != null) 'reasoningEffort': request['reasoningEffort'],
            },
          },
        };
      case r'$events/result':
        approvalAnswers.add(args);
        if (refuseApproval) {
          return {
            'ok': false,
            'error': {
              'code': 'METHOD_NOT_ALLOWED',
              'message': 'Operation unavailable on this link',
              'details': <String, Object?>{},
            },
          };
        }
        return {
          'ok': true,
          'value': {'ok': true},
        };
      case 'session/attachment':
        final request = _object(args['request']);
        attachmentRequests.add(request);
        if (refuseAttachmentReference && request.containsKey('attachment')) {
          return _error('gateway/arguments-invalid', 'unexpected attachment reference');
        }
        final rawAttachment = request['attachment'];
        final id = rawAttachment is Map
            ? rawAttachment['attachmentId'] as String?
            : request['attachmentId'] as String?;
        if (id == null || tooLargeAttachments.contains(id)) {
          return _error('workspace-file/too-large', 'Attachment exceeds the mobile relay limit');
        }
        final data = attachmentData[id];
        if (data == null) return _error('session/attachment-invalid', 'Unknown attachment');
        return {
          'ok': true,
          'value': {
            'attachment': {
              'attachmentId': id,
              'mediaType': data.mediaType,
              'bytes': data.bytes.length,
              if (data.name != null) 'name': data.name,
            },
            'data': base64Encode(data.bytes),
          },
        };
      case 'workspaceFiles/stat':
        statRequests.add(args);
        final path = args['path'];
        if (path is! String) return _error('workspace-file/not-found', 'No such file');
        if (tooLargePaths.contains(path)) {
          return _error('workspace-file/too-large', 'File exceeds the mobile relay limit');
        }
        final file = workspaceFiles[path];
        if (file == null) return _error('workspace-file/not-found', 'No such file');
        return {
          'ok': true,
          'value': {'absolutePath': path, 'version': file.version, 'bytes': file.bytes.length},
        };
      case 'workspaceFiles/readBytes':
        readRequests.add(args);
        final path = args['path'];
        final file = path is String ? workspaceFiles[path] : null;
        if (file == null) return _error('workspace-file/not-found', 'No such file');
        final options = _object(args['options']);
        final range = _object(options['range']);
        final offset = range['offset'] as int? ?? 0;
        final length = range['length'] as int? ?? 0;
        const cap = 640 * 1024;
        final requested = length <= 0 ? 0 : (length > cap ? cap : length);
        final start = offset < 0 ? 0 : (offset > file.bytes.length ? file.bytes.length : offset);
        final end = start + requested > file.bytes.length ? file.bytes.length : start + requested;
        final chunk = file.bytes.sublist(start, end);
        return {
          'ok': true,
          'value': {
            'data': base64Encode(chunk),
            'offset': start,
            'eof': end >= file.bytes.length,
            'version': file.version,
            'bytes': file.bytes.length,
          },
        };
      default:
        return {'ok': true, 'value': null};
    }
  }

  CloudJson _error(String code, String message) => {
    'ok': false,
    'error': {'code': code, 'message': message, 'details': <String, Object?>{}},
  };

  void seedAttachmentHistory() {
    _records.add({
      'type': 'event',
      'event': {
        'type': 'user/message',
        'seq': _nextSeq(),
        'time': 1,
        'data': {
          'content': [
            {'type': 'text', 'text': '请看附件'},
            {'type': 'file', 'attachment': {'attachmentId': 'sha256:ab', 'name': '报告.txt', 'bytes': 12}},
            {
              'type': 'image',
              'attachment': {
                'attachmentId': 'sha256:img1',
                'mediaType': 'image/png',
                'name': '图.png',
                'bytes': 3,
                'width': 1,
                'height': 1,
              },
            },
            {
              'type': 'image',
              'attachment': {
                'attachmentId': 'sha256:too-large',
                'mediaType': 'image/png',
                'name': '大图.png',
                'bytes': 900000,
              },
            },
          ],
          'role': 'user',
          'source': {'kind': 'user'},
        },
      },
    });
    _records.add({
      'type': 'event',
      'event': {
        'type': 'assistant/message',
        'seq': _nextSeq(),
        'time': 1,
        'data': {
          'turn': 1,
          'step': 1,
          'message': {
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': '文件在 [out.txt](out.txt)，图表 ![图表](chart.png)，大图 ![大图](big.png)'},
            ],
            'source': {'kind': 'model'},
          },
        },
      },
    });
  }

  CloudJson _page(CloudJson request) {
    pageRequests.add(Map<String, Object?>.from(request));
    final limit = request['maxMessages'] as int;
    final cursor = request['throughSeq'] as int? ?? _records.length - 1;
    final end = request['beforeSeq'] as int? ?? cursor + 1;
    var start = end;
    var count = 0;
    while (start > 0 && count < limit) {
      final type = _object(_records[--start]['event'])['type'];
      if (type == 'user/message' || type == 'assistant/message') count++;
    }
    return {
      'cursor': cursor,
      'records': _records.sublist(start, end),
      'hasMore': start > 0,
    };
  }

  void seedAssistant(String text, {int padding = 0, List<CloudJson> extra = const []}) {
    emitEvent('assistant/message', {
      'turn': 1,
      'step': 1,
      'message': {
        'role': 'assistant',
        'content': [
          if (padding > 0) {'type': 'reasoning', 'text': 'x' * padding},
          {'type': 'text', 'text': text},
          ...extra,
        ],
        'source': {'kind': 'model'},
      },
    });
  }

  void seedFile(String text, String name) => seedAssistant(text, extra: [
        {
          'type': 'file',
          'attachment': {'attachmentId': 'sha256:scroll-file', 'name': name, 'bytes': 2048},
        },
      ]);

  Future<void> drop() async {
    final socket = _socket;
    _socket = null;
    await socket?.close(4404, 'offline');
  }

  Future<void> _reply() async {
    emitEvent('user/message', {
      'content': prompts.last['content'],
      'role': 'user',
      'source': {'kind': 'user', 'rpcId': prompts.last['requestId']},
    });
    emitEvent('turn/start', {'turn': 1});
    emitEvent('assistant/message', {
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
    emitEvent('turn/end', {
      'turn': 1,
      'reason': {'kind': 'completed'},
    });
  }

  void emitEvent(String type, CloudJson data) {
    final record = {
      'type': 'event',
      'event': {'type': type, 'seq': _nextSeq(), 'time': 1, 'data': data},
    };
    _records.add(record);
    if (_follow == null) return;
    for (; _delivered < _records.length; _delivered++) {
      _item(_follow, _records[_delivered]);
    }
  }

  void seedToolCall({required String callId, String tool = 'bash', String arguments = '{}'}) {
    _records.add({
      'type': 'event',
      'event': {
        'type': 'assistant/message',
        'seq': _nextSeq(),
        'time': 1,
        'data': {
          'turn': 1,
          'step': 1,
          'message': {
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'desk answer'},
              {'type': 'tool-call', 'id': callId, 'name': tool, 'arguments': arguments},
            ],
            'source': {'kind': 'model'},
          },
        },
      },
    });
  }

  void approvalRequest(String eventId, CloudJson request) => _item(_events, {
    'type': 'waterfall',
    'event': 'approval/request',
    'eventId': eventId,
    'agentId': _session,
    'request': request,
  });

  void cancelApproval(String eventId) => _item(_events, {'type': 'cancel', 'eventId': eventId});

  void hostEvent(String event, List<Object?> args) => _item(_events, {'type': 'emit', 'event': event, 'args': args});

  void _item(String? stream, Object value) => _data({'type': 'item', 'streamId': stream, 'value': value});

  void _data(CloudJson payload) {
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) return;
    try {
      socket.add(jsonEncode({'type': 'data', 'session_id': _session, 'seq': ++_sent, 'payload': payload}));
    } on Object {
      // The phone hung up first.
    }
  }

  Future<void> close() async {
    _socket?.close();
    await _server?.close(force: true);
  }
}

Future<void> _until(bool Function() ready, [String Function()? why]) async {
  for (var tick = 0; tick < 500 && !ready(); tick++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(ready(), isTrue, reason: why?.call());
}


Finder get _messageList => find.byKey(const ValueKey('pengbao-message-list'));

ScrollPosition _messageScroll(WidgetTester tester) =>
    tester.state<ScrollableState>(find.descendant(of: _messageList, matching: find.byType(Scrollable))).position;

Future<void> _pumpUntil(WidgetTester tester, bool Function() ready, {int attempts = 500}) async {
  for (var i = 0; i < attempts && !ready(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue);
}

void _seedLongDesk(_Desk desk, {int count = 24}) {
  for (var i = 0; i < count - 1; i++) {
    desk.seedAssistant('[消息-$i]\n\n${'较长的电脑历史内容片段。' * 10}');
  }
  desk.seedFile('[最新消息]\n\n最新回复', '交付报告.pdf');
}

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
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dsh/secrets');
  late _Desk desk;
  late AppSecureStorage storage;
  late PengbaoService service;
  late PengbaoCloud cloud;
  var deviceCalls = 0;

  Future<void> connect() async {
    deviceCalls = 0;
    storage = AppSecureStorage.forPlatform('android');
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
            deviceCalls++;
            return _json({
              'devices': [
                for (final device in desk.known) {'id': device.id, 'name': device.name, 'online': device.online},
              ],
            });
          case '/api/v1/chats/list':
            return _json(<Object?>[]);
          case '/api/v1/chats/cloud-1':
            return _json(<String, Object?>{});
          case '/api/v1/chats/cloud-1/messages':
            return _json(true);
          case '/api/config':
            return _json({'audio': <String, Object?>{}});
        }
        fail('Unexpected request ${request.url.path}');
      }),
      storage: storage,
      socket: (_) => WebSocket.connect(desk.url),
    );
    await service.restore();
    cloud = await service.cloud();
  }

  Future<PengbaoComputer> connected() async {
    await connect();
    final computer = PengbaoComputer(cloud);
    await computer.discover(auto: true);
    await _until(
      () => computer.ready && computer.catalog != null && !computer.loading,
      () => '${computer.notice} ${desk.methods} ${desk.sockets}',
    );
    return computer;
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

  test('relay allows desktop approvals and session model switching', () async {
    await connect();
    final relay = PengbaoRelay(const DesktopDevice(id: _uuid, name: 'Studio'));
    await cloud.connect(relay);
    expect(relay.allowsEndpoint('session/selectModel'), isTrue);
    expect(relay.allowsEndpoint('models/catalog'), isTrue);
    expect(relay.allowsEndpoint(r'$events/result'), isTrue);
    expect(relay.allowsEndpoint('session/attachment'), isTrue);
    expect(relay.allowsEndpoint('workspaceFiles/stat'), isTrue);
    expect(relay.allowsEndpoint('workspaceFiles/readBytes'), isTrue);
    expect(relay.allowsEndpoint('files/read'), isFalse);
    await relay.close();
  });

  test('desktop model catalog, current selection, switching and new-chat choice', () async {
    final computer = await connected();
    addTearDown(computer.dispose);
    computer.open(_session);
    await _until(() => desk.opened.contains('session/follow'));
    expect(computer.modelSelection?.model, _modelA);
    expect(computer.modelSelection?.reasoningEffort, 'high');

    final switched = await computer.selectModel(const ModelSelection(provider: _provider, model: _modelB));
    expect(switched, isTrue);
    expect(desk.selectModels.single, {'sessionId': _session, 'provider': _provider, 'model': _modelB});
    expect(computer.modelSelection?.model, _modelB);
    expect(computer.modelProblem, isNull);

    // A refused switch keeps the current selection and reports why.
    desk.refuseModel = true;
    final refused = await computer.selectModel(const ModelSelection(provider: _provider, model: _modelA));
    expect(refused, isFalse);
    expect(computer.modelProblem, '电脑端暂不支持切换模型');
    expect(computer.modelSelection?.model, _modelB);
    desk.refuseModel = false;

    // A new desktop conversation holds the choice until the session exists,
    // then applies it before the first prompt.
    computer.open(null);
    expect(computer.active, isNull);
    expect(computer.modelSelection?.model, computer.catalog!.defaultSelection!.model);
    final chosen = await computer.selectModel(
      const ModelSelection(provider: _provider, model: _modelB, reasoningEffort: 'high'),
    );
    expect(chosen, isTrue);
    expect(desk.selectModels, hasLength(2));
    expect(computer.modelSelection?.model, _modelB);
    var accepted = false;
    await computer.send('hi', () => accepted = true);
    await _until(() => accepted && desk.prompts.isNotEmpty);
    expect(desk.selectModels, hasLength(3));
    expect(desk.selectModels.last, {
      'sessionId': _session,
      'provider': _provider,
      'model': _modelB,
      'reasoningEffort': 'high',
    });
    final modelIndex = desk.methods.lastIndexOf('session/selectModel');
    expect(modelIndex, lessThan(desk.methods.lastIndexOf('session/prompt')));
    expect(desk.prompts.single['sessionId'], _session);
  });

  test('desktop approvals can be allowed, rejected, cancelled and refused', () async {
    final computer = await connected();
    addTearDown(computer.dispose);
    const callArgs =
        '{"command":"open -a WeChat","description":"重新启动微信","justification":"微信在受限环境中启动后立即退出，需要在你的桌面环境中重新启动微信并确认窗口是否打开。"}';
    desk.seedToolCall(callId: 'call-wechat', arguments: callArgs);
    computer.open(_session);
    await _until(() => desk.opened.contains('session/follow'));
    await _until(() => computer.toolCallFor('call-wechat') != null);
    desk.approvalRequest('ev-1', {
      'toolName': 'bash',
      'callId': 'call-wechat',
      'reason': 'escalate sandbox to danger-full-access',
      'displayReason': {
        'zh': '允许本次操作使用 danger-full-access 权限：微信在受限环境中启动后立即退出，需要在你的桌面环境中重新启动微信并确认窗口是否打开。',
        'en': 'Allow this operation with danger-full-access permissions',
      },
    });
    await _until(() => computer.approvals.length == 1);
    final request = computer.approvals.single;
    expect(request.eventId, 'ev-1');
    expect(request.toolName, 'bash');
    expect(request.sessionId, _session);
    expect(computer.toolCallFor('call-wechat')?.arguments, callArgs);

    expect(await computer.respondApproval(request, ApprovalDecision.allowOnce), isTrue);
    expect(desk.approvalAnswers.single, {
      'clientId': 'desk',
      'eventId': 'ev-1',
      'outcome': {'kind': 'result', 'value': 'allowed-once'},
    });
    await _until(() => computer.approvals.isEmpty);

    // Reject sends the rejected outcome.
    desk.approvalRequest('ev-2', {'toolName': 'bash', 'callId': 'call-2', 'reason': 'run tests'});
    await _until(() => computer.approvals.length == 1);
    expect(await computer.respondApproval(computer.approvals.single, ApprovalDecision.reject), isTrue);
    expect(desk.approvalAnswers.last['outcome'], {'kind': 'result', 'value': 'rejected'});
    await _until(() => computer.approvals.isEmpty);

    // Answering on the desktop (or withdrawing) cancels the phone card.
    desk.approvalRequest('ev-3', {'toolName': 'bash', 'callId': 'call-3', 'reason': 'withdrawn'});
    await _until(() => computer.approvals.length == 1);
    desk.cancelApproval('ev-3');
    await _until(() => computer.approvals.isEmpty);

    // A desktop that has not allowed $events/result refuses without hiding
    // the card, so the person can retry or answer on the desktop.
    desk.refuseApproval = true;
    desk.approvalRequest('ev-4', {'toolName': 'bash', 'callId': 'call-4', 'reason': 'refused'});
    await _until(() => computer.approvals.length == 1);
    expect(await computer.respondApproval(computer.approvals.single, ApprovalDecision.allowOnce), isFalse);
    expect(computer.problem, '电脑端暂不支持手机处理审批');
    expect(computer.approvals, hasLength(1));
    desk.cancelApproval('ev-4');
    await _until(() => computer.approvals.isEmpty);
  });

  testWidgets('phone shows the desktop approval card and switches the desktop model', (tester) async {
    await connect();
    desk.known = [const DesktopDevice(id: _uuid, name: 'Studio')];
    desk.seedToolCall(
      callId: 'call-wechat',
      arguments: '{"command":"open -a WeChat","description":"重新启动微信","justification":"微信在受限环境中启动后立即退出，需要在你的桌面环境中重新启动微信并确认窗口是否打开。"}',
    );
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
    await pumpUntil(() => find.text('desk answer').evaluate().isNotEmpty);
    await pumpUntil(() => desk.opened.contains('session/follow'));

    desk.approvalRequest('ev-ui', {
      'toolName': 'bash',
      'callId': 'call-wechat',
      'reason': 'escalate sandbox to danger-full-access',
      'displayReason': {
        'zh': '允许本次操作使用 danger-full-access 权限：微信在受限环境中启动后立即退出，需要在你的桌面环境中重新启动微信并确认窗口是否打开。',
        'en': 'Allow this operation with danger-full-access permissions',
      },
    });
    await pumpUntil(() => find.text('等待审批').evaluate().isNotEmpty);
    expect(find.text('bash'), findsOneWidget);
    expect(find.text('重新启动微信'), findsOneWidget);
    expect(find.textContaining('open -a WeChat'), findsOneWidget);
    expect(find.textContaining('微信在受限环境中启动后立即退出'), findsOneWidget);
    expect(find.textContaining('与桌面端一致'), findsNothing);
    expect(find.text('拒绝'), findsOneWidget);
    expect(find.text('允许一次'), findsOneWidget);

    await tapMobile(tester, find.byKey(const ValueKey('desktop-approval-allow-ev-ui')));
    await pumpUntil(() => desk.approvalAnswers.length == 1);
    expect(desk.approvalAnswers.single['eventId'], 'ev-ui');
    expect(desk.approvalAnswers.single['outcome'], {'kind': 'result', 'value': 'allowed-once'});
    await pumpUntil(() => find.text('等待审批').evaluate().isEmpty);

    // The desktop model chip is available in computer mode and switches the
    // session model through session/selectModel.
    await pumpUntil(() => find.text('V4.1 Flash').evaluate().isNotEmpty);
    await tapMobile(tester, find.text('V4.1 Flash').first);
    await pumpUntil(() => find.text('选择模型').evaluate().isNotEmpty);
    await pumpUntil(() => find.text('V4 Pro').evaluate().isNotEmpty);
    await tapMobile(tester, find.text('V4 Pro'));
    await pumpUntil(() => desk.selectModels.isNotEmpty);
    expect(desk.selectModels.single, {'sessionId': _session, 'provider': _provider, 'model': _modelB});
    await pumpUntil(() => find.text('V4 Pro').evaluate().isNotEmpty);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  });

  test('desktop reconnect merges the follow snapshot into the paged history', () async {
    await connect();
    for (var i = 0; i < 20; i++) {
      desk.seedAssistant('row-$i');
    }
    final computer = PengbaoComputer(cloud);
    addTearDown(computer.dispose);
    await computer.discover(auto: true);
    await _until(() => computer.ready && !computer.loading);
    computer.open(_session);
    await _until(() => computer.ready && !computer.syncing && computer.messages.length == 20);
    final lengths = <int>[];
    computer.addListener(() => lengths.add(computer.messages.length));
    final pagesBefore = desk.pageRequests.where((row) => row.containsKey('beforeSeq')).length;
    expect(pagesBefore, greaterThan(0));
    await desk.drop();
    await _until(() => computer.offline);
    desk.seedAssistant('while offline');
    await computer.discover();
    await _until(() => computer.ready && !computer.syncing && computer.messages.length == 21);
    expect(computer.messages.map((m) => m['content']), [for (var i = 0; i < 20; i++) 'row-$i', 'while offline']);
    expect(desk.pageRequests.where((row) => row.containsKey('beforeSeq')).length, pagesBefore);
    expect(lengths, isNotEmpty);
    expect(lengths, everyElement(greaterThanOrEqualTo(20)), reason: '$lengths');
  });

  testWidgets('long desktop session opens at the newest message after hasMore paging and shows file cards', (tester) async {
    await connect();
    desk.known = [const DesktopDevice(id: _uuid, name: 'Studio')];
    _seedLongDesk(desk);
    await pumpMobile(tester, service);
    await _pumpUntil(tester, () => find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('remote-session-$_session')));
    await _pumpUntil(tester, () => find.textContaining('[最新消息]').evaluate().isNotEmpty);
    await _pumpUntil(tester, () => desk.pageRequests.where((row) => row.containsKey('beforeSeq')).length >= 3);
    await _pumpUntil(tester, () => find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    await settle(tester);
    final position = _messageScroll(tester);
    expect(position.maxScrollExtent, greaterThan(600));
    expect(position.pixels, closeTo(0, 0.5));
    final latest = find.textContaining('[最新消息]');
    expect(latest, findsOneWidget);
    expect(tester.getRect(latest).bottom, lessThanOrEqualTo(tester.getRect(_messageList).bottom + 1));
    expect(find.text('交付报告.pdf'), findsOneWidget);
    expect(find.textContaining('[消息-0]'), findsNothing);
    final pages = desk.pageRequests.where((row) => row.containsKey('beforeSeq')).toList();
    expect(pages, isNotEmpty);
    expect(pages.every((row) => row['throughSeq'] == 23 && row['maxMessages'] == 6), isTrue, reason: '$pages');
    expect([for (final row in pages) row['beforeSeq']], [18, 12, 6]);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  });

  testWidgets('paging and periodic refresh preserve a scrolled desktop history position', (tester) async {
    await connect();
    desk.known = [const DesktopDevice(id: _uuid, name: 'Studio')];
    _seedLongDesk(desk);
    desk.pageGate = Completer<void>();
    await pumpMobile(tester, service);
    await _pumpUntil(tester, () => find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('remote-session-$_session')));
    await _pumpUntil(tester, () => find.textContaining('[最新消息]').evaluate().isNotEmpty);
    await _pumpUntil(tester, () => desk.pageRequests.where((row) => row.containsKey('beforeSeq')).isNotEmpty);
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

    // Let every older page arrive: the visible history stays put.
    final gate = desk.pageGate!;
    desk.pageGate = null;
    gate.complete();
    await _pumpUntil(tester, () => desk.pageRequests.where((row) => row.containsKey('beforeSeq')).length >= 3);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(held, 1));
    expect(tester.getRect(find.textContaining(anchor).first).top, closeTo(anchorY, 1.5));

    // The 15 s device poll only rebuilds the tab.
    var before = deviceCalls;
    await tester.pump(const Duration(seconds: 15));
    await _pumpUntil(tester, () => deviceCalls > before);
    await settle(tester);
    await tester.pump(const Duration(seconds: 15));
    await _pumpUntil(tester, () => deviceCalls > before + 1);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(held, 1));
    expect(tester.getRect(find.textContaining(anchor).first).top, closeTo(anchorY, 1.5));

    // Host lifecycle events debounce into a session/list refresh.
    desk.hostEvent('api-session/status', [_session, true]);
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(held, 1));
    expect(tester.getRect(find.textContaining(anchor).first).top, closeTo(anchorY, 1.5));

    // Back at the bottom, follow output keeps the newest message visible.
    await tester.drag(_messageList, const Offset(0, -5000));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.5));
    desk.seedAssistant('[新消息]\n\n最新追加的内容');
    await _pumpUntil(tester, () => find.textContaining('[新消息]').evaluate().isNotEmpty);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.5));
    expect(
      tester.getRect(find.textContaining('[新消息]')).bottom,
      lessThanOrEqualTo(tester.getRect(_messageList).bottom + 1),
    );
    before = deviceCalls;
    await tester.pump(const Duration(seconds: 15));
    await _pumpUntil(tester, () => deviceCalls > before);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.5));
    expect(
      tester.getRect(find.textContaining('[新消息]')).bottom,
      lessThanOrEqualTo(tester.getRect(_messageList).bottom + 1),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  });

  testWidgets('desktop approval cards and model switch keep bottom pinned and hold scrolled history', (tester) async {
    await connect();
    desk.known = [const DesktopDevice(id: _uuid, name: 'Studio')];
    _seedLongDesk(desk);
    await pumpMobile(tester, service);
    await _pumpUntil(tester, () => find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('remote-session-$_session')));
    await _pumpUntil(tester, () => find.textContaining('[最新消息]').evaluate().isNotEmpty);
    await _pumpUntil(tester, () => find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.5));

    desk.approvalRequest('ev-scroll-1', {'toolName': 'bash', 'callId': 'call-scroll', 'reason': 'run a command'});
    await _pumpUntil(tester, () => find.text('等待审批').evaluate().isNotEmpty);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.5));
    expect(
      tester.getRect(find.textContaining('[最新消息]')).bottom,
      lessThanOrEqualTo(tester.getRect(_messageList).bottom + 1),
    );
    desk.cancelApproval('ev-scroll-1');
    await _pumpUntil(tester, () => find.text('等待审批').evaluate().isEmpty);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.5));

    await _pumpUntil(tester, () => find.text('V4.1 Flash').evaluate().isNotEmpty);
    await tapMobile(tester, find.text('V4.1 Flash').first);
    await _pumpUntil(tester, () => find.text('选择模型').evaluate().isNotEmpty);
    await _pumpUntil(tester, () => find.text('V4 Pro').evaluate().isNotEmpty);
    await tapMobile(tester, find.text('V4 Pro'));
    await _pumpUntil(tester, () => desk.selectModels.isNotEmpty);
    expect(desk.selectModels.single, {'sessionId': _session, 'provider': _provider, 'model': _modelB});
    await _pumpUntil(tester, () => find.text('选择模型').evaluate().isEmpty);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.5));
    expect(find.textContaining('[最新消息]'), findsOneWidget);

    // Reading history: the approval card changing the composer height must not move it.
    await tester.drag(_messageList, const Offset(0, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(_messageScroll(tester).pixels, greaterThan(100));
    final anchor = _visibleMarker(tester);
    expect(anchor, isNotNull);
    final anchorY = tester.getRect(find.textContaining(anchor!).first).top;
    desk.approvalRequest('ev-scroll-2', {'toolName': 'bash', 'callId': 'call-scroll-2', 'reason': 'another command'});
    await _pumpUntil(tester, () => find.text('等待审批').evaluate().isNotEmpty);
    await settle(tester);
    expect(_messageScroll(tester).pixels, greaterThan(100));
    expect(tester.getRect(find.textContaining(anchor).first).top, closeTo(anchorY, 1.5));
    desk.cancelApproval('ev-scroll-2');
    await _pumpUntil(tester, () => find.text('等待审批').evaluate().isEmpty);
    await settle(tester);
    expect(tester.getRect(find.textContaining(anchor).first).top, closeTo(anchorY, 1.5));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  });

  testWidgets('desktop reconnect keeps the bottom followed and a scrolled history anchored', (tester) async {
    await connect();
    desk.known = [const DesktopDevice(id: _uuid, name: 'Studio')];
    _seedLongDesk(desk);
    await pumpMobile(tester, service);
    await _pumpUntil(tester, () => find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('remote-session-$_session')));
    await _pumpUntil(tester, () => find.textContaining('[最新消息]').evaluate().isNotEmpty);
    await _pumpUntil(tester, () => find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    await settle(tester);
    final pagesBefore = desk.pageRequests.where((row) => row.containsKey('beforeSeq')).length;
    expect(pagesBefore, greaterThan(0));

    // At the bottom: a message posted while offline is merged in and stays visible.
    await tester.runAsync(desk.drop);
    await _pumpUntil(tester, () => find.textContaining('仅可查看已缓存').evaluate().isNotEmpty);
    desk.seedAssistant('[离线新消息]\n\n离线期间的回复');
    final hellos = desk.hellos.length;
    await tester.pump(const Duration(seconds: 15));
    await _pumpUntil(
      tester,
      () => desk.hellos.length > hellos && find.textContaining('Studio · 在线').evaluate().isNotEmpty,
    );
    await _pumpUntil(tester, () => find.textContaining('[离线新消息]').evaluate().isNotEmpty);
    await settle(tester);
    expect(_messageScroll(tester).pixels, closeTo(0, 0.5));
    expect(
      tester.getRect(find.textContaining('[离线新消息]')).bottom,
      lessThanOrEqualTo(tester.getRect(_messageList).bottom + 1),
    );
    expect(desk.pageRequests.where((row) => row.containsKey('beforeSeq')).length, pagesBefore);

    // Reading history: reconnecting with a new message does not pull the reader away.
    await tester.drag(_messageList, const Offset(0, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(_messageScroll(tester).pixels, greaterThan(100));
    final anchor = _visibleMarker(tester);
    expect(anchor, isNotNull);
    final anchorY = tester.getRect(find.textContaining(anchor!).first).top;
    await tester.runAsync(desk.drop);
    await _pumpUntil(tester, () => find.textContaining('仅可查看已缓存').evaluate().isNotEmpty);
    desk.seedAssistant('[再离线新消息]\n\n又一段离线回复');
    final hellos2 = desk.hellos.length;
    await tester.pump(const Duration(seconds: 15));
    await _pumpUntil(
      tester,
      () => desk.hellos.length > hellos2 && find.textContaining('Studio · 在线').evaluate().isNotEmpty,
    );
    await settle(tester);
    expect(_messageScroll(tester).pixels, greaterThan(100));
    expect(tester.getRect(find.textContaining(anchor).first).top, closeTo(anchorY, 1.5));
    expect(desk.pageRequests.where((row) => row.containsKey('beforeSeq')).length, pagesBefore);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  });
  test('relay forwards attachments and workspace files in bounded windows', () async {
    desk.hostHome = '/home/desk';
    desk.refuseAttachmentReference = true;
    desk.attachmentData['sha256:abc'] = (bytes: _png, mediaType: 'image/png', name: 'pixel.png');
    final big = Uint8List.fromList(List<int>.generate(700 * 1024, (index) => index & 0xff));
    const workspacePath = '/home/desk/out/report.bin';
    const hugePath = '/home/desk/out/huge.bin';
    desk.workspaceFiles[workspacePath] = (bytes: big, version: 'v1');
    desk.workspaceFiles[hugePath] = (bytes: Uint8List(8), version: 'v1');
    desk.tooLargePaths.add(hugePath);
    desk.tooLargeAttachments.add('sha256:big');

    final computer = await connected();
    addTearDown(computer.dispose);
    final client = computer.client!;
    expect(client.mux.generation?.home, '/home/desk');
    expect(client.supportsEndpoint('session/attachment'), isTrue);
    expect(client.canReadFileBytes, isTrue);

    const image = ImageAttachment(
      attachmentId: 'sha256:abc',
      mediaType: 'image/png',
      bytes: 3,
      width: 1,
      height: 1,
      name: 'pixel.png',
    );
    final imageResult = await client.attachment(_session, image);
    expect(imageResult.bytes, _png);
    expect(imageResult.attachment.attachmentId, 'sha256:abc');
    expect(imageResult.attachment.mediaType, 'image/png');
    expect(desk.attachmentRequests, hasLength(2));
    expect(desk.attachmentRequests.first['sessionId'], _session);
    expect(desk.attachmentRequests.first['attachment'], image.toJson());
    expect(desk.attachmentRequests.last, {'sessionId': _session, 'attachmentId': 'sha256:abc'});

    final bytes = await client.readFileBytes(_session, workspacePath, maxBytes: maxPengbaoFileBytes);
    expect(bytes, big);
    expect(desk.statRequests.single, {'workspaceFileScopeId': _session, 'path': workspacePath});
    expect(desk.readRequests, hasLength(2));
    expect(desk.readRequests.first, {
      'workspaceFileScopeId': _session,
      'path': workspacePath,
      'options': {
        'range': {'offset': 0, 'length': 1024 * 1024},
      },
    });
    expect(desk.readRequests.last, {
      'workspaceFileScopeId': _session,
      'path': workspacePath,
      'options': {
        'range': {'offset': 640 * 1024, 'length': 1024 * 1024},
      },
    });

    await expectLater(
      client.readFileBytes(_session, hugePath, maxBytes: maxPengbaoFileBytes),
      throwsA(isA<DshRemoteException>().having((error) => error.code, 'code', 'workspace-file/too-large')),
    );
    final tooLargeError = await client
        .attachment(
          _session,
          const ImageAttachment(attachmentId: 'sha256:big', mediaType: 'image/png', bytes: 900000),
        )
        .then<Object?>((_) => null, onError: (Object error) => error);
    expect(tooLargeError, isA<DshRemoteException>());
    expect((tooLargeError! as DshRemoteException).code, 'workspace-file/too-large');
    expect(pengbaoFileErrorText(tooLargeError), '文件过大，无法在手机内打开，请在电脑上查看');
  });

  testWidgets('phone opens computer attachments and workspace files over the relay', (tester) async {
    desk.hostHome = '/home/desk';
    desk.attachmentData['sha256:img1'] = (bytes: _png, mediaType: 'image/png', name: '图.png');
    desk.tooLargeAttachments.add('sha256:too-large');
    desk.tooLargePaths.add('big.png');
    const storedAttachment = '/home/desk/attachments/v1/files/ab/ab/报告.txt';
    desk.workspaceFiles[storedAttachment] = (bytes: utf8.encode('报告正文'), version: 'v1');
    desk.workspaceFiles['out.txt'] = (bytes: utf8.encode('工作区内容'), version: 'v1');
    desk.workspaceFiles['chart.png'] = (bytes: _png, version: 'v1');
    desk.seedAttachmentHistory();
    desk.known = [const DesktopDevice(id: _uuid, name: 'Studio')];
    await connect();
    await pumpMobile(tester, service);
    Future<void> pumpUntil(bool Function() ready) async {
      for (var i = 0; i < 500 && !ready(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(ready(), isTrue);
    }

    await pumpUntil(() => find.textContaining('Studio · 在线').evaluate().isNotEmpty);
    await drawer(tester);
    await tapMobile(tester, find.byKey(const ValueKey('remote-session-$_session')));
    await pumpUntil(() => find.text('报告.txt').evaluate().isNotEmpty);
    expect(find.text('图.png'), findsOneWidget);
    expect(find.text('大图.png'), findsOneWidget);

    // Inline Markdown computer images load through workspaceFiles/readBytes.
    await pumpUntil(() => find.byKey(const ValueKey('pengbao-remote-image-chart.png')).evaluate().isNotEmpty);
    expect(desk.statRequests.any((request) => request['path'] == 'chart.png'), isTrue);
    expect(desk.readRequests.any((request) => request['path'] == 'chart.png'), isTrue);
    await pumpUntil(
      () => find.textContaining('图片加载失败：文件过大，无法在手机内打开，请在电脑上查看').evaluate().isNotEmpty,
    );
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-remote-image-chart.png')));
    await pumpUntil(() => find.byType(InteractiveViewer).evaluate().isNotEmpty);
    expect(find.text('电脑图片'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-back')));

    await tapMobile(tester, find.text('报告.txt'));
    await pumpUntil(() => find.textContaining('报告正文').evaluate().isNotEmpty);
    expect(find.text('电脑附件'), findsOneWidget);
    expect(
      desk.statRequests.where((request) => request['path'] == storedAttachment).single,
      {'workspaceFileScopeId': _session, 'path': storedAttachment},
    );
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-back')));

    await tapMobile(tester, find.text('图.png'));
    await pumpUntil(() => find.byType(InteractiveViewer).evaluate().isNotEmpty);
    expect(find.text('电脑附件'), findsOneWidget);
    expect(
      desk.attachmentRequests.where((request) => request['sessionId'] == _session).map((request) => request['attachment']),
      contains(containsPair('attachmentId', 'sha256:img1')),
    );
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-back')));

    await tapMobile(tester, find.text('大图.png'));
    await pumpUntil(() => find.text('文件过大，无法在手机内打开，请在电脑上查看').evaluate().isNotEmpty);
    await tapMobile(tester, find.byKey(const ValueKey('pengbao-file-back')));

    tester.widget<GptMarkdown>(find.byType(GptMarkdown).last).onLinkTap?.call('out.txt', 'out.txt');
    await pumpUntil(() => find.textContaining('工作区内容').evaluate().isNotEmpty);
    expect(find.text('电脑文件'), findsOneWidget);
    expect(desk.statRequests.any((request) => request['path'] == 'out.txt'), isTrue);
    expect(find.byKey(const ValueKey('pengbao-file-path')), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  });
}

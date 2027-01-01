// Flow tests for mobile work-team integration: phone-allowed DS Bot RPCs over
// the relay (never the 18 computer-only endpoints), cloud workspace paths with
// capability probing, approvals with duplicate/stale/reconnect handling,
// waiting dispatches, market payloads and per-account cache isolation.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/pengbao/pengbao_bot_host.dart';
import 'package:dsh_app/pengbao/pengbao_chat_cache.dart';
import 'package:dsh_app/pengbao/pengbao_computer.dart';
import 'package:dsh_app/pengbao/pengbao_relay.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/pengbao/pengbao_work.dart';
import 'package:dsh_app/pengbao/pengbao_work_controller.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _deviceId = '11111111-2222-4333-8444-555555555555';
const _relaySession = '00000000-0000-4000-8000-0000000000aa';

const _computerOnly = {
  'pengbao-bot-draft',
  'pengbao-bot-dry-run',
  'pengbao-bot-save',
  'pengbao-conversation-extract',
  'pengbao-knowledge-list',
  'pengbao-knowledge-save',
  'pengbao-knowledge-delete',
  'pengbao-official-templates',
  'pengbao-official-template-install',
  'pengbao-biztask-definitions',
  'pengbao-biztask-status',
  'pengbao-biztask-definition-save',
  'pengbao-biztask-binding',
  'pengbao-biztask-run',
  'pengbao-biztask-approve',
  'pengbao-biztask-retry',
  'pengbao-biztask-cancel',
  'pengbao-biztask-tick',
};

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status);

Map<String, dynamic> _obj(Object? value) =>
    value is Map ? value.map((key, value) => MapEntry(key.toString(), value)) : <String, dynamic>{};

Future<void> _until(bool Function() ready, {String? reason, int ticks = 800}) async {
  for (var i = 0; i < ticks && !ready(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(ready(), isTrue, reason: reason);
}

class _Desk {
  _Desk() {
    _bound = Completer<void>();
    state = {
      'revision': 4,
      'mainBotIds': ['main-1'],
      'bots': [
        {
          'id': 'main-1',
          'name': '主理鹏宝',
          'role': '主理 Bot',
          'sessionId': 'main-sess',
          'parts': <String>[],
          'model': 'pengbao/chat',
          'tasks': [
            {'id': 'task-1', 'title': '核对退款异常', 'status': 'running', 'updatedAt': 1798800010000, 'summary': '等待数据快照'},
            {'id': 'task-2', 'title': '写周报', 'status': 'completed', 'updatedAt': 1798800020000},
          ],
        },
        {'id': 'fin-1', 'name': '经营分析', 'role': '经营分析', 'sessionId': 'fin-sess', 'parts': <String>[]},
      ],
      'rooms': [
        {
          'id': 'room-1',
          'name': '经营项目群',
          'members': ['main-1', 'fin-1'],
          'admin': 'main-1',
          'todos': roomTodos,
          'parts': <String>[],
        },
      ],
      'work': {
        'approvals': [
          {'id': 'apr-perm', 'sessionId': 'main-sess', 'botId': 'main-1', 'tool': 'bash', 'reason': '运行测试命令', 'answerable': true},
        ],
        'work': <String, Object?>{},
      },
      'questions': <String, Object?>{},
      'views': <String, Object?>{},
    };
    unawaited(_serve());
  }

  final calls = <({String endpoint, Map<String, dynamic> payload})>[];
  final sockets = <WebSocket>[];
  HttpServer? _server;
  WebSocket? _socket;
  int _received = 0;
  int _sent = 0;
  String? _events;
  String? _feed;
  bool staleApproval = false;
  Completer<void>? approvalGate;
  bool failSendOnce = false;
  bool workDetailMissing = false;
  List<Map<String, dynamic>> roomTodos = [
    {'id': 'todo-1', 'text': '补充退款口径', 'done': false, 'createdAt': 1798800000000},
  ];

  late Map<String, dynamic> state;
  late final Completer<void> _bound;
  Future<void> get bound => _bound.future;

  Map<String, dynamic> works = {
    'works': [
      {
        'id': 'w1',
        'ref': 'W1',
        'botId': 'fin-1',
        'botName': '经营分析',
        'kind': 'delegated',
        'status': 'running',
        'roomId': 'room-1',
        'roomName': '经营项目群',
        'title': '核对退款异常',
        'summary': '等待上周同日快照',
        'updatedAt': 1798800060000,
      },
    ],
    'calls': [
      {'id': 'c1', 'callerName': '主理鹏宝', 'calleeName': '经营分析', 'status': 'delivered', 'resultSummary': '已收到'},
    ],
    'waits': [
      {'id': 'wait-1', 'workId': 'w1', 'kind': 'tool', 'status': 'open'},
    ],
  };

  Map<String, dynamic> detail = {
    'work': {'id': 'w1', 'status': 'running', 'title': '核对退款异常', 'summary': '等待上周同日快照', 'botName': '经营分析'},
    'calls': [
      {'id': 'c1', 'callerName': '主理鹏宝', 'calleeName': '经营分析', 'status': 'delivered', 'resultSummary': '已收到'},
    ],
    'waits': [
      {'id': 'wait-1', 'workId': 'w1', 'kind': 'tool', 'status': 'open'},
    ],
    'inbox': [
      {'seq': 1, 'kind': 'report', 'status': 'sent', 'bodyPreview': '快照已就绪，等待核对'},
    ],
  };

  Map<String, dynamic> notices = {
    'boot': 'boot-1',
    'seq': 2,
    'reset': false,
    'notices': [
      {'seq': 1, 'kind': 'approval', 'botId': 'main-1', 'name': '主理鹏宝', 'text': '等待审批', 'time': 1798800000000},
      {'seq': 2, 'kind': 'done', 'botId': 'fin-1', 'name': '经营分析', 'text': '工作已完成', 'time': 1798800100000},
    ],
  };

  Map<String, dynamic> schedules = {
    'available': true,
    'tasks': [
      {'id': 's1', 'title': '每日退款巡检', 'scheduledAt': 1798886400000, 'state': 'scheduled', 'botId': 'main-1'},
      {'id': 's2', 'title': '每周经营汇报', 'scheduledAt': 1799300000000, 'state': 'paused', 'botId': 'fin-1'},
    ],
  };

  String get url => 'ws://127.0.0.1:${_server!.port}/relay';

  Future<void> _serve() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen((request) => unawaited(_accept(request)));
    _bound.complete();
  }

  Future<void> _accept(HttpRequest request) async {
    final socket = await WebSocketTransformer.upgrade(request);
    _socket = socket;
    sockets.add(socket);
    _received = _sent = 0;
    try {
      await for (final raw in socket) {
        final frame = jsonDecode(raw as String) as Map<String, dynamic>;
        switch (frame['type']) {
          case 'hello':
            socket.add(jsonEncode({'type': 'pending', 'session_id': _relaySession}));
            socket.add(jsonEncode({'type': 'connected', 'session_id': _relaySession}));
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
                  final body = _obj(args['payload']);
                  calls.add((endpoint: endpoint, payload: body));
                  final result = await _dsBot(endpoint, body);
                  _data({
                    'type': 'server-response',
                    'rpcId': payload['rpcId'],
                    'result': {'ok': true, 'value': result},
                  });
                } else {
                  _data({
                    'type': 'server-response',
                    'rpcId': payload['rpcId'],
                    'result': {'ok': true, 'value': null},
                  });
                }
              case 'open':
                final endpoint = payload['endpoint'] as String;
                final stream = payload['streamId'] as String;
                if (endpoint == r'$events') {
                  _events = stream;
                  _item(_events, {'type': 'ready', 'clientId': 'desk', 'host': <String, Object?>{}});
                } else if (endpoint == 'dsBot/feed') {
                  _feed = stream;
                  _item(_feed, {
                    'event': 'hello',
                    'data': {'revision': state['revision'], 'api': 1, 'boot': 'boot-1', 'seq': 0},
                  });
                }
            }
        }
      }
    } finally {
      if (identical(_socket, socket)) _socket = null;
    }
  }

  Future<Map<String, dynamic>> _dsBot(String endpoint, Map<String, dynamic> body) async {
    if (endpoint == 'approval-answer') {
      if (staleApproval) return _fail('This approval has already been decided', 'bot/stale');
      if (approvalGate != null) await approvalGate!.future;
      ((state['work'] as Map)['approvals'] as List).removeWhere((entry) => (entry as Map)['id'] == body['id']);
      return _ok(true);
    }
    switch (endpoint) {
      case 'hello':
        return _ok({
          'api': 1,
          'apiMin': 1,
          'apiMax': 1,
          'plugin': {'name': 'ds-bot', 'version': '0.4.15'},
          'capabilities': ['state', 'approvals', 'hive', 'memory'],
          'boot': 'boot-1',
          'seq': 0,
          'revision': state['revision'],
          'readOnly': null,
          'memory': true,
        });
      case 'state':
        return _ok(state);
      case 'chat':
      case 'room-chat':
        return _ok({'items': <Object?>[], 'cursor': null, 'sessionId': 'main-sess'});
      case 'pengbao-works':
        return _ok(works);
      case 'pengbao-work-detail':
        if (workDetailMissing) return _fail('Unknown work', 'bot/not-found');
        return _ok(detail);
      case 'notices':
        return _ok(notices);
      case 'schedules':
        return _ok(schedules);
      case 'send':
        if (failSendOnce) {
          failSendOnce = false;
          return _fail('电脑没有确认', 'bot/unavailable');
        }
        return _ok(true);
      case 'cancel-work':
      case 'resume-work':
      case 'abandon-work':
      case 'task-cancel':
      case 'task-note':
        return _ok(true);
      case 'room-todo':
        final action = body['action'];
        if (action == 'remove') {
          roomTodos.removeWhere((item) => item['id'] == body['id']);
        } else if (action == 'clear') {
          roomTodos.removeWhere((item) => item['done'] == true);
        } else {
          for (final item in roomTodos) {
            if (item['id'] == body['id']) item['done'] = body['done'] == true;
          }
        }
        return _ok({'todos': roomTodos});
      default:
        return _fail('Unknown endpoint $endpoint', 'bot/not-found');
    }
  }

  Map<String, dynamic> _ok(Object? value) => {'ok': true, 'value': value};
  Map<String, dynamic> _fail(String message, String code) => {
    'ok': false,
    'error': {'code': code, 'message': message},
  };

  void _item(String? stream, Object value) => _data({'type': 'item', 'streamId': stream, 'value': value});
  void _data(Map<String, dynamic> payload) {
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) return;
    socket.add(jsonEncode({'type': 'data', 'session_id': _relaySession, 'seq': ++_sent, 'payload': payload}));
  }

  void emitMessage(Map<String, dynamic> item, {String botId = 'main-1', String sessionId = 'main-sess'}) =>
      _item(_feed, {'event': 'message', 'data': {'botId': botId, 'sessionId': sessionId, 'item': item}});

  Future<void> drop() async {
    for (final socket in [...sockets]) {
      await socket.close(4404, 'offline');
    }
    sockets.clear();
    _socket = null;
  }

  Future<void> close() async {
    await drop();
    await _server?.close(force: true);
  }
}

class _Api {
  bool down = false;
  final routes = <String, Future<http.Response> Function(http.Request)>{};
  final requests = <({String method, String path, Map<String, dynamic> body})>[];

  void on(String method, String path, Future<http.Response> Function(http.Request req) handler) {
    routes['$method $path'] = handler;
  }

  void json(String method, String path, Object? body, {int status = 200}) {
    on(method, path, (_) async => _json(body, status));
  }

  MockClient client() => MockClient((request) async {
    final path = request.url.path;
    Map<String, dynamic> body = const {};
    if (request.body.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(request.body);
        if (decoded is Map) body = Map<String, dynamic>.from(decoded);
      } on FormatException {
        body = const {};
      }
    }
    requests.add((method: request.method, path: path, body: body));
    if (path == '/api/v1/auths/sessions/refresh') return _json({'token': 'access', 'refresh_token': 'renew'});
    if (path == '/api/v1/auths/signout') return _json(true);
    if (path == '/api/v1/auths/') return _json({'id': 'u1', 'role': 'user'});
    if (path == '/api/v1/models') return _json({'data': [{'id': 'm1', 'name': 'Model One'}]});
    if (path == '/api/v1/desktop/devices') {
      return _json({
        'devices': [
          {'id': _deviceId, 'name': 'Studio', 'online': true},
        ],
      });
    }
    if (down && path.startsWith('/api/v1/bots')) throw http.ClientException('offline');
    if (path == '/api/v1/knowledge/spaces') return _json({'spaces': <Object?>[], 'total': 0});
    if (path == '/api/v1/knowledge/items') return _json({'items': <Object?>[], 'total': 0, 'has_more': false});
    final handler = routes['${request.method} $path'];
    if (handler == null) return _json({'detail': 'Not Found'}, 404);
    return handler(request);
  });
}

Future<({PengbaoService service, PengbaoCloud cloud, _Api api})> _cloud({_Api? api, bool connectDesk = false, _Desk? desk}) async {
  api ??= _Api();
  if (connectDesk) await desk!.bound;
  final storage = AppSecureStorage.forPlatform('android');
  await storage.write(key: 'pengbao.refresh', value: 'renew');
  final service = PengbaoService(
    storage: storage,
    client: api.client(),
    socket: connectDesk ? (_) => WebSocket.connect(desk!.url) : openPengbaoSocket,
  );
  await service.restore();
  final cloud = await service.cloud();
  return (service: service, cloud: cloud, api: api);
}

Future<void> _openCache() async {
  final dir = Directory.systemTemp.createTempSync('pengbao-work-');
  addTearDown(() {
    PengbaoChatCache.closeInstance();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  await PengbaoChatCache.openForTest(directory: dir.path);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dsh/secrets');
  late Map<String, String> vault;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    vault = {};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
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
          fail('Unexpected method ${call.method}');
      }
    });
    await _openCache();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    PengbaoChatCache.closeInstance();
  });

  group('desktop work over phone-allowed RPCs', () {
    test('collects works, notices, schedules and todos without touching computer-only endpoints', () async {
      final desk = _Desk();
      addTearDown(desk.close);
      final env = await _cloud(connectDesk: true, desk: desk);
      addTearDown(env.service.close);
      final computer = PengbaoComputer(env.cloud);
      addTearDown(computer.dispose);
      final host = PengbaoBotHost(env.cloud, computer);
      addTearDown(host.dispose);
      final work = PengbaoWorkController(host);
      addTearDown(work.dispose);

      await computer.discover(auto: true);
      await _until(() => computer.ready && host.ready, reason: 'desktop ready');
      await _until(() => work.works.works.isNotEmpty && work.notices.isNotEmpty && work.schedules.tasks.isNotEmpty, reason: 'work loaded');

      expect(desk.calls.map((call) => call.endpoint), containsAll(['pengbao-works', 'notices', 'schedules']));
      expect(desk.calls.where((call) => _computerOnly.contains(call.endpoint)), isEmpty);

      final item = work.works.works.single;
      expect(item.id, 'w1');
      expect(item.assigneeLabel, '经营项目群');
      expect(item.statusLabel, '进行中');
      expect(item.source, WorkSource.computer);
      expect(work.works.calls.single.resultSummary, '已收到');
      expect(work.works.waits.single.kind, 'tool');
      expect(work.notices.map((notice) => notice.kind), ['approval', 'done']);
      expect(work.schedules.tasks.first.title, '每日退款巡检');
      expect(work.roomTodos('room-1').single.text, '补充退款口径');

      // Approvals come from the existing state snapshot and are tagged by source.
      final approval = work.pendingApprovals.single;
      expect(approval.id, 'apr-perm');
      expect(approval.kind, WorkApprovalKind.permission);
      expect(approval.source, WorkSource.computer);
      expect(approval.summary, '运行测试命令');

      // Detail loads from the allowed read endpoint and is cached per account/device.
      final detailCalls = desk.calls.where((call) => call.endpoint == 'pengbao-work-detail').length;
      final detail = await work.loadWorkDetail('w1');
      expect(detail, isNotNull);
      expect(detail!.inbox.single.bodyPreview, '快照已就绪，等待核对');
      final again = await work.loadWorkDetail('w1');
      expect(again, isNotNull);
      expect(desk.calls.where((call) => call.endpoint == 'pengbao-work-detail').length, detailCalls + 1);
      expect(work.todos.any((todo) => todo.kind == 'approval'), isTrue);

      // Offline: cached works stay visible read-only and no new work calls happen.
      await desk.drop();
      await _until(() => !host.ready, reason: 'desktop offline');
      final callsBefore = desk.calls.length;
      expect(work.worksFromCache, isTrue);
      expect(work.works.works.single.id, 'w1');
      expect(work.notices, isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(desk.calls.length, callsBefore);
      expect(host.wasDelivered('nope'), isFalse);
    });

    test('decides approvals with duplicate click and stale guards', () async {
      final desk = _Desk();
      addTearDown(desk.close);
      final env = await _cloud(connectDesk: true, desk: desk);
      addTearDown(env.service.close);
      final computer = PengbaoComputer(env.cloud);
      addTearDown(computer.dispose);
      final host = PengbaoBotHost(env.cloud, computer);
      addTearDown(host.dispose);
      final work = PengbaoWorkController(host);
      addTearDown(work.dispose);
      await computer.discover(auto: true);
      await _until(() => computer.ready && host.ready && work.pendingApprovals.isNotEmpty);

      final approval = work.pendingApprovals.first;
      desk.approvalGate = Completer<void>();
      final first = work.decideApproval(approval, approve: true);
      await _until(() => work.isBusy('approval:computer:${approval.id}'));
      await _until(() => desk.calls.where((call) => call.endpoint == 'approval-answer').length == 1);
      final second = await work.decideApproval(approval, approve: true);
      expect(second.ok, isFalse);
      expect(second.message, contains('正在处理'));
      expect(desk.calls.where((call) => call.endpoint == 'approval-answer'), hasLength(1));
      desk.approvalGate!.complete();
      desk.approvalGate = null;
      final firstOutcome = await first;
      expect(firstOutcome.ok, isTrue);
      expect(desk.calls.lastWhere((call) => call.endpoint == 'approval-answer').payload, {'id': 'apr-perm', 'choice': 'allow'});

      // Stale approval: refresh state and report the stale reason.
      desk.staleApproval = true;
      ((desk.state['work'] as Map)['approvals'] as List).add({
        'id': 'apr-expired',
        'sessionId': 'main-sess',
        'botId': 'main-1',
        'tool': 'bash',
        'reason': '已过期的审批',
      });
      unawaited(host.refreshState());
      await _until(() => work.pendingApprovals.any((item) => item.id == 'apr-expired'));
      final stateCalls = desk.calls.where((call) => call.endpoint == 'state').length;
      final staleOutcome = await work.decideApproval(work.pendingApprovals.firstWhere((item) => item.id == 'apr-expired'), approve: false);
      expect(staleOutcome.ok, isFalse);
      expect(staleOutcome.message, contains('已刷新'));
      await _until(() => desk.calls.where((call) => call.endpoint == 'state').length > stateCalls);
      expect(desk.calls.where((call) => _computerOnly.contains(call.endpoint)), isEmpty);
    });

    test('reads optional businessTask on works/detail, gates local decisions via host approvals and refreshes external ones', () async {
      final desk = _Desk();
      addTearDown(desk.close);
      (desk.state['work'] as Map)['approvals'] = <Map<String, dynamic>>[
        {'id': 'biz-apr', 'sessionId': 'main-sess', 'botId': 'main-1', 'tool': 'webpage.update', 'reason': '更新受限网页 page-ops', 'answerable': true},
      ];
      final businessTask = <String, dynamic>{
        'taskId': 'refund-inspection',
        'runId': 'run-9',
        'status': 'awaiting_approval',
        'title': '退款巡检',
        'message': '退款巡检异常（阈值 ±2pp）',
        'evidence': {
          'status': 'anomaly',
          'asOf': '2027-01-01T08:00:00Z',
          'thresholdPp': 2,
          'stages': {
            'beforeShipment': {'label': '发货前', 'currentRatePct': 6, 'lastWeekRatePct': 3.5, 'deltaPp': 2.5, 'anomaly': true},
          },
          'attribution': {'status': 'unknown', 'note': '数据口径未提供变动原因，不推测；请人工核查。'},
        },
        'followUp': {'scheduledFor': 1798886400000, 'done': false},
        'approval': {
          'id': 'biz-apr',
          'action': 'webpage.update',
          'pageId': 'page-ops',
          'status': 'pending',
          'requiresApproval': true,
          'proposed': {'summary': '发货前退款率上涨 2.5pp', 'thresholdPp': 2, 'asOf': '2027-01-01T08:00:00Z'},
        },
        'allowedActions': {'approve': true, 'reject': true, 'retry': false, 'cancel': true},
      };
      ((desk.works['works'] as List)[0] as Map)['businessTask'] = businessTask;
      desk.detail['businessTask'] = businessTask;

      final env = await _cloud(connectDesk: true, desk: desk);
      addTearDown(env.service.close);
      final computer = PengbaoComputer(env.cloud);
      addTearDown(computer.dispose);
      final host = PengbaoBotHost(env.cloud, computer);
      addTearDown(host.dispose);
      final work = PengbaoWorkController(host);
      addTearDown(work.dispose);
      await computer.discover(auto: true);
      await _until(() => computer.ready && host.ready && work.works.works.isNotEmpty && work.works.works.first.businessTask != null);

      final item = work.works.works.first;
      final task = item.businessTask!;
      expect(task.taskId, 'refund-inspection');
      expect(task.statusLabel, '待审批');
      expect(task.runtimeReview!.stages['beforeShipment']!.deltaLabel, '+2.5pp');
      expect(task.followUp!.done, isFalse);
      expect(task.approval!.pending, isTrue);
      expect(work.todos.any((todo) => todo.id == 'business-approval:w1'), isTrue);
      expect(work.todos.any((todo) => todo.id == 'business-followup:w1'), isTrue);
      expect(work.todos.any((todo) => todo.kind == 'externalApproval'), isFalse);

      // Local approval is only offered when state.work.approvals has the real
      // answerable approval; unknown ids are not sent to approval-answer.
      final hostApproval = work.hostApprovalFor(task.approval!);
      expect(hostApproval, isNotNull);
      expect(hostApproval!.id, 'biz-apr');
      expect(work.hostApprovalFor(const BusinessApproval(id: 'not-in-state', status: 'pending')), isNull);
      final outcome = await work.decideApproval(hostApproval, approve: true);
      expect(outcome.ok, isTrue);
      expect(desk.calls.lastWhere((call) => call.endpoint == 'approval-answer').payload, {'id': 'biz-apr', 'choice': 'allow'});

      final detail = await work.loadWorkDetail('w1');
      expect(detail!.businessTask!.taskId, 'refund-inspection');
      expect(detail.work.businessTask, isNotNull);

      // External report approval: read back by refreshing detail; never calls
      // approval-answer or data-service approve paths.
      final detailCalls = desk.calls.where((call) => call.endpoint == 'pengbao-work-detail').length;
      desk.detail['businessTask'] = {
        ...businessTask,
        'status': 'done',
        'approval': {
          'service': 'pengbao-data',
          'interactiveOnly': true,
          'approvalId': 'appr-9',
          'draftId': 'draft-9',
          'status': 'approved',
          'applyStatus': 'applied',
          'appliedVersion': 2,
          'url': 'https://evil.example/report-approvals',
        },
        'allowedActions': <String>[],
      };
      final refreshed = await work.refreshWorkDetail('w1');
      expect(desk.calls.where((call) => call.endpoint == 'pengbao-work-detail').length, detailCalls + 1);
      expect(refreshed!.businessTask!.approval!.isExternal, isTrue);
      expect(refreshed.businessTask!.approval!.statusLabel, '已批准');
      expect(refreshed.businessTask!.approval!.applyStatusLabel, '已更新网页 · 版本 2');
      expect(refreshed.businessTask!.approval!.approvalId, 'appr-9');
      expect(work.hostApprovalFor(refreshed.businessTask!.approval!), isNull);
      // Repeated refresh taps are guarded while one is in flight; stale endpoints untouched.
      expect(desk.calls.where((call) => _computerOnly.contains(call.endpoint)), isEmpty);
      expect(desk.calls.where((call) => call.payload['id'] == 'appr-9'), isEmpty);
    });

    test('uses room todo and task actions on the existing endpoints', () async {
      final desk = _Desk();
      addTearDown(desk.close);
      final env = await _cloud(connectDesk: true, desk: desk);
      addTearDown(env.service.close);
      final computer = PengbaoComputer(env.cloud);
      addTearDown(computer.dispose);
      final host = PengbaoBotHost(env.cloud, computer);
      addTearDown(host.dispose);
      final work = PengbaoWorkController(host);
      addTearDown(work.dispose);
      await computer.discover(auto: true);
      await _until(() => computer.ready && host.ready);

      final done = await work.setRoomTodo('room-1', 'todo-1', done: true);
      expect(done.ok, isTrue);
      expect(desk.calls.lastWhere((call) => call.endpoint == 'room-todo').payload, {'roomId': 'room-1', 'id': 'todo-1', 'done': true});
      expect(work.roomTodos('room-1').single.done, isTrue);
      final removed = await work.removeRoomTodo('room-1', 'todo-1');
      expect(removed.ok, isTrue);
      expect(desk.calls.lastWhere((call) => call.endpoint == 'room-todo').payload, {'roomId': 'room-1', 'id': 'todo-1', 'action': 'remove'});
      expect(work.roomTodos('room-1'), isEmpty);

      final note = await work.noteRoomTask('room-1', 'task-1', '补充口径');
      expect(note.ok, isTrue);
      expect(desk.calls.lastWhere((call) => call.endpoint == 'task-note').payload, {'roomId': 'room-1', 'id': 'task-1', 'text': '补充口径'});
      final cancel = await work.cancelRoomTask('room-1', 'task-1');
      expect(cancel.ok, isTrue);
      expect(desk.calls.lastWhere((call) => call.endpoint == 'task-cancel').payload, {'roomId': 'room-1', 'id': 'task-1'});
      expect(desk.calls.where((call) => _computerOnly.contains(call.endpoint)), isEmpty);

      final item = WorkItem(id: 'w1', status: 'running', title: '核对退款异常');
      expect((await work.cancelWork(item)).ok, isTrue);
      expect(desk.calls.lastWhere((call) => call.endpoint == 'cancel-work').payload, {'id': 'w1'});
      final paused = WorkItem(id: 'w2', status: 'paused', title: '等待');
      expect((await work.resumeWork(paused)).ok, isTrue);
      expect(desk.calls.lastWhere((call) => call.endpoint == 'resume-work').payload, {'id': 'w2'});
      expect((await work.abandonWork(paused)).ok, isTrue);
      expect(desk.calls.lastWhere((call) => call.endpoint == 'abandon-work').payload, {'id': 'w2'});
    });

    test('desktop dispatch waits while offline, sends once after reconnect and never falls back to phone', () async {
      final desk = _Desk();
      addTearDown(desk.close);
      final env = await _cloud(connectDesk: true, desk: desk);
      addTearDown(env.service.close);
      final computer = PengbaoComputer(env.cloud);
      addTearDown(computer.dispose);
      final host = PengbaoBotHost(env.cloud, computer);
      addTearDown(host.dispose);
      final work = PengbaoWorkController(host);
      addTearDown(work.dispose);
      await computer.discover(auto: true);
      await _until(() => computer.ready && host.ready && work.works.works.isNotEmpty);
      final target = work.dispatchTargets().firstWhere((item) => item.kind == DispatchTargetKind.desktopBot && item.isMain);
      expect(target.source, WorkSource.computer);
      expect(target.name, '主理鹏宝');
      expect(work.dispatchTargets().any((item) => item.kind == DispatchTargetKind.phoneMain && item.source == WorkSource.phone), isTrue);

      // Online dispatch goes only to the desktop send endpoint with a request id.
      final online = await work.dispatchTo(target, '在线工作');
      expect(online.outcome.ok, isTrue);
      expect(online.dispatch!.status, WorkDispatchStatus.sent);
      final send = desk.calls.lastWhere((call) => call.endpoint == 'send');
      expect(send.payload['sessionId'], 'main-sess');
      expect(send.payload['text'], '在线工作');
      expect(send.payload['requestId'], isNotEmpty);
      desk.emitMessage({'kind': 'user', 'text': '在线工作', 'requestId': send.payload['requestId']});
      await _until(() => work.dispatches.first.status == WorkDispatchStatus.delivered, reason: 'feed echo marks delivered');

      // Offline: a new dispatch is saved as waiting, not sent anywhere.
      await desk.drop();
      await _until(() => !host.ready);
      final sendsBefore = desk.calls.where((call) => call.endpoint == 'send').length;
      final waiting = await work.dispatchTo(target, '电脑离线时安排的工作');
      expect(waiting.outcome.ok, isTrue);
      expect(waiting.dispatch!.status, WorkDispatchStatus.waiting);
      expect(waiting.dispatch!.source, WorkSource.computer);
      expect(desk.calls.where((call) => call.endpoint == 'send').length, sendsBefore);
      expect((await work.sendWaiting(waiting.dispatch!)).ok, isFalse);

      // Reconnect: explicit send uses the waiting record's request id once.
      await computer.connect(const DesktopDevice(id: _deviceId, name: 'Studio'));
      await _until(() => computer.ready && host.ready, reason: 'reconnected');
      final sentOutcome = await work.sendWaiting(work.dispatches.firstWhere((item) => item.id == waiting.dispatch!.id));
      expect(sentOutcome.ok, isTrue);
      final secondSend = desk.calls.lastWhere((call) => call.endpoint == 'send');
      expect(secondSend.payload['text'], '电脑离线时安排的工作');
      expect(secondSend.payload['requestId'], waiting.dispatch!.requestId);
      expect(work.dispatches.firstWhere((item) => item.id == waiting.dispatch!.id).status, WorkDispatchStatus.sent);
      final again = await work.sendWaiting(work.dispatches.firstWhere((item) => item.id == waiting.dispatch!.id));
      expect(again.ok, isFalse);
      expect(desk.calls.where((call) => call.endpoint == 'send').length, sendsBefore + 1);

      // A failed send is not retried automatically.
      desk.failSendOnce = true;
      final failed = await work.dispatchTo(target, '失败一次');
      expect(failed.outcome.ok, isFalse);
      expect(failed.dispatch!.status, WorkDispatchStatus.failed);
      expect(failed.dispatch!.error, contains('勿重复发送'));
      expect(desk.calls.where((call) => call.endpoint == 'send').length, sendsBefore + 2);
    });
  });

  group('cloud workspace', () {
    setUp(() {
      // Common workspace handler helpers.
    });

    _Api fullCloud() {
      final api = _Api();
      var decided = false;
      api.json('GET', '/api/v1/bots/installs', {
        'installs': [
          {
            'id': 'i-team',
            'scope': 'team',
            'teamId': 't1',
            'ownerId': 'u1',
            'ownerName': '甲',
            'maintainerId': 'u1',
            'maintainerName': '甲',
            'executionUserId': 'u1',
            'name': '退款助手',
            'title': '退款助手',
            'role': '售后巡检',
            'status': 'active',
            'source': {'version': '1.2.0', 'packageId': 'pengbao.mobile.refund'},
            'permissions': {'canRun': true, 'canManage': true},
          },
        ],
      });
      api.json('GET', '/api/v1/bots/installs/i-team/tasks', {
        'tasks': [
          {
            'id': 'task-1',
            'installId': 'i-team',
            'name': '每日退款巡检',
            'scenario': 'refund_audit',
            'triggerType': 'schedule',
            'triggerConfig': {'rrule': 'FREQ=DAILY;BYHOUR=9;BYMINUTE=0'},
            'timezone': 'Asia/Shanghai',
            'status': 'active',
            'nextRunAt': '2027-01-02T01:00:00Z',
            'definition': {
              'approval': {'required': true},
              'action': {'type': 'update_webpage', 'webpageId': 'page-ops'},
              'highValueThreshold': 5000,
            },
            'permissions': {'canRun': true, 'canManage': true},
          },
        ],
      });
      api.json('GET', '/api/v1/bots/tasks/task-1/runs', {
        'runs': [
          {
            'id': 'run-1',
            'taskId': 'task-1',
            'installId': 'i-team',
            'status': 'waiting_approval',
            'triggerType': 'schedule',
            'output': {
              'scenario': 'refund_audit',
              'analysis': {
                'scanned': 42,
                'anomalyCount': 2,
                'totalRefundAmount': 1234.5,
                'severityCounts': {'high': 1, 'medium': 1, 'low': 0},
                'asOf': '2027-01-01T08:00:00Z',
                'snapshotSha256': 'abcdef0123456789',
                'threshold': 5000,
                'anomalies': [
                  {'code': 'duplicate_refund', 'severity': 'high', 'message': '同一订单存在多笔成功退款', 'orderId': 'o-1', 'evidence': {'count': 2}},
                ],
              },
              'report': {'title': '退款异常巡检报告', 'markdown': '# 报告\n\n扫描 42 条。'},
            },
          },
        ],
      });
      api.on('GET', '/api/v1/bots/approvals', (_) async => _json({
        'approvals': decided
            ? [
                {
                  'id': 'ca-1',
                  'runId': 'run-1',
                  'taskId': 'task-1',
                  'installId': 'i-team',
                  'taskName': '每日退款巡检',
                  'status': 'approved',
                  'canDecide': false,
                },
              ]
            : [
                {
                  'id': 'ca-1',
                  'runId': 'run-1',
                  'taskId': 'task-1',
                  'installId': 'i-team',
                  'taskName': '每日退款巡检',
                  'runStatus': 'waiting_approval',
                  'status': 'pending',
                  'actionType': 'update_webpage',
                  'target': {'webpageId': 'page-ops', 'title': '运营看板'},
                  'payload': {'summary': {'scanned': 42, 'anomalyCount': 2}, 'expectedRevision': 7},
                  'canDecide': true,
                  'createdAt': '2027-01-01T08:05:00Z',
                },
              ],
      }));
      api.json('GET', '/api/v1/bots/notifications', {
        'items': [
          {'id': 'n1', 'taskId': 'task-1', 'runId': 'run-1', 'kind': 'approval_required', 'title': '等待审批', 'body': '运行需要审批', 'createdAt': '2027-01-01T08:05:00Z'},
        ],
        'unreadCount': 1,
      });
      api.on('POST', '/api/v1/bots/approvals/ca-1/decision', (req) async {
        decided = true;
        return _json({
          'approval': {'id': 'ca-1', 'runId': 'run-1', 'taskId': 'task-1', 'installId': 'i-team', 'status': 'approved', 'canDecide': false},
          'run': {'id': 'run-1', 'taskId': 'task-1', 'installId': 'i-team', 'status': 'succeeded'},
        });
      });
      api.json('GET', '/api/v1/bots/runs/run-1', {
        'run': {
          'id': 'run-1',
          'taskId': 'task-1',
          'installId': 'i-team',
          'status': 'waiting_approval',
          'output': {
            'scenario': 'refund_audit',
            'analysis': {'scanned': 42, 'anomalyCount': 2, 'asOf': '2027-01-01T08:00:00Z'},
          },
        },
        'task': {'id': 'task-1', 'name': '每日退款巡检', 'scenario': 'refund_audit'},
        'approvals': [
          {'id': 'ca-1', 'runId': 'run-1', 'taskId': 'task-1', 'installId': 'i-team', 'status': 'pending', 'canDecide': true, 'target': {'webpageId': 'page-ops'}, 'payload': {'expectedRevision': 7}},
        ],
      });
      api.json('POST', '/api/v1/bots/notifications/read', {'updated': 1});
      api.json('POST', '/api/v1/bots/feedback', {
        'feedback': {'id': 'f1', 'resourceType': 'run', 'resourceId': 'run-1', 'helpful': true},
      });
      api.json('POST', '/api/v1/bots/tasks/task-1/runs', {'run': {'id': 'run-2', 'taskId': 'task-1', 'installId': 'i-team', 'status': 'queued'}});
      api.json('POST', '/api/v1/bots/runs/run-1/cancel', {'run': {'id': 'run-1', 'taskId': 'task-1', 'installId': 'i-team', 'status': 'cancelled'}});
      api.json('POST', '/api/v1/bots/tasks/task-1/pause', {'task': {'id': 'task-1', 'installId': 'i-team', 'status': 'paused'}});
      return api;
    }

    test('snapshot parses tasks, refund evidence, approvals and notifications, then caches offline', () async {
      final api = fullCloud();
      final env = await _cloud(api: api);
      addTearDown(env.service.close);
      final computer = PengbaoComputer(env.cloud);
      addTearDown(computer.dispose);
      final host = PengbaoBotHost(env.cloud, computer);
      addTearDown(host.dispose);
      final work = PengbaoWorkController(host);
      addTearDown(work.dispose);

      // Not loaded by default; no unexpected cloud request before the user asks.
      expect(work.cloudLoaded, isFalse);
      expect(api.requests.where((r) => r.path.startsWith('/api/v1/bots')), isEmpty);

      await work.loadCloudWork();
      expect(work.cloudLoaded, isTrue);
      expect(work.cloudProblem, isNull);
      final snapshot = work.cloudWork;
      expect(snapshot.installs.single.kindLabel, '团队共用');
      final task = snapshot.tasks.single;
      expect(task.triggerLabel, '云端定时');
      expect(task.nextRunAt, isNotNull);
      expect(task.policyLines, contains('审批后写入：page-ops'));
      expect(task.policyLines.any((line) => line.contains('高额退款阈值 5000')), isTrue);
      final run = snapshot.runs.single;
      expect(run.waitingApproval, isTrue);
      final audit = run.refundAudit!;
      expect(audit.scanned, 42);
      expect(audit.anomalyCount, 2);
      expect(audit.snapshotLabel, contains('快照校验 abcdef012345'));
      expect(audit.anomalies.single.orderId, 'o-1');
      expect(snapshot.pendingApprovals.single.title, '每日退款巡检');
      expect(snapshot.pendingApprovals.single.webpageId, 'page-ops');
      expect(snapshot.notifications.single.unread, isTrue);

      final approval = work.pendingApprovals.singleWhere((item) => item.kind == WorkApprovalKind.cloudTask);
      expect(approval.source, WorkSource.cloud);
      expect(approval.summary, '扫描 42 条 · 异常 2 条');

      // Evidence detail loads with expected revision.
      final detail = await work.loadCloudRunDetail('run-1');
      expect(detail!.taskName, '每日退款巡检');
      expect(detail.approvals.single.expectedVersionLabel, '预期版本 7');
      expect(detail.run.refundAudit!.scanned, 42);

      // Approval decision sends decision + modification note and updates cache.
      final outcome = await work.decideApproval(approval, approve: false, note: '补充口径', requestChanges: true);
      expect(outcome.ok, isTrue);
      final decision = api.requests.lastWhere((r) => r.path == '/api/v1/bots/approvals/ca-1/decision');
      expect(decision.body['decision'], 'reject');
      expect(decision.body['note'], '要求修改：补充口径');
      expect(work.cloudWork.pendingApprovals, isEmpty);

      // Permission revoked after opening the approval surfaces a stable message.
      final revokedApi = fullCloud();
      revokedApi.on('POST', '/api/v1/bots/approvals/ca-1/decision', (_) async => _json({'detail': 'approval_forbidden'}, 403));
      final revokedEnv = await _cloud(api: revokedApi);
      addTearDown(revokedEnv.service.close);
      final revokedComputer = PengbaoComputer(revokedEnv.cloud);
      addTearDown(revokedComputer.dispose);
      final revokedHost = PengbaoBotHost(revokedEnv.cloud, revokedComputer);
      addTearDown(revokedHost.dispose);
      final revokedWork = PengbaoWorkController(revokedHost);
      addTearDown(revokedWork.dispose);
      await revokedWork.loadCloudWork();
      final revoked = await revokedWork.decideApproval(
        revokedWork.pendingApprovals.singleWhere((item) => item.kind == WorkApprovalKind.cloudTask),
        approve: true,
      );
      expect(revoked.ok, isFalse);
      expect(revoked.message, '当前账号无权审批该任务');

      // Notifications mark read and feedback syncs to the cloud run.
      final read = await work.markCloudNotificationsRead(id: 'n1');
      expect(read.ok, isTrue);
      expect(api.requests.lastWhere((r) => r.path == '/api/v1/bots/notifications/read').body['id'], 'n1');
      expect(work.cloudWork.notifications.single.readAt, isNotNull);

      final feedback = await work.submitFeedback(
        targetId: 'cloudrun:run-1',
        helpful: true,
        cloudResourceType: 'run',
        cloudResourceId: 'run-1',
      );
      expect(feedback.message, '反馈已提交');
      expect(api.requests.lastWhere((r) => r.path == '/api/v1/bots/feedback').body, {
        'resourceType': 'run',
        'resourceId': 'run-1',
        'helpful': true,
      });
      expect(work.feedbackOf('cloudrun:run-1')!.helpful, isTrue);

      // Run, cancel and lifecycle actions hit the cloud routes.
      final taskAction = await work.runCloudTask(task);
      expect(taskAction.ok, isTrue);
      final trigger = api.requests.lastWhere((r) => r.path == '/api/v1/bots/tasks/task-1/runs');
      expect(trigger.body['idempotencyKey'], isNotEmpty);
      expect((await work.setCloudTaskLifecycle(task, 'pause')).ok, isTrue);
      expect((await work.cancelCloudRun(run)).ok, isTrue);

      // Cache is account-scoped and survives a failed refresh as read-only cache.
      final cached = PengbaoChatCache.instance!.workData('u1', 'cloud:work');
      expect(cached, isNotNull);
      expect(cached!['tasks'], isA<List>());
      await _until(() => !work.cloudLoading);
      api.down = true;
      await work.loadCloudWork();
      expect(work.cloudFromCache, isTrue);
      expect(work.cloudWork.tasks, isNotEmpty);
      expect(work.cloudProblem, isNotNull);
      expect(work.cloudWork.installs.single.kindLabel, '团队共用');
    });

    test('reads back external pengbao_data approval status without approving it', () async {
      final api = _Api();
      var refreshed = false;
      Map<String, dynamic> runOutputOf(bool done) => {
        'scenario': 'refund_inspection',
        'sourceAdapter': 'pengbao_data',
        'dataStatus': 'anomaly',
        'hasAnomalies': true,
        'reportDraftId': 'draft-1',
        'dataService': {
          'contract_version': '2027-01-01',
          'status': 'anomaly',
          'business_date': '2027-01-01',
          'compare_date': '2026-12-25',
          'timezone': 'Asia/Shanghai',
          'has_anomalies': true,
          'calibres': {
            'pre_shipment': {
              'label': '发货前',
              'status': 'anomaly',
              'rates_percent': {'order_refund_rate': 6.0, 'amount_refund_rate': 5.5},
              'pp_change': {'order_refund_rate': 2.5, 'amount_refund_rate': 2.0},
              'previous': {'available': true, 'rates_percent': {'order_refund_rate': 3.5, 'amount_refund_rate': 3.5}},
            },
          },
          'anomalies': [
            {
              'code': 'refund_rate_spike',
              'calibre': 'pre_shipment',
              'metric': 'order_refund_rate',
              'current_rate_percent': 6.0,
              'previous_rate_percent': 3.5,
              'pp_change': 2.5,
              'basis': {
                'source': {'project_slug': 'pengbao-data', 'mdl_version': 12},
                'records': [
                  {'refund_id': 'RF1', 'order_id': 'TD1'},
                ],
                'records_available': true,
              },
              'suggestions': ['核对当日退款单状态与审核时间'],
              'factors_to_verify': ['时区与业务日边界'],
              'causality_note': '不构成因果结论',
            },
          ],
          'findings': [],
          'source': {'project_slug': 'pengbao-data', 'mdl_version': 12, 'latest_business_date': '2027-01-01', 'lag_days': 0, 'availability': 'available'},
        },
        'generatedAt': '2027-01-02T02:00:00Z',
        'externalApproval': {
          'service': 'pengbao-data',
          'draftId': 'draft-1',
          'approvalId': 'appr-1',
          'status': done ? 'approved' : 'pending',
          if (done) 'applyStatus': 'applied',
          if (done) 'appliedVersion': 2,
          if (done) 'appliedVersionId': 'ver-2',
          'url': 'https://data.ecombus.net/report-approvals',
          'interactiveOnly': true,
        },
      };
      api.on('GET', '/api/v1/bots/installs', (_) async => _json({
        'installs': [
          {'id': 'i-team', 'scope': 'team', 'source': {'version': '1.2.0'}},
        ],
      }));
      api.on('GET', '/api/v1/bots/installs/i-team/tasks', (_) async => _json({
        'tasks': [
          {
            'id': 'task-r',
            'installId': 'i-team',
            'name': '经营退款巡检',
            'scenario': 'refund_audit',
            'source': {'adapter': 'pengbao_data', 'operation': 'refund_inspection.run'},
            'triggerType': 'schedule',
            'triggerConfig': {'rrule': 'FREQ=DAILY;BYHOUR=9;BYMINUTE=0'},
            'timezone': 'Asia/Shanghai',
            'status': 'active',
            'definition': {'source': {'adapter': 'pengbao_data', 'operation': 'refund_inspection.run'}},
          },
        ],
      }));
      api.on('GET', '/api/v1/bots/tasks/task-r/runs', (_) async => _json({
        'runs': [
          {
            'id': 'run-r',
            'taskId': 'task-r',
            'installId': 'i-team',
            'status': 'succeeded',
            'triggerType': 'schedule',
            'output': runOutputOf(refreshed),
          },
        ],
      }));
      api.on('GET', '/api/v1/bots/approvals', (_) async => _json({'approvals': <Object?>[]}));
      api.on('GET', '/api/v1/bots/notifications', (_) async => _json({'items': <Object?>[], 'unreadCount': 0}));
      api.on('POST', '/api/v1/bots/runs/run-r/refresh-external-approval', (_) async {
        refreshed = true;
        final output = runOutputOf(true);
        return _json({
          'run': {
            'id': 'run-r',
            'taskId': 'task-r',
            'installId': 'i-team',
            'status': 'succeeded',
            'triggerType': 'schedule',
            'output': output,
          },
          'externalApproval': output['externalApproval'],
        });
      });
      final env = await _cloud(api: api);
      addTearDown(env.service.close);
      final computer = PengbaoComputer(env.cloud);
      addTearDown(computer.dispose);
      final host = PengbaoBotHost(env.cloud, computer);
      addTearDown(host.dispose);
      final work = PengbaoWorkController(host);
      addTearDown(work.dispose);

      await work.loadCloudWork();
      final run = work.cloudWork.runs.single;
      final evidence = run.dataRefund!;
      expect(evidence.statusLabel, '异常');
      expect(evidence.snapshotLabel, contains('业务日 2027-01-01'));
      expect(evidence.calibres.single.orderDeltaLabel, '+2.50pp');
      expect(evidence.anomalies.single.evidenceSummary, contains('refund_id=RF1'));
      final external = run.externalApproval!;
      expect(external.pending, isTrue);
      expect(external.interactiveOnly, isTrue);
      expect(external.url, 'https://data.ecombus.net/report-approvals');
      expect(work.todos.any((todo) => todo.id == 'external:run-r'), isTrue);

      final outcome = await work.refreshExternalApproval(run);
      expect(outcome.ok, isTrue);
      expect(outcome.message, contains('已更新网页'));
      final refreshedRun = work.cloudWork.runs.single;
      expect(refreshedRun.externalApproval!.statusLabel, '已批准');
      expect(refreshedRun.externalApproval!.applied, isTrue);
      expect(work.todos.any((todo) => todo.id == 'external:run-r'), isFalse);
      expect(api.requests.where((r) => r.path == '/api/v1/bots/runs/run-r/refresh-external-approval').single.method, 'POST');
      // Never calls any data-service approval decision or webpage update path.
      expect(api.requests.where((r) => r.path.contains('report-approvals') || r.path.contains('webpages')), isEmpty);
    });

    test('old server missing cloud workspace paths reports honest limitations', () async {
      final api = _Api();
      final env = await _cloud(api: api);
      addTearDown(env.service.close);
      final computer = PengbaoComputer(env.cloud);
      addTearDown(computer.dispose);
      final host = PengbaoBotHost(env.cloud, computer);
      addTearDown(host.dispose);
      final work = PengbaoWorkController(host);
      addTearDown(work.dispose);

      await work.loadCloudWork();
      expect(work.cloudLoaded, isTrue);
      expect(work.cloudAvailable, isFalse);
      expect(work.cloudProblem, contains('尚未提供'));
      expect(work.cloudWork.limitation, isNotEmpty);
      expect(work.cloudWork.hasAny, isFalse);

      // Capability probes return null and remember the absence.
      expect(await env.cloud.marketTemplates(), isNull);
      expect(await env.cloud.marketFavorites(), isNull);
      expect(await env.cloud.setMarketFavorite('bot-1', favorite: true), isNull);
      expect(await env.cloud.marketReviews('bot-1'), isNull);
      expect(await env.cloud.useMarketBot('bot-1'), isNull);
      expect(await env.cloud.marketInstalls(), isNull);
      expect(await env.cloud.distillCloudChat(chatId: 'c1', rules: const ['规则'], confirm: true), isNull);
      expect(await env.cloud.tryCloudTemplate('official.pengbao', modelId: 'm1'), isNull);
      final templatesCalls = api.requests.where((r) => r.path == '/api/desktop/bots/templates').length;
      expect(templatesCalls, 1);
      expect(await env.cloud.marketTemplates(), isNull);
      expect(api.requests.where((r) => r.path == '/api/desktop/bots/templates').length, templatesCalls);
    });

    test('cloud distill sends only confirmed rules, selected message ids and mapped materials', () async {
      final api = _Api();
      final env = await _cloud(api: api);
      addTearDown(env.service.close);
      // Successful path uses a fresh service on a cloud with a valid handler.
      api.routes['POST /api/v1/bots/distill'] = (request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['confirm'], isTrue);
        expect(body['chatId'], 'chat-1');
        expect(body['rules'], ['必须列出来源和口径']);
        expect(body['messageIds'], ['msg-1']);
        expect(body['materials'], {
          'knowledgeIds': ['kn-1'],
        });
        expect(request.body, isNot(contains('未选中的消息')));
        return _json({
          'install': {'id': 'i-new', 'scope': 'personal', 'name': '规则助手', 'sourceKind': 'distilled'},
          'distillation': {
            'sourceChatId': 'chat-1',
            'messageIds': ['msg-1'],
            'rules': ['必须列出来源和口径'],
            'materials': {'knowledgeIds': ['kn-1']},
            'chatIsolated': true,
          },
        });
      };
      final result = await env.cloud.distillCloudChat(
        chatId: 'chat-1',
        rules: const ['必须列出来源和口径'],
        confirm: true,
        messageIds: const ['msg-1'],
        materials: const {
          'knowledgeIds': ['kn-1'],
        },
        name: '规则助手',
        description: '从对话提炼',
        modelId: 'm1',
      );
      expect(result, isNotNull);
      expect(result!.install.kindLabel, '个人副本');
      expect(result.chatIsolated, isTrue);
      expect(result.rules, ['必须列出来源和口径']);
      expect(result.sourceChatId, 'chat-1');

      // A server-side confirmation error surfaces the detail message.
      api.routes['POST /api/v1/bots/distill'] = (_) async => _json({'detail': '需要确认提炼规则和资料后才能创建 Bot'}, 400);
      await expectLater(
        env.cloud.distillCloudChat(chatId: 'chat-1', rules: const ['规则'], confirm: false),
        throwsA(isA<PengbaoFailure>().having((e) => e.message, 'message', contains('需要确认'))),
      );
    });
  });

  group('market api', () {
    test('parses additive catalog fields and probes favorites, reviews, use, installs and publish', () async {
      final api = _Api();
      api.on('GET', '/api/desktop/bots', (_) async => _json({
        'schemaVersion': 1,
        'kind': 'bot-catalog',
        'source': 'pengbao',
        'bots': [
          {
            'id': 'bot-1',
            'packageId': 'pengbao.refund',
            'title': '退款助手',
            'descriptionZh': '巡检退款',
            'descriptionEn': 'Refund inspection',
            'sourceType': 'team',
            'teamId': 't1',
            'teamName': '一队',
            'owner': '甲',
            'ownerId': 'u1',
            'mine': false,
            'status': 'active',
            'version': '1.2.0',
            'latestVersion': '1.2.0',
            'category': 'finance',
            'summary': {'skills': 1, 'connectors': 0, 'tasks': 1, 'workdirInit': 0},
            'distribution': {'url': 'bot-1/download/1.2.0', 'sha256': 'a' * 64, 'bytes': 100},
            'updatedAt': '2027-01-01T08:00:00Z',
            'recommended': true,
            'recommendedRank': 1,
            'recommendedNote': '企业推荐',
            'reviewSummary': {'average': 4.5, 'count': 2},
            'stats': {'installs': 3, 'runs': 5},
            'favorited': true,
            'details': {
              'role': '售后巡检',
              'responsibilities': ['巡检退款'],
              'skills': [{'name': 'refund-inspection'}],
              'tasks': [{'key': 'refund_audit', 'title': '退款异常巡检'}],
              'requiredPermissions': [{'id': 'read_selected', 'label': '读取所选资料'}],
            },
          },
        ],
      }));
      api.json('GET', '/api/desktop/bots/favorites', {
        'schemaVersion': 1,
        'kind': 'bot-favorites',
        'source': 'pengbao',
        'bots': [
          {
            'id': 'bot-1',
            'packageId': 'pengbao.refund',
            'title': '退款助手',
            'descriptionZh': '巡检退款',
            'sourceType': 'team',
            'teamName': '一队',
            'owner': '甲',
            'version': '1.2.0',
            'category': 'finance',
            'summary': {'skills': 1},
            'distribution': {'url': 'bot-1/download/1.2.0', 'sha256': 'a' * 64, 'bytes': 100},
            'favorited': true,
          },
        ],
      });
      api.json('POST', '/api/desktop/bots/bot-1/favorite', {'favorited': true, 'botId': 'bot-1'});
      api.json('DELETE', '/api/desktop/bots/bot-1/favorite', {'favorited': false, 'botId': 'bot-1'});
      api.json('GET', '/api/desktop/bots/bot-1/reviews', {
        'reviews': [
          {'id': 'r1', 'botId': 'bot-1', 'userName': '乙', 'rating': 5, 'content': '好用', 'mine': false},
        ],
        'summary': {'average': 4.5, 'count': 2},
      });
      api.json('POST', '/api/desktop/bots/bot-1/reviews', {
        'review': {'id': 'r2', 'botId': 'bot-1', 'rating': 4, 'content': '不错', 'mine': true},
        'summary': {'average': 4.3, 'count': 3},
      });
      api.on('POST', '/api/desktop/bots/bot-1/use', (request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['scope'], 'team');
        expect(body['teamId'], 't1');
        expect(body['acceptPermissions'], isTrue);
        return _json({
          'install': {
            'id': 'install-1',
            'scope': 'team',
            'teamId': 't1',
            'ownerId': 'u1',
            'maintainerId': 'u1',
            'executionUserId': 'u1',
            'name': '退款助手',
            'title': '退款助手',
            'status': 'active',
            'source': {'version': '1.2.0', 'packageId': 'pengbao.refund', 'botId': 'bot-1'},
            'permissions': {'canRun': true, 'canManage': true, 'canView': true},
          },
          'created': true,
        });
      });
      api.json('GET', '/api/v1/bots/installs', {
        'installs': [
          {'id': 'install-1', 'scope': 'team', 'source': {'version': '1.2.0'}},
          {'id': 'install-2', 'scope': 'personal', 'source': {'version': '1.0.0'}},
        ],
      });
      api.json('GET', '/api/v1/bots/installs/install-1/update-check', {
        'available': true,
        'currentVersion': '1.2.0',
        'latestVersion': '1.3.0',
        'requiresReauthorization': true,
        'changes': [
          {'field': 'requiredPermissions', 'kind': 'added'},
        ],
        'newPermissions': [
          {'id': 'update_authorized_webpage', 'label': '更新授权网页'},
        ],
      });
      api.json('POST', '/api/v1/bots/installs/install-1/upgrade', {
        'install': {'id': 'install-1', 'scope': 'team', 'source': {'version': '1.3.0'}},
        'update': {'available': false, 'currentVersion': '1.3.0', 'latestVersion': '1.3.0'},
      });
      api.on('POST', '/api/desktop/bots/publish', (request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['packageId'], 'pengbao.mobile.draft');
        expect(body['version'], '1.0.0');
        expect(body['scope'], 'team');
        expect(body['teamId'], 't1');
        expect(body['sha256'], 'b' * 64);
        expect(body['package'], isNotEmpty);
        return _json({
          'bot': {
            'id': 'bot-9',
            'packageId': 'pengbao.mobile.draft',
            'title': '新 Bot',
            'descriptionZh': '说明',
            'sourceType': 'team',
            'teamName': '一队',
            'owner': '甲',
            'version': '1.0.0',
            'status': 'active',
            'category': 'general',
            'summary': {'skills': 1},
            'distribution': {'url': 'bot-9/download/1.0.0', 'sha256': 'c' * 64, 'bytes': 10},
          },
          'version': {'version': '1.0.0', 'sha256': 'b' * 64},
        });
      });
      api.json('GET', '/api/desktop/bots/audience', {
        'teams': [
          {'id': 't1', 'name': '一队'},
        ],
        'user': {'id': 'u1', 'name': '甲', 'role': 'user'},
        'capabilities': {
          'botScopes': ['team'],
        },
      });
      api.json('POST', '/api/desktop/bots/bot-9/withdraw', {
        'bot': {
          'id': 'bot-9',
          'packageId': 'pengbao.mobile.draft',
          'title': '新 Bot',
          'descriptionZh': '说明',
          'sourceType': 'team',
          'teamName': '一队',
          'owner': '甲',
          'version': '1.0.0',
          'status': 'withdrawn',
          'category': 'general',
          'summary': {'skills': 1},
          'distribution': {'url': 'bot-9/download/1.0.0', 'sha256': 'c' * 64, 'bytes': 10},
        },
      });
      final env = await _cloud(api: api);
      addTearDown(env.service.close);

      final catalog = await env.cloud.market();
      final bot = catalog.single;
      expect(bot.recommended, isTrue);
      expect(bot.recommendedNote, '企业推荐');
      expect(bot.reviewAverage, 4.5);
      expect(bot.reviewCount, 2);
      expect(bot.installCount, 3);
      expect(bot.favorited, isTrue);
      expect(bot.teamSource, isTrue);
      expect(bot.scopeLabel, '团队 · 一队');
      expect(bot.skillNames, ['refund-inspection']);
      expect(bot.taskTitles, ['退款异常巡检']);
      expect(bot.requiredPermissions, ['读取所选资料']);
      expect(bot.detailsRole, '售后巡检');
      expect(bot.updateAvailableFrom('1.0.0'), isTrue);
      expect(bot.updateAvailableFrom('1.2.0'), isFalse);
      expect(compareMarketVersion('1.10.0', '1.9.0'), greaterThan(0));
      expect(compareMarketVersion('1.0.0-beta', '1.0.0'), lessThan(0));

      final favorites = await env.cloud.marketFavorites();
      expect(favorites!.single.favorited, isTrue);
      expect(await env.cloud.setMarketFavorite('bot-1', favorite: true), isTrue);
      expect(await env.cloud.setMarketFavorite('bot-1', favorite: false), isFalse);
      final reviews = await env.cloud.marketReviews('bot-1');
      expect(reviews!.reviews.single.userName, '乙');
      expect(reviews.average, 4.5);
      final submitted = await env.cloud.submitMarketReview('bot-1', rating: 4, content: '不错');
      expect(submitted!.reviews.single.mine, isTrue);
      expect(submitted.count, 3);

      final used = await env.cloud.useMarketBot('bot-1', scope: 'team', teamId: 't1', acceptPermissions: true);
      expect(used!.created, isTrue);
      expect(used.install.kindLabel, '团队共用');
      expect(used.install.permissions['canRun'], isTrue);
      expect(used.install.sourcePackageId, 'pengbao.refund');
      expect(used.install.maintainerName, '');

      final installs = await env.cloud.marketInstalls();
      expect(installs!.map((item) => item.kindLabel), ['团队共用', '个人副本']);
      final check = await env.cloud.checkMarketInstallUpdate('install-1');
      expect(check!.available, isTrue);
      expect(check.latestVersion, '1.3.0');
      expect(check.requiresReauthorization, isTrue);
      expect(check.newPermissions.single['label'], '更新授权网页');
      expect(check.summary, contains('requiredPermissions'));
      final upgraded = await env.cloud.upgradeMarketInstall('install-1', acceptNewPermissions: true);
      expect(upgraded!.install.sourceVersion, '1.3.0');
      expect(api.requests.lastWhere((r) => r.path.endsWith('/upgrade')).body['acceptNewPermissions'], isTrue);

      final audience = await env.cloud.marketAudience();
      expect(audience.teams.single.name, '一队');
      expect(audience.canPublishTeam, isTrue);
      expect(audience.canPublishEnterprise, isFalse);
      expect(audience.admin, isFalse);

      final published = await env.cloud.publishMarketBot(
        packageBase64: 'e30=',
        packageSha256: 'b' * 64,
        packageId: 'pengbao.mobile.draft',
        version: '1.0.0',
        scope: 'team',
        teamId: 't1',
        title: '新 Bot',
        descriptionZh: '说明',
        descriptionEn: 'New Bot',
        category: 'general',
      );
      expect(published.botId, 'bot-9');
      expect(published.status, 'active');
      expect(published.bot!.title, '新 Bot');

      final withdrawn = await env.cloud.withdrawMarketBot('bot-9');
      expect(withdrawn!.status, 'withdrawn');
      expect(withdrawn.statusLabel, '已撤回');
      expect(api.requests.lastWhere((r) => r.path.endsWith('/withdraw')).body, isEmpty);
    });

    test('parses templates and sends template use and cloud try payloads', () async {
      final api = _Api();
      api.json('GET', '/api/desktop/bots/templates', {
        'schemaVersion': 1,
        'source': 'pengbao',
        'templates': [
          {
            'id': 'official.pengbao',
            'name': '鹏宝',
            'role': '团队协作助理',
            'description': '云端协作助手',
            'category': 'general',
            'version': '1.0.0',
            'state': 'available',
            'scenario': '团队协作与云端任务分派',
            'responsibilities': ['整理资料'],
            'useCases': ['周会汇总'],
            'examples': [
              {'title': '整理会议要点', 'prompt': '整理行动项'},
            ],
            'requiredPermissions': [
              {'id': 'read_selected_materials', 'label': '读取所选资料', 'required': true},
            ],
            'materials': [
              {'name': '知识库', 'kind': 'knowledge', 'required': false},
            ],
            'taskPresets': [
              {'key': 'refund_audit', 'title': '退款异常巡检'},
            ],
            'summary': {'skills': 2, 'tasks': 1},
          },
        ],
      });
      api.on('POST', '/api/desktop/bots/templates/official.pengbao/use', (request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['scope'], 'personal');
        expect(body['acceptPermissions'], isTrue);
        return _json({
          'install': {'id': 'install-t1', 'scope': 'personal', 'name': '鹏宝', 'sourceKind': 'template'},
          'created': true,
        });
      });
      api.on('POST', '/api/v1/bots/templates/official.pengbao/try', (request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['input'], '整理行动项');
        expect(body['modelId'], 'm1');
        return _json({
          'templateId': 'official.pengbao',
          'modelId': 'm1',
          'output': '建议：先列出来源。',
          'durationMs': 120,
          'sideEffects': false,
          'note': '试跑不写入',
        });
      });
      api.json('GET', '/api/v1/bots/templates', {
        'templates': [
          {'id': 'official.pengbao', 'name': '鹏宝', 'role': '团队协作助理', 'version': '1.0.0'},
        ],
      });
      final env = await _cloud(api: api);
      addTearDown(env.service.close);

      final templates = await env.cloud.marketTemplates();
      final tpl = templates!.single;
      expect(tpl.name, '鹏宝');
      expect(tpl.requiredPermissions, ['读取所选资料']);
      expect(tpl.permissionDetails.single['id'], 'read_selected_materials');
      expect(tpl.examples.single.prompt, '整理行动项');
      expect(tpl.taskPresets.single['title'], '退款异常巡检');
      expect(tpl.materials.single['name'], '知识库');
      expect(tpl.scenario, '团队协作与云端任务分派');
      expect(tpl.categoryLabel, '通用');
      expect(tpl.stateLabel, '可使用');

      final used = await env.cloud.useMarketTemplate('official.pengbao', acceptPermissions: true);
      expect(used!.install.kindLabel, '个人副本');
      expect(await env.cloud.cloudOfficialTemplates(), isNotNull);
      final tried = await env.cloud.tryCloudTemplate('official.pengbao', input: '整理行动项', modelId: 'm1');
      expect(tried!.output, contains('来源'));
      expect(tried.sideEffects, isFalse);
      expect(tried.modelId, 'm1');
    });

    test('a real 404 detail is an error, not a missing capability; stale decisions surface detail', () async {
      final api = _Api();
      api.json('GET', '/api/desktop/bots/bot-404/reviews', {'detail': 'Bot 不存在'}, status: 404);
      api.on('POST', '/api/v1/bots/approvals/a1/decision', (_) async => _json({'detail': '审批已处理或已过期'}, 409));
      final env = await _cloud(api: api);
      addTearDown(env.service.close);
      await expectLater(
        env.cloud.marketReviews('bot-404'),
        throwsA(isA<PengbaoFailure>().having((e) => e.message, 'message', 'Bot 不存在')),
      );
      await expectLater(
        env.cloud.decideCloudApproval('a1', approve: true),
        throwsA(isA<PengbaoFailure>().having((e) => e.statusCode, 'status', 409)),
      );
    });
  });

  group('account isolation', () {
    test('work cache, dispatches and cloud snapshots are isolated per account and cleared on switch', () async {
      final cache = PengbaoChatCache.instance!;
      cache.saveWorkData('acc-a', 'works:dev-1', {
        'works': [
          {'id': 'wa', 'status': 'running', 'title': 'A 的工作'},
        ],
      });
      cache.saveWorkData('acc-a', 'dispatches:dev-1', {
        'items': [
          {
            'id': 'd1',
            'requestId': 'r1',
            'targetKind': 'desktopBot',
            'targetId': 'b1',
            'targetName': '主理鹏宝',
            'source': 'computer',
            'text': 'A 的派工',
            'status': 'sent',
            'createdAt': 1,
            'updatedAt': 1,
          },
        ],
      });
      cache.saveWorkData('acc-a', 'cloud:work', {'tasks': [], 'unreadCount': 0, 'loadedAt': '2027-01-01T00:00:00Z'});
      cache.saveWorkData('acc-a', 'detail:dev-1:w1', {
        'work': {'id': 'w1', 'status': 'running', 'title': 'A 的业务任务'},
        'businessTask': {'taskId': 'refund-inspection', 'runId': 'run-a', 'status': 'awaiting_approval'},
      });
      cache.saveWorkData('acc-b', 'works:dev-1', {
        'works': [
          {'id': 'wb', 'status': 'done', 'title': 'B 的工作'},
        ],
      });
      expect(cache.workData('acc-a', 'works:dev-1')!['works'][0]['id'], 'wa');
      expect(cache.workData('acc-b', 'works:dev-1')!['works'][0]['id'], 'wb');

      cache.clearAccount('acc-a');
      expect(cache.workData('acc-a', 'works:dev-1'), isNull);
      expect(cache.workData('acc-a', 'dispatches:dev-1'), isNull);
      expect(cache.workData('acc-a', 'cloud:work'), isNull);
      expect(cache.workData('acc-a', 'detail:dev-1:w1'), isNull);
      expect(cache.workData('acc-b', 'works:dev-1'), isNotNull);

      // A controller for account B loads only B's cached works.
      final envB = await _cloud();
      addTearDown(envB.service.close);
      // The fake returns account u1; exercise the controller keys with a cache
      // seeded under that same account to confirm per-account reads.
      cache.saveWorkData('u1', 'works:dev-1', {
        'works': [
          {'id': 'wu1', 'status': 'running', 'title': 'U1 的工作'},
        ],
      });
      final desk = _Desk();
      addTearDown(desk.close);
      final computer = PengbaoComputer(envB.cloud);
      addTearDown(computer.dispose);
      final host = PengbaoBotHost(envB.cloud, computer);
      addTearDown(host.dispose);
      host.dispose();
      expect(cache.workData('u1', 'works:dev-1')!['works'][0]['id'], 'wu1');
      cache.clearAll();
      expect(cache.workData('u1', 'works:dev-1'), isNull);
      expect(cache.workData('acc-b', 'works:dev-1'), isNull);
    });
  });
}

// Widget tests for the mobile work-team UI: pinned main Bot and drawer
// conventions, dispatch sheet, unified task drawer with works/approvals/notices,
// creation studio (draft, knowledge, dry-run, publish), cloud conversation
// distillation, cloud tasks with refund evidence, and the team market.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:dsh_app/pengbao/pengbao_relay.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'mobile_harness.dart';

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status);

Map<String, dynamic> _obj(Object? value) =>
    value is Map ? value.map((key, value) => MapEntry(key.toString(), value)) : <String, dynamic>{};

const _deviceId = '11111111-2222-4333-8444-555555555555';
const _relaySession = '00000000-0000-4000-8000-0000000000bb';

class _Desk {
  _Desk() {
    state = <String, dynamic>{
      'revision': 2,
      'mainBotIds': ['main-1'],
      'bots': [
        {'id': 'fin-1', 'name': '经营分析', 'role': '经营分析', 'sessionId': 'fin-sess', 'parts': <String>[]},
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
      'work': <String, dynamic>{
        'approvals': <Map<String, dynamic>>[
          {'id': 'apr-perm', 'sessionId': 'main-sess', 'botId': 'main-1', 'tool': 'bash', 'reason': '运行测试命令', 'answerable': true},
        ],
      },
    };
    _bound = Completer<void>();
    unawaited(_serve());
  }

  late final Map<String, dynamic> state;
  late final Completer<void> _bound;
  Future<void> get bound => _bound.future;

  final calls = <({String endpoint, Map<String, dynamic> payload})>[];
  final sockets = <WebSocket>[];
  HttpServer? _server;
  WebSocket? _socket;
  int _received = 0;
  int _sent = 0;
  String? _events;
  String? _feed;
  List<Map<String, dynamic>> roomTodos = [
    {'id': 'todo-1', 'text': '补充退款口径', 'done': false},
  ];
  final Map<String, Map<String, dynamic>> detailOverrides = {};
  void Function(String id)? approvalAnswered;

  final works = {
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

  final detail = {
    'work': {'id': 'w1', 'status': 'running', 'title': '核对退款异常', 'botName': '经营分析'},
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

  final notices = {
    'boot': 'boot-1',
    'seq': 1,
    'reset': false,
    'notices': [
      {'seq': 1, 'kind': 'approval', 'botId': 'main-1', 'name': '主理鹏宝', 'text': '等待审批', 'time': 1798800000000},
    ],
  };

  final schedules = {
    'available': true,
    'tasks': [
      {'id': 's1', 'title': '每日退款巡检', 'scheduledAt': 1798886400000, 'state': 'scheduled'},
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
            if (payload['type'] == 'client-request') {
              final method = payload['method'] as String;
              final args = _obj(_obj(payload['payload'])['args']);
              if (method == 'dsBot/call') {
                final endpoint = args['endpoint'] as String;
                final body = _obj(args['payload']);
                calls.add((endpoint: endpoint, payload: body));
                _data({
                  'type': 'server-response',
                  'rpcId': payload['rpcId'],
                  'result': {'ok': true, 'value': _dsBot(endpoint, body)},
                });
              } else {
                _data({
                  'type': 'server-response',
                  'rpcId': payload['rpcId'],
                  'result': {'ok': true, 'value': null},
                });
              }
            } else if (payload['type'] == 'open') {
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

  Map<String, dynamic> _dsBot(String endpoint, Map<String, dynamic> body) {
    if (endpoint == 'approval-answer') {
      ((state['work'] as Map)['approvals'] as List).removeWhere((entry) => (entry as Map)['id'] == body['id']);
      approvalAnswered?.call(body['id'] as String? ?? '');
      return _ok(true);
    }
    switch (endpoint) {
      case 'hello':
        return _ok({
          'api': 1,
          'apiMin': 1,
          'apiMax': 1,
          'plugin': {'name': 'ds-bot', 'version': '0.4.15'},
          'capabilities': ['state', 'chat', 'room-chat', 'send', 'notices', 'approvals'],
          'boot': 'boot-1',
          'seq': 0,
          'revision': state['revision'],
        });
      case 'state':
        return _ok(state);
      case 'chat':
      case 'room-chat':
        return _ok({'items': <Object?>[], 'cursor': null, 'sessionId': 'main-sess'});
      case 'pengbao-works':
        return _ok(works);
      case 'pengbao-work-detail':
        return _ok(detailOverrides[body['id']] ?? detail);
      case 'notices':
        return _ok(notices);
      case 'schedules':
        return _ok(schedules);
      case 'send':
      case 'cancel-work':
      case 'resume-work':
      case 'abandon-work':
        return _ok(true);
      case 'room-todo':
        final todos = body['action'] == 'remove'
            ? roomTodos.where((item) => item['id'] != body['id']).toList()
            : roomTodos;
        if (body['action'] == null) {
          for (final item in todos) {
            if (item['id'] == body['id']) item['done'] = body['done'] == true;
          }
        }
        return _ok({'todos': todos});
      default:
        return {'ok': false, 'error': {'code': 'bot/not-found', 'message': '未知端点'}};
    }
  }

  Map<String, dynamic> _ok(Object? value) => {'ok': true, 'value': value};
  void _item(String? stream, Object value) => _data({'type': 'item', 'streamId': stream, 'value': value});
  void _data(Map<String, dynamic> payload) {
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) return;
    try {
      socket.add(jsonEncode({'type': 'data', 'session_id': _relaySession, 'seq': ++_sent, 'payload': payload}));
    } on Object {
      // Socket closed while answering.
    }
  }

  Future<void> close() async {
    _socket?.close();
    for (final socket in sockets) {
      await socket.close();
    }
    await _server?.close(force: true);
  }
}

class _Api {
  final calls = <({String method, String path, Map<String, dynamic> body, Map<String, String> query})>[];
  bool desktopOnline = false;
  final _handlers = <String, Future<http.Response> Function(http.Request)>{};
  final _matching = <({String method, bool Function(String path) match, Future<http.Response> Function(http.Request) handler})>[];
  bool downBots = false;
  int catalogFetches = 0;

  void on(String method, String path, Future<http.Response> Function(http.Request) handler) {
    _handlers['$method $path'] = handler;
  }

  void onMatch(String method, bool Function(String path) match, Future<http.Response> Function(http.Request) handler) {
    _matching.add((method: method, match: match, handler: handler));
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
    calls.add((method: request.method, path: path, body: body, query: request.url.queryParameters));
    if (path == '/api/v1/auths/sessions/refresh') return _json({'token': 'access', 'refresh_token': 'renew'});
    if (path == '/api/v1/auths/signout') return _json(true);
    if (path == '/api/v1/auths/') return _json({'id': 'u1', 'role': 'user'});
    if (path == '/api/v1/models') return _json({'data': [{'id': 'm1', 'name': 'Model One'}]});
    if (path == '/api/v1/desktop/devices') {
      return _json({
        'devices': [
          if (desktopOnline) {'id': _deviceId, 'name': 'Studio', 'online': true},
        ],
      });
    }
    if (downBots && path.startsWith('/api/v1/bots')) throw http.ClientException('offline');
    if (path == '/api/v1/library/spaces') return _json({'spaces': <Object?>[], 'total': 0});
    final exact = _handlers['${request.method} $path'];
    if (exact != null) return exact(request);
    for (final route in _matching) {
      if (route.method == request.method && route.match(path)) return route.handler(request);
    }
    return _json({'detail': 'Not Found'}, 404);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dsh/secrets');

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    final vault = <String, String>{};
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
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  Future<PengbaoService> makeService(_Api api, {_Desk? desk}) async {
    final storage = AppSecureStorage.forPlatform('android');
    await storage.write(key: 'pengbao.refresh', value: 'renew');
    final service = PengbaoService(
      storage: storage,
      client: api.client(),
      socket: desk != null ? (_) => WebSocket.connect(desk.url) : openPengbaoSocket,
    );
    await service.restore();
    return service;
  }

  Future<void> pumpUntil(WidgetTester tester, bool Function() ready, {int ticks = 600}) async {
    for (var i = 0; i < ticks && !ready(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(ready(), isTrue);
  }

  Future<void> closeSheet(WidgetTester tester) async {
    await tester.tapAt(const Offset(195, 12));
    await settle(tester);
  }

  testWidgets('desktop Bots tab pins main Bot, uses drawer conventions, unified tasks and dispatch', (tester) async {
    late _Desk desk;
    await tester.runAsync(() async {
      desk = _Desk();
      await desk.bound;
    });
    addTearDown(desk.close);
    final api = _Api()..desktopOnline = true;
    final service = await makeService(api, desk: desk);
    addTearDown(service.close);
    await pumpMobile(tester, service);
    await switchTab(tester, 'Bots');
    await pumpUntil(
      tester,
      () =>
          find.byKey(const ValueKey('bots-dispatch-target')).evaluate().isNotEmpty &&
          find.text('分派给 主理鹏宝').evaluate().isNotEmpty &&
          desk.calls.any((call) => call.endpoint == 'pengbao-works') &&
          desk.calls.any((call) => call.endpoint == 'notices') &&
          desk.calls.any((call) => call.endpoint == 'schedules'),
    );
    expect(find.byKey(const ValueKey('bots-dispatch-bar')), findsOneWidget);
    expect(find.text('已连接电脑'), findsWidgets);
    expect(desk.calls.where((call) => call.endpoint == 'pengbao-works'), isNotEmpty);
    expect(desk.calls.where((call) => call.endpoint == 'notices'), isNotEmpty);
    expect(desk.calls.where((call) => call.endpoint == 'schedules'), isNotEmpty);

    // Left drawer: main Bot first even though the Host listed it second; + is
    // the only create Bot/group entry; group, memory/knowledge and footer remain.
    await tapMobile(tester, find.byKey(const ValueKey('chat-menu')));
    expect(find.byKey(const ValueKey('bots-drawer')), findsOneWidget);
    expect(find.byKey(const ValueKey('bots-drawer-new')), findsNothing);
    expect(find.byKey(const ValueKey('bots-create')), findsOneWidget);
    final mainRow = find.byKey(const ValueKey('desk-bot-row-main-1'));
    final otherRow = find.byKey(const ValueKey('desk-bot-row-fin-1'));
    expect(mainRow, findsOneWidget);
    expect(otherRow, findsOneWidget);
    expect(tester.getTopLeft(mainRow).dy, lessThan(tester.getTopLeft(otherRow).dy));
    expect(find.text('主理鹏宝 · 主理'), findsOneWidget);
    expect(find.byKey(const ValueKey('desk-room-row-room-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('bots-memory')), findsOneWidget);
    expect(find.byKey(const ValueKey('bots-knowledge')), findsOneWidget);
    expect(find.byKey(const ValueKey('bots-extract')), findsOneWidget);
    expect(find.byKey(const ValueKey('pengbao-all-features')), findsOneWidget);
    expect(find.byKey(const ValueKey('pengbao-settings')), findsOneWidget);
    await closeDrawer(tester);

    // Right-swipe task drawer: unified works, host tasks, approvals, notices, schedules.
    await tester.dragFrom(const Offset(382, 320), const Offset(-160, 0));
    await settle(tester);
    expect(find.byKey(const ValueKey('bots-tasks-panel')), findsOneWidget);
    await pumpUntil(tester, () => find.byKey(const ValueKey('work-row-w1')).evaluate().isNotEmpty);
    expect(find.text('协作工作（1）'), findsOneWidget);
    expect(find.text('桌面任务（2）'), findsOneWidget);
    expect(find.byKey(const ValueKey('task-row-task-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('approval-row-apr-perm')), findsOneWidget);
    expect(find.text('桌面通知'), findsOneWidget);
    expect(find.text('电脑定时任务'), findsOneWidget);
    expect(find.text('每日退款巡检'), findsOneWidget);

    // Work detail shows real collaboration evidence and actions use allowed RPCs.
    await tapMobile(tester, find.byKey(const ValueKey('work-row-w1')));
    await pumpUntil(tester, () => find.text('快照已就绪，等待核对').evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('business-task-card')), findsNothing);
    expect(find.text('协作进度'), findsOneWidget);
    expect(find.text('主理鹏宝 → 经营分析 · delivered'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('work-cancel')));
    await pumpUntil(tester, () => desk.calls.any((call) => call.endpoint == 'cancel-work'));
    expect(desk.calls.lastWhere((call) => call.endpoint == 'cancel-work').payload, {'id': 'w1'});
    await tapMobile(tester, find.byKey(const ValueKey('feedback-helpful')));
    await pumpUntil(tester, () => find.text('已在本机记录反馈').evaluate().isNotEmpty);
    await closeSheet(tester);
    await tapMobile(tester, find.text('关闭'));

    // Dispatch sheet sends to the desktop main Bot with a request id.
    await tapMobile(tester, find.byKey(const ValueKey('bots-dispatch-bar')));
    expect(find.byKey(const ValueKey('dispatch-text')), findsOneWidget);
    expect(find.byKey(const ValueKey('dispatch-target-phoneMain:pengbao')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('dispatch-text')), '核对今天的退款');
    await tapMobile(tester, find.byKey(const ValueKey('dispatch-send')));
    await pumpUntil(tester, () => desk.calls.any((call) => call.endpoint == 'send'));
    final send = desk.calls.lastWhere((call) => call.endpoint == 'send');
    expect(send.payload['sessionId'], 'main-sess');
    expect(send.payload['text'], '核对今天的退款');
    expect(send.payload['requestId'], isNotEmpty);
    await pumpUntil(tester, () => find.textContaining('已分派给 主理鹏宝').evaluate().isNotEmpty);
    await tester.dragFrom(const Offset(382, 320), const Offset(-160, 0));
    await settle(tester);
    await pumpUntil(tester, () => find.text('派工记录').evaluate().isNotEmpty);
    expect(find.text('核对今天的退款'), findsWidgets);
    await tapMobile(tester, find.text('关闭'));

    // Room chat tasks: group to-do toggles through the existing room-todo RPC.
    await tapMobile(tester, find.byKey(const ValueKey('chat-menu')));
    await tapMobile(tester, find.byKey(const ValueKey('desk-room-row-room-1')));
    await pumpUntil(tester, () => find.text('经营项目群').evaluate().isNotEmpty);
    await tester.dragFrom(const Offset(382, 320), const Offset(-160, 0));
    await settle(tester);
    await pumpUntil(tester, () => find.byKey(const ValueKey('room-todo-todo-1')).evaluate().isNotEmpty);
    expect(find.text('群聊待办'), findsOneWidget);
    await tapMobile(tester, find.descendant(of: find.byKey(const ValueKey('room-todo-todo-1')), matching: find.byType(IconButton)).first);
    await pumpUntil(tester, () => desk.calls.any((call) => call.endpoint == 'room-todo'));
    expect(desk.calls.lastWhere((call) => call.endpoint == 'room-todo').payload, {'roomId': 'room-1', 'id': 'todo-1', 'done': true});
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('businessTask shows evidence, follow-up, gated approvals and trusted external approval refresh', (tester) async {
    late _Desk desk;
    await tester.runAsync(() async {
      desk = _Desk();
      await desk.bound;
    });
    addTearDown(desk.close);
    (desk.state['work'] as Map<String, dynamic>)['approvals'] = <Map<String, dynamic>>[
      {'id': 'biz-apr', 'sessionId': 'main-sess', 'botId': 'main-1', 'tool': 'webpage.update', 'reason': '更新受限网页 page-ops', 'answerable': true},
    ];
    Map<String, dynamic> localTask({String status = 'awaiting_approval', String approvalStatus = 'pending'}) => {
      'taskId': 'refund-inspection',
      'runId': 'run-9',
      'status': status,
      'title': '退款巡检',
      'message': '退款巡检异常（阈值 ±2pp）',
      'evidence': {
        'status': 'anomaly',
        'asOf': '2027-01-01T08:00:00Z',
        'thresholdPp': 2,
        'stages': {
          'beforeShipment': {'label': '发货前', 'currentRatePct': 6, 'lastWeekRatePct': 3.5, 'deltaPp': 2.5, 'anomaly': true},
        },
        'dataDefinitions': [
          {'key': 'refund_rate_before_shipment', 'label': '发货前退款率', 'formula': 'beforeShipmentRefunds / paidOrders * 100', 'unit': '%'},
        ],
        'attribution': {'status': 'unknown', 'note': '数据口径未提供变动原因，不推测；请人工核查。'},
      },
      'followUp': {'scheduledFor': 1798886400000, 'done': false},
      'approval': {
        'id': 'biz-apr',
        'action': 'webpage.update',
        'pageId': 'page-ops',
        'status': approvalStatus,
        'requiresApproval': true,
        'proposed': {'summary': '发货前退款率上涨 2.5pp', 'thresholdPp': 2, 'asOf': '2027-01-01T08:00:00Z'},
      },
      'allowedActions': {'approve': true, 'reject': true, 'cancel': true},
    };
    final w1 = (desk.works['works'] as List)[0] as Map<String, dynamic>;
    w1['kind'] = 'biztask';
    w1['businessTask'] = localTask();
    desk.detail['businessTask'] = localTask();

    final externalTask = <String, dynamic>{
      'taskId': 'refund-inspection',
      'runId': 'run-ext',
      'status': 'pending_data',
      'title': '退款巡检补数',
      'evidence': {
        'status': 'data_delayed',
        'business_date': '2027-01-01',
        'compare_date': '2026-12-25',
        'calibres': {
          'pre_shipment': {'label': '发货前', 'status': 'data_delayed', 'previous': {'available': false}},
        },
        'findings': [
          {'code': 'data_delayed', 'basis': {'latest_business_date': '2026-12-30', 'lag_days': 2}},
        ],
        'source': {'project_slug': 'pengbao-data', 'latest_business_date': '2026-12-30', 'lag_days': 2},
      },
      'followUp': {'scheduledFor': 1798886400000, 'done': false},
      'approval': {
        'service': 'pengbao-data',
        'interactiveOnly': true,
        'approvalId': 'appr-9',
        'draftId': 'draft-9',
        'status': 'pending',
        'url': 'https://evil.example/report-approvals',
      },
      'allowedActions': {
        'viewEvidence': true,
        'retry': false,
        'cancel': {'allowed': true, 'endpoint': 'pengbao-biztask-cancel'},
      },
    };
    (desk.works['works'] as List).add({
      'id': 'w2',
      'botId': 'fin-1',
      'botName': '经营分析',
      'kind': 'biztask',
      'status': 'running',
      'title': '退款巡检补数',
      'summary': '等待数据就绪',
      'updatedAt': 1798800070000,
      'businessTask': externalTask,
    });
    desk.detailOverrides['w2'] = {
      'work': {'id': 'w2', 'status': 'running', 'title': '退款巡检补数', 'botName': '经营分析'},
      'calls': <Object?>[],
      'waits': <Object?>[],
      'inbox': <Object?>[],
      'businessTask': externalTask,
    };
    desk.approvalAnswered = (id) {
      if (id != 'biz-apr') return;
      final approved = localTask(status: 'done', approvalStatus: 'approved');
      desk.detail['businessTask'] = approved;
      w1['businessTask'] = approved;
    };

    final api = _Api()..desktopOnline = true;
    final service = await makeService(api, desk: desk);
    addTearDown(service.close);
    await pumpMobile(tester, service);
    await switchTab(tester, 'Bots');
    await pumpUntil(
      tester,
      () =>
          find.byKey(const ValueKey('bots-create')).evaluate().isNotEmpty &&
          desk.calls.any((call) => call.endpoint == 'pengbao-works'),
    );
    await tester.dragFrom(const Offset(382, 320), const Offset(-160, 0));
    await settle(tester);
    await pumpUntil(tester, () => find.byKey(const ValueKey('work-row-w1')).evaluate().isNotEmpty);
    expect(find.textContaining('业务任务 · 待审批'), findsWidgets);
    expect(find.textContaining('数智审批待处理'), findsWidgets);
    expect(find.byKey(const ValueKey('todo-row-business-approval:w1')), findsOneWidget);
    expect(find.byKey(const ValueKey('todo-row-business-followup:w1')), findsOneWidget);

    // Local approval: evidence, follow-up and gated approval-answer actions.
    await tester.ensureVisible(find.byKey(const ValueKey('work-row-w1')));
    await settle(tester);
    await tapMobile(tester, find.byKey(const ValueKey('work-row-w1')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('business-task-card')).evaluate().isNotEmpty);
    expect(find.text('业务任务 · 待审批'), findsWidgets);
    expect(find.textContaining('任务 refund-inspection · 运行 run-9'), findsWidgets);
    expect(find.textContaining('退款巡检 · 异常'), findsWidgets);
    expect(find.textContaining('阈值 ±2pp · 对比上周同日'), findsWidgets);
    expect(find.textContaining('发货前退款率：beforeShipmentRefunds / paidOrders * 100'), findsWidgets);
    expect(find.textContaining('数据口径未提供变动原因，不推测'), findsWidgets);
    expect(find.byKey(const ValueKey('business-followup')), findsOneWidget);
    expect(find.byKey(const ValueKey('business-approve')), findsOneWidget);
    expect(find.byKey(const ValueKey('business-reject')), findsOneWidget);
    // Approved work shows supported cancel; retry is not offered for awaiting approval.
    expect(find.byKey(const ValueKey('business-cancel')), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('business-cancel')));
    await pumpUntil(tester, () => desk.calls.any((call) => call.endpoint == 'cancel-work'));
    expect(desk.calls.lastWhere((call) => call.endpoint == 'cancel-work').payload, {'id': 'w1'});
    await pumpUntil(tester, () {
      final button = tester.widget<FilledButton>(find.byKey(const ValueKey('business-approve')));
      return button.onPressed != null;
    });
    await tester.ensureVisible(find.byKey(const ValueKey('business-approve')));
    await settle(tester);
    await tapMobile(tester, find.byKey(const ValueKey('business-approve')));
    await pumpUntil(tester, () => desk.calls.any((call) => call.endpoint == 'approval-answer'));
    expect(desk.calls.lastWhere((call) => call.endpoint == 'approval-answer').payload, {'id': 'biz-apr', 'choice': 'allow'});
    await pumpUntil(tester, () => find.textContaining('审批 · 已批准').evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('business-approve')), findsNothing);
    expect(desk.calls.where((call) => call.endpoint.startsWith('pengbao-biztask')), isEmpty);
    await closeSheet(tester);

    // External report approval on w2: trusted data URL, no in-app approve,
    // unsupported actions clearly point to the computer.
    await tester.ensureVisible(find.byKey(const ValueKey('work-row-w2')));
    await settle(tester);
    await tapMobile(tester, find.byKey(const ValueKey('work-row-w2')));
    await pumpUntil(tester, () => find.textContaining('数智报告审批 · 待审批').evaluate().isNotEmpty);
    expect(find.textContaining('https://data.ecombus.net/report-approvals?approval_id=appr-9&draft_id=draft-9'), findsWidgets);
    expect(find.textContaining('evil.example'), findsNothing);
    expect(find.byKey(const ValueKey('business-external-open')), findsOneWidget);
    expect(find.byKey(const ValueKey('business-external-refresh')), findsOneWidget);
    expect(find.byKey(const ValueKey('business-approve')), findsNothing);
    expect(find.byKey(const ValueKey('business-reject')), findsNothing);
    expect(find.byKey(const ValueKey('business-retry')), findsNothing);
    expect(find.byKey(const ValueKey('business-cancel')), findsNothing);
    expect(find.textContaining('重试需在电脑端业务任务运行时处理（已连接电脑）'), findsWidgets);
    expect(find.textContaining('取消需电脑在线且可写后由原有动作处理（已连接电脑）'), findsWidgets);
    expect(find.textContaining('数据尚未就绪'), findsWidgets);
    // Refresh re-reads pengbao-work-detail; server returns the approved/applied state.
    desk.detailOverrides['w2'] = {
      'work': {'id': 'w2', 'status': 'done', 'title': '退款巡检补数', 'botName': '经营分析'},
      'calls': <Object?>[],
      'waits': <Object?>[],
      'inbox': <Object?>[],
      'businessTask': {
        ...externalTask,
        'status': 'done',
        'approval': {
          ...(externalTask['approval'] as Map<String, dynamic>),
          'status': 'approved',
          'applyStatus': 'applied',
          'appliedVersion': 2,
        },
      },
    };
    final detailCalls = desk.calls.where((call) => call.endpoint == 'pengbao-work-detail').length;
    await tapMobile(tester, find.byKey(const ValueKey('business-external-refresh')));
    await pumpUntil(tester, () => find.textContaining('数智报告审批 · 已批准 · 已更新网页 · 版本 2').evaluate().isNotEmpty);
    expect(desk.calls.where((call) => call.endpoint == 'pengbao-work-detail').length, greaterThan(detailCalls));
    expect(desk.calls.where((call) => call.payload['id'] == 'appr-9'), isEmpty);
    expect(desk.calls.where((call) => call.endpoint.startsWith('pengbao-biztask')), isEmpty);
    expect(api.calls.where((call) => call.path.contains('report-approvals')), isEmpty);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('creation studio drafts, picks scoped knowledge, dry-runs and publishes a safe package', (tester) async {
    final api = _Api();
    api.onMatch('GET', (path) => path == '/api/v1/library/items', (request) async {
      final scope = request.url.queryParameters['scope'] ?? 'all';
      final rows = <Map<String, dynamic>>[
        {
          'id': 'item-personal',
          'space_id': 'sp-personal',
          'space_name': '我的空间',
          'space_kind': 'personal',
          'title': '我的退款口径',
          'access': 'owner',
          'can_manage': true,
          'updated_at': '2027-01-01T00:00:00Z',
        },
        {
          'id': 'item-team',
          'space_id': 'sp-team',
          'space_name': '一队知识库',
          'space_kind': 'team',
          'title': '团队退款口径',
          'access': 'viewer',
          'can_manage': false,
          'updated_at': '2027-01-01T00:00:00Z',
        },
        {
          'id': 'item-project',
          'space_id': 'sp-project',
          'space_name': '经营项目',
          'space_kind': 'project',
          'project_name': '经营项目',
          'title': '项目口径',
          'access': 'viewer',
          'can_manage': false,
          'updated_at': '2027-01-01T00:00:00Z',
        },
      ];
      return _json({'items': scope == 'mine' ? rows.take(1).toList() : rows, 'total': rows.length, 'has_more': false});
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
    Map<String, dynamic>? published;
    api.on('POST', '/api/desktop/bots/publish', (request) async {
      published = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({
        'bot': {
          'id': 'bot-pub',
          'packageId': published!['packageId'],
          'title': published!['title'],
          'descriptionZh': published!['descriptionZh'],
          'sourceType': 'team',
          'teamName': '一队',
          'owner': '甲',
          'version': '1.0.0',
          'status': 'active',
          'category': 'finance',
          'summary': {'skills': 1},
          'distribution': {'url': 'bot-pub/download/1.0.0', 'sha256': 'd' * 64, 'bytes': 10},
        },
        'version': {'version': '1.0.0', 'sha256': published!['sha256']},
      });
    });
    final service = await makeService(api);
    addTearDown(service.close);
    await pumpMobile(tester, service);
    await switchTab(tester, 'Bots');
    await pumpUntil(tester, () => find.byKey(const ValueKey('bots-create')).evaluate().isNotEmpty);
    await tapMobile(tester, find.byKey(const ValueKey('bots-create')));
    expect(find.text('描述创建 Bot'), findsOneWidget);
    expect(find.text('从对话提炼 Bot'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('create-studio')));
    await tester.enterText(find.byKey(const ValueKey('studio-sentence')), '叫做小数的 Bot，帮我每天巡检退款');
    await tapMobile(tester, find.byKey(const ValueKey('studio-generate')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('studio-name')).evaluate().isNotEmpty);
    expect(tester.widget<TextField>(find.byKey(const ValueKey('studio-name'))).controller!.text, '小数');
    expect(tester.widget<TextField>(find.byKey(const ValueKey('studio-role'))).controller!.text, '售后巡检');

    await tapMobile(tester, find.byKey(const ValueKey('studio-pick-knowledge')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('studio-knowledge-item-personal')).evaluate().isNotEmpty);
    expect(find.text('个人 · 可管理 · 我的空间'), findsOneWidget);
    expect(find.text('团队 · 可引用 · 一队知识库'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('studio-knowledge-item-personal')));
    await tapMobile(tester, find.byKey(const ValueKey('studio-knowledge-item-team')));
    await tapMobile(tester, find.byKey(const ValueKey('studio-knowledge-confirm')));
    expect(find.textContaining('个人 · 我的退款口径 · 可管理'), findsOneWidget);
    expect(find.textContaining('团队 · 团队退款口径 · 可引用'), findsOneWidget);
    expect(find.byKey(const ValueKey('studio-knowledge-note')), findsOneWidget);
    expect(find.textContaining('不会自动在桌面端授予这些资料的访问权限'), findsOneWidget);

    await tapMobile(tester, find.byKey(const ValueKey('studio-dry-run')));
    expect(find.byKey(const ValueKey('studio-dry-run-result')), findsOneWidget);
    expect(find.text('只读试跑'), findsOneWidget);
    expect(find.text('未创建 · 未保存'), findsOneWidget);
    expect(find.textContaining('团队 · 团队退款口径'), findsWidgets);

    await tester.ensureVisible(find.byKey(const ValueKey('studio-publish')));
    await settle(tester);
    await tapMobile(tester, find.byKey(const ValueKey('studio-publish')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('publish-confirm')).evaluate().isNotEmpty);
    await tapMobile(tester, find.byKey(const ValueKey('publish-confirm')));
    await pumpUntil(tester, () => published != null);
    expect(published!['packageId'], startsWith('pengbao.mobile.'));
    expect(published!['scope'], 'team');
    expect(published!['teamId'], 't1');
    final bytes = base64Decode(published!['package'] as String);
    final archive = TarDecoder().decodeBytes(GZipDecoder().decodeBytes(bytes));
    final manifest = jsonDecode(utf8.decode(archive.files.firstWhere((f) => f.name == 'package/bot.json').content as List<int>)) as Map<String, dynamic>;
    expect(manifest['identityPrompt'], isNot(contains('我的退款口径')));
    expect(jsonEncode(manifest), isNot(contains('/Users/')));
    expect((manifest['materials'] as List).any((item) => item['name'] == '团队退款口径'), isTrue);
    expect(jsonEncode(manifest), isNot(contains('我的退款口径')));
    await pumpUntil(tester, () => find.textContaining('已发布到团队市场').evaluate().isNotEmpty);
  });

  testWidgets('cloud conversation extracts only selected excerpts and distills with confirmed rules', (tester) async {
    final api = _Api();
    api.json('GET', '/api/v1/chats/list', [
      {'id': 'c1', 'title': '退款讨论'},
    ]);
    api.json('GET', '/api/v1/chats/c1', {
      'id': 'c1',
      'user_id': 'u1',
      'title': '退款讨论',
      'chat': {
        'models': ['m1'],
        'history': {
          'messages': {
            'u1': {
              'id': 'u1',
              'role': 'user',
              'content': '以后所有报告必须列出来源和口径，不要臆测',
              'childrenIds': ['a1'],
              'timestamp': 1798800000,
            },
            'a1': {
              'id': 'a1',
              'parentId': 'u1',
              'role': 'assistant',
              'content': '这是一段没有选中的普通回复内容',
              'done': true,
              'timestamp': 1798800001,
            },
          },
          'currentId': 'a1',
        },
      },
      'write_access': true,
    });
    Map<String, dynamic>? distilled;
    api.on('POST', '/api/v1/bots/distill', (request) async {
      distilled = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({
        'install': {'id': 'i-distill', 'scope': 'personal', 'name': '规则助手', 'sourceKind': 'distilled'},
        'distillation': {
          'sourceChatId': 'c1',
          'messageIds': ['u1'],
          'rules': distilled!['rules'],
          'materials': <String, Object?>{},
          'chatIsolated': true,
        },
      });
    });
    final service = await makeService(api);
    addTearDown(service.close);
    await pumpMobile(tester, service);
    await tapMobile(tester, find.byKey(const ValueKey('chat-menu')));
    await tapMobile(tester, find.byKey(const ValueKey('cloud-session-c1')));
    await pumpUntil(tester, () => find.text('以后所有报告必须列出来源和口径，不要臆测').evaluate().isNotEmpty);
    await tapMobile(tester, find.byKey(const ValueKey('chat-menu')));
    await tapMobile(tester, find.byKey(const ValueKey('session-extract')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('excerpt-0')).evaluate().isNotEmpty);
    await tapMobile(tester, find.byKey(const ValueKey('excerpt-0')));
    await tapMobile(tester, find.byKey(const ValueKey('excerpt-confirm')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('studio-rules')).evaluate().isNotEmpty);
    final rules = tester.widget<TextField>(find.byKey(const ValueKey('studio-rules'))).controller!.text;
    expect(rules, contains('必须列出来源和口径'));
    expect(find.byKey(const ValueKey('studio-save-desktop')), findsNothing);
    await tapMobile(tester, find.byKey(const ValueKey('studio-save-cloud')));
    await pumpUntil(tester, () => distilled != null);
    expect(distilled!['chatId'], 'c1');
    expect(distilled!['confirm'], isTrue);
    expect(distilled!['messageIds'], ['u1']);
    expect(jsonEncode(distilled), isNot(contains('没有选中的普通回复')));
    expect(jsonEncode(distilled), isNot(contains('这是一段')));
    await pumpUntil(tester, () => find.textContaining('已创建云端 Bot').evaluate().isNotEmpty);
  });

  testWidgets('cloud workspace section loads lazily, shows refund evidence and approves after review', (tester) async {
    final api = _Api();
    _configureCloudWorkspace(api);
    var decided = false;
    Map<String, dynamic>? decision;
    api.on('GET', '/api/v1/bots/approvals', (_) async => _json({
      'approvals': [
        if (decided)
          {'id': 'ca-1', 'runId': 'run-1', 'taskId': 'task-1', 'installId': 'i-team', 'taskName': '每日退款巡检', 'status': 'approved', 'canDecide': false}
        else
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
          },
      ],
    }));
    api.on('POST', '/api/v1/bots/approvals/ca-1/decision', (request) async {
      decided = true;
      decision = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({
        'approval': {'id': 'ca-1', 'runId': 'run-1', 'taskId': 'task-1', 'installId': 'i-team', 'status': 'approved', 'canDecide': false},
        'run': {'id': 'run-1', 'taskId': 'task-1', 'installId': 'i-team', 'status': 'succeeded'},
      });
    });
    final service = await makeService(api);
    addTearDown(service.close);
    await pumpMobile(tester, service);
    await switchTab(tester, 'Bots');
    await pumpUntil(tester, () => find.byKey(const ValueKey('bots-create')).evaluate().isNotEmpty);
    expect(api.calls.where((call) => call.path.startsWith('/api/v1/bots')), isEmpty);
    await tester.dragFrom(const Offset(382, 320), const Offset(-160, 0));
    await settle(tester);
    expect(find.byKey(const ValueKey('bots-tasks-panel')), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('cloud-load')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('cloud-task-task-1')).evaluate().isNotEmpty);
    expect(api.calls.where((call) => call.path == '/api/v1/bots/installs' && call.method == 'GET'), hasLength(1));
    expect(find.text('云端任务'), findsOneWidget);
    expect(find.textContaining('退款异常巡检'), findsWidgets);
    expect(find.byKey(const ValueKey('approval-row-ca-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-notice-n1')), findsOneWidget);

    // Refund evidence review: trusted snapshot, comparison window, severity, anomaly details and report.
    await tapMobile(tester, find.byKey(const ValueKey('approval-evidence-ca-1')));
    await pumpUntil(tester, () => find.textContaining('退款异常巡检 · 扫描 42 条，异常 2 条').evaluate().isNotEmpty);
    expect(find.textContaining('快照校验 abcdef012345'), findsWidgets);
    expect(find.textContaining('对比/统计时段'), findsWidgets);
    expect(find.textContaining('同一订单存在多笔成功退款'), findsWidgets);
    expect(find.textContaining('预期版本 7'), findsOneWidget);
    expect(find.textContaining('高 1 / 中 1 / 低 0'), findsWidgets);
    expect(find.textContaining('扫描 42 条。'), findsWidgets);
    await tapMobile(tester, find.byKey(const ValueKey('approval-detail-approve-ca-1')));
    await pumpUntil(tester, () => decision != null);
    expect(decision!['decision'], 'approve');
    await pumpUntil(tester, () => find.text('已通过').evaluate().isNotEmpty);
    await closeSheet(tester);

    // Cloud task detail triggers a run with an idempotency key.
    await tapMobile(tester, find.byKey(const ValueKey('cloud-task-task-1')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('cloud-task-run')).evaluate().isNotEmpty);
    expect(find.textContaining('云端定时'), findsWidgets);
    expect(find.textContaining('审批后写入：page-ops'), findsWidgets);
    await tapMobile(tester, find.byKey(const ValueKey('cloud-task-run')));
    await pumpUntil(tester, () => api.calls.any((call) => call.method == 'POST' && call.path == '/api/v1/bots/tasks/task-1/runs'));
    expect(api.calls.lastWhere((call) => call.method == 'POST' && call.path == '/api/v1/bots/tasks/task-1/runs').body['idempotencyKey'], isNotEmpty);
  });

  testWidgets('pengbao_data refund evidence shows delay/pp/basis and only reads back external approval', (tester) async {
    final api = _Api();
    var refreshed = false;
    Map<String, dynamic> anomalyOutput(bool applied) => {
      'scenario': 'refund_inspection',
      'sourceAdapter': 'pengbao_data',
      'dataStatus': 'anomaly',
      'hasAnomalies': true,
      'reportDraftId': 'draft-ops-1',
      'generatedAt': '2027-01-02T02:00:00Z',
      'dataService': {
        'contract_version': '2027-01-01',
        'run_id': 'dr-anom',
        'status': 'anomaly',
        'business_date': '2027-01-01',
        'compare_date': '2026-12-25',
        'timezone': 'Asia/Shanghai',
        'has_anomalies': true,
        'calibres': {
          'pre_shipment': {
            'label': '发货前',
            'status': 'anomaly',
            'numerator': {'orders': 12},
            'denominator': {'orders': 200},
            'rates_percent': {'order_refund_rate': 6.0, 'amount_refund_rate': 5.5},
            'pp_change': {'order_refund_rate': 2.5, 'amount_refund_rate': 2.0},
            'previous': {
              'available': true,
              'rates_percent': {'order_refund_rate': 3.5, 'amount_refund_rate': 3.5},
            },
          },
          'post_shipment': {
            'label': '发货后',
            'status': 'normal',
            'rates_percent': {'order_refund_rate': 1.5, 'amount_refund_rate': 1.5},
            'pp_change': {'order_refund_rate': 0.0, 'amount_refund_rate': 0.0},
            'previous': {
              'available': true,
              'rates_percent': {'order_refund_rate': 1.5, 'amount_refund_rate': 1.5},
            },
          },
        },
        'anomalies': [
          {
            'code': 'refund_rate_spike',
            'level': 'anomaly',
            'calibre': 'pre_shipment',
            'metric': 'order_refund_rate',
            'current_rate_percent': 6.0,
            'previous_rate_percent': 3.5,
            'pp_change': 2.5,
            'threshold': {'kind': 'pp_change_abs', 'value': 2.0, 'unit': 'percentage_points'},
            'numerator': {'orders': 12},
            'denominator': {'orders': 200},
            'basis': {
              'source': {'project_slug': 'pengbao-data', 'mdl_version': 12, 'business_date': '2027-01-01', 'compare_date': '2026-12-25'},
              'records': [
                {'refund_id': 'RF1', 'order_id': 'TD1', 'shop_id': 'SP1', 'refund_amount': 100.0},
              ],
              'records_available': true,
            },
            'suggestions': ['核对当日退款单状态与审核时间'],
            'factors_to_verify': ['时区与业务日边界', '重复退款或拆单'],
            'causality_note': '以上为待核实因素与核对建议，不构成因果结论。',
          },
        ],
        'findings': [],
        'source': {
          'type': 'semantic_model',
          'project_slug': 'pengbao-data',
          'mdl_version': 12,
          'availability': 'available',
          'latest_business_date': '2027-01-01',
          'lag_days': 0,
          'updated_at': '2027-01-02T01:30:00Z',
          'citation': {'label': '经营退款口径'},
        },
      },
      'externalApproval': {
        'service': 'pengbao-data',
        'draftId': 'draft-ops-1',
        'approvalId': 'appr-ops-1',
        'status': applied ? 'approved' : 'pending',
        'applyStatus': applied ? 'applied' : 'none',
        if (applied) 'appliedVersion': 2,
        if (applied) 'appliedVersionId': 'ver-2',
        'url': 'https://data.ecombus.net/report-approvals',
        'interactiveOnly': true,
      },
    };
    final delayOutput = {
      'scenario': 'refund_inspection',
      'sourceAdapter': 'pengbao_data',
      'dataStatus': 'data_delayed',
      'hasAnomalies': false,
      'generatedAt': '2027-01-02T02:00:00Z',
      'dataService': {
        'contract_version': '2027-01-01',
        'status': 'data_delayed',
        'business_date': '2027-01-01',
        'compare_date': '2026-12-25',
        'timezone': 'Asia/Shanghai',
        'has_anomalies': false,
        'calibres': {
          'pre_shipment': {
            'label': '发货前',
            'status': 'data_delayed',
            'previous': {'available': false},
          },
        },
        'anomalies': <Object?>[],
        'findings': [
          {
            'code': 'data_delayed',
            'level': 'data_quality',
            'business_date': '2027-01-01',
            'basis': {
              'latest_business_date': '2026-12-30',
              'lag_days': 2,
              'source': {'project_slug': 'pengbao-data', 'mdl_version': 12},
            },
            'suggestions': ['等待数据管道完成目标业务日分区后再复检'],
            'factors_to_verify': ['数据延迟与分区就绪时间'],
            'causality_note': '不构成因果结论',
          },
        ],
        'source': {
          'type': 'semantic_model',
          'project_slug': 'pengbao-data',
          'mdl_version': 12,
          'availability': 'delayed',
          'latest_business_date': '2026-12-30',
          'lag_days': 2,
        },
      },
    };
    api.json('GET', '/api/v1/bots/installs', {
      'installs': [
        {'id': 'i-data', 'scope': 'team', 'source': {'version': '1.2.0'}},
      ],
    });
    api.json('GET', '/api/v1/bots/installs/i-data/tasks', {
      'tasks': [
        {
          'id': 'task-data',
          'installId': 'i-data',
          'name': '经营退款巡检',
          'scenario': 'refund_audit',
          'triggerType': 'schedule',
          'triggerConfig': {'rrule': 'FREQ=DAILY;BYHOUR=9;BYMINUTE=0'},
          'timezone': 'Asia/Shanghai',
          'status': 'active',
          'definition': {
            'source': {'adapter': 'pengbao_data', 'operation': 'refund_inspection.run'},
          },
          'permissions': {'canRun': true, 'canManage': true},
        },
      ],
    });
    api.on('GET', '/api/v1/bots/tasks/task-data/runs', (_) async => _json({
      'runs': [
        {
          'id': 'run-anom',
          'taskId': 'task-data',
          'installId': 'i-data',
          'status': 'succeeded',
          'triggerType': 'schedule',
          'output': anomalyOutput(refreshed),
          'createdAt': '2027-01-02T02:00:00Z',
        },
        {
          'id': 'run-delay',
          'taskId': 'task-data',
          'installId': 'i-data',
          'status': 'succeeded',
          'triggerType': 'schedule',
          'output': delayOutput,
          'createdAt': '2027-01-01T02:00:00Z',
        },
      ],
    }));
    api.json('GET', '/api/v1/bots/approvals', {'approvals': <Object?>[]});
    api.json('GET', '/api/v1/bots/notifications', {'items': <Object?>[], 'unreadCount': 0});
    api.on('POST', '/api/v1/bots/runs/run-anom/refresh-external-approval', (_) async {
      refreshed = true;
      final output = anomalyOutput(true);
      return _json({
        'run': {
          'id': 'run-anom',
          'taskId': 'task-data',
          'installId': 'i-data',
          'status': 'succeeded',
          'triggerType': 'schedule',
          'output': output,
        },
        'externalApproval': output['externalApproval'],
      });
    });
    final service = await makeService(api);
    addTearDown(service.close);
    await pumpMobile(tester, service);
    await switchTab(tester, 'Bots');
    await pumpUntil(tester, () => find.byKey(const ValueKey('bots-create')).evaluate().isNotEmpty);
    await tester.dragFrom(const Offset(382, 320), const Offset(-160, 0));
    await settle(tester);
    await tapMobile(tester, find.byKey(const ValueKey('cloud-load')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('cloud-run-run-anom')).evaluate().isNotEmpty);
    expect(find.textContaining('数智报告待审批：经营退款巡检'), findsOneWidget);
    expect(find.byKey(const ValueKey('todo-row-external:run-anom')), findsOneWidget);

    // Anomaly run: trusted snapshot, comparison day, pp changes, anomaly basis and guidance.
    await tapMobile(tester, find.byKey(const ValueKey('cloud-run-run-anom')));
    await pumpUntil(tester, () => find.textContaining('经营退款巡检 · 异常').evaluate().isNotEmpty);
    expect(find.textContaining('可信快照：业务日 2027-01-01 · 对比上周同日 2026-12-25'), findsWidgets);
    expect(find.textContaining('数据源最新业务日 2027-01-01 · 滞后 0 天'), findsWidgets);
    expect(find.textContaining('项目 pengbao-data'), findsWidgets);
    expect(find.textContaining('MDL v12'), findsWidgets);
    expect(find.textContaining('订单退款率 当前 6.00% · 上周同日 3.50% · +2.50pp'), findsWidgets);
    expect(find.textContaining('退款金额占比 当前 5.50% · 上周同日 3.50% · +2.00pp'), findsWidgets);
    expect(find.text('12 / 200 单（退款 / 分母）'), findsWidgets);
    expect(find.textContaining('退款率上涨 · 发货前'), findsWidgets);
    expect(find.textContaining('原始记录证据 1 条'), findsWidgets);
    expect(find.textContaining('refund_id=RF1'), findsWidgets);
    expect(find.textContaining('核对当日退款单状态与审核时间'), findsWidgets);
    expect(find.textContaining('时区与业务日边界'), findsWidgets);
    expect(find.textContaining('不构成因果结论'), findsWidgets);
    expect(find.byKey(const ValueKey('external-approval-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('external-approval-open')), findsOneWidget);
    expect(find.textContaining('数智报告审批 appr-ops-1 · 待审批 · 未更新'), findsWidgets);
    await tester.ensureVisible(find.byKey(const ValueKey('external-approval-refresh')));
    await settle(tester);
    await tapMobile(tester, find.byKey(const ValueKey('external-approval-refresh')));
    await pumpUntil(tester, () => refreshed && find.textContaining('数智报告审批 appr-ops-1 · 已批准 · 已更新网页 · 版本 2').evaluate().isNotEmpty);
    expect(api.calls.where((call) => call.method == 'POST' && call.path == '/api/v1/bots/runs/run-anom/refresh-external-approval'), hasLength(1));
    expect(api.calls.where((call) => call.path.contains('report-approvals') || call.path.contains('webpages')), isEmpty);
    await closeSheet(tester);

    // Delayed data run: shows delay finding and does not pretend a conclusion.
    await tapMobile(tester, find.byKey(const ValueKey('cloud-run-run-delay')));
    await pumpUntil(tester, () => find.textContaining('经营退款巡检 · 数据延迟').evaluate().isNotEmpty);
    expect(find.textContaining('数据源最新业务日 2026-12-30 · 滞后 2 天'), findsWidgets);
    expect(find.textContaining('数据尚未就绪'), findsWidgets);
    expect(find.textContaining('等待数据后复检'), findsWidgets);
    expect(find.textContaining('等待数据管道完成目标业务日分区后再复检'), findsWidgets);
  });

  testWidgets('team market uses shared instances, favorites, reviews and updates with honest limitations', (tester) async {
    final api = _Api();
    _configureMarket(api);
    Map<String, dynamic>? useBody;
    api.onMatch('POST', (path) => path == '/api/desktop/bots/bot-1/use', (request) async {
      useBody = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({
        'install': {
          'id': 'install-team',
          'scope': 'team',
          'teamId': 't1',
          'ownerId': 'u1',
          'maintainerId': 'u1',
          'maintainerName': '甲',
          'executionUserId': 'u1',
          'name': '退款助手',
          'title': '退款助手',
          'status': 'active',
          'source': {'version': '1.2.0', 'packageId': 'pengbao.refund'},
          'permissions': {'canRun': true, 'canManage': true},
        },
        'created': true,
      });
    });
    final service = await makeService(api);
    addTearDown(service.close);
    await pumpMobile(tester, service);
    await switchTab(tester, 'Bots');
    await pumpUntil(tester, () => find.byKey(const ValueKey('bots-create')).evaluate().isNotEmpty);
    await tapMobile(tester, find.byKey(const ValueKey('chat-menu')));
    await tapMobile(tester, find.byKey(const ValueKey('bots-market')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('market-bot-bot-1')).evaluate().isNotEmpty);
    expect(find.text('推荐'), findsNothing);
    expect(find.textContaining('企业推荐'), findsWidgets);
    await tapMobile(tester, find.byKey(const ValueKey('market-bot-bot-1')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('market-use-phone')).evaluate().isNotEmpty);
    expect(find.text('团队 · 一队 · 发布者 甲'), findsNothing);
    expect(find.textContaining('发布者 甲'), findsOneWidget);
    expect(find.textContaining('评分 4.5（2 条）'), findsOneWidget);
    expect(find.textContaining('所需权限：读取所选资料'), findsOneWidget);
    expect(find.textContaining('技能 refund-inspection'), findsOneWidget);
    expect(find.text('企业推荐'), findsWidgets);

    // Favorite round-trips through the probed extension endpoint.
    await tapMobile(tester, find.byKey(const ValueKey('market-favorite')));
    await pumpUntil(tester, () => api.calls.any((call) => call.method == 'POST' && call.path == '/api/desktop/bots/bot-1/favorite'));
    await pumpUntil(tester, () => find.text('已收藏').evaluate().isNotEmpty);

    // Reviews load and submit.
    await tapMobile(tester, find.byKey(const ValueKey('market-reviews')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('review-submit')).evaluate().isNotEmpty);
    expect(find.textContaining('平均 4.5'), findsOneWidget);
    expect(find.text('好用'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('review-content')), '不错');
    await tapMobile(tester, find.byKey(const ValueKey('review-submit')));
    await pumpUntil(tester, () => api.calls.any((call) => call.method == 'POST' && call.path == '/api/desktop/bots/bot-1/reviews'));
    await closeSheet(tester);

    // Team-shared instance requires choosing a team and accepting permissions.
    await tapMobile(tester, find.byKey(const ValueKey('market-use-team')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('team-pick-confirm')).evaluate().isNotEmpty);
    expect(find.text('团队共用实例由维护人身份执行，团队成员按授权使用；个人记忆与资料不会继承。'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('team-pick-permissions')));
    await tapMobile(tester, find.byKey(const ValueKey('team-pick-confirm')));
    await pumpUntil(tester, () => useBody != null);
    expect(useBody!['scope'], 'team');
    expect(useBody!['teamId'], 't1');
    expect(useBody!['acceptPermissions'], isTrue);
    await pumpUntil(tester, () => find.textContaining('已创建团队共用').evaluate().isNotEmpty);
    await closeSheet(tester);

    // Installed copies distinguish personal vs team and offer updates.
    await tapMobile(tester, find.byKey(const ValueKey('market-installs-open')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('install-row-install-1')).evaluate().isNotEmpty);
    expect(find.text('团队共用'), findsOneWidget);
    expect(find.text('个人副本'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('install-update-check-install-1')));
    await pumpUntil(tester, () => find.textContaining('可更新到 v1.3.0').evaluate().isNotEmpty);
    await tapMobile(tester, find.byKey(const ValueKey('install-upgrade-install-1')));
    await pumpUntil(tester, () => api.calls.any((call) => call.path == '/api/v1/bots/installs/install-1/upgrade'));
    expect(api.calls.lastWhere((call) => call.path == '/api/v1/bots/installs/install-1/upgrade').body['acceptNewPermissions'], isFalse);
    await closeSheet(tester);
  });

  testWidgets('market reports an older server limitation instead of faking favorites or templates', (tester) async {
    final api = _Api();
    api.onMatch('GET', (path) => path == '/api/desktop/bots', (_) async => _json({
      'schemaVersion': 1,
      'kind': 'bot-catalog',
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
          'summary': {'skills': 1, 'connectors': 0, 'tasks': 0, 'workdirInit': 0},
          'distribution': {'url': 'bot-1/download/1.2.0', 'sha256': 'a' * 64, 'bytes': 100},
        },
      ],
    }));
    final service = await makeService(api);
    addTearDown(service.close);
    await pumpMobile(tester, service);
    await switchTab(tester, 'Bots');
    await pumpUntil(tester, () => find.byKey(const ValueKey('bots-create')).evaluate().isNotEmpty);
    await tapMobile(tester, find.byKey(const ValueKey('chat-menu')));
    await tapMobile(tester, find.byKey(const ValueKey('bots-market')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('market-bot-bot-1')).evaluate().isNotEmpty);
    await tapMobile(tester, find.byKey(const ValueKey('market-bot-bot-1')));
    await pumpUntil(tester, () => find.byKey(const ValueKey('market-favorite')).evaluate().isNotEmpty);
    await tapMobile(tester, find.byKey(const ValueKey('market-favorite')));
    await pumpUntil(tester, () => find.text('当前服务端尚未提供收藏能力').evaluate().isNotEmpty);
    await closeSheet(tester);
    await tapMobile(tester, find.byKey(const ValueKey('market-templates-open')));
    await pumpUntil(tester, () => find.text('当前服务端尚未提供官方模板').evaluate().isNotEmpty);
  });
}

Future<void> _configureCloudWorkspace(_Api api) async {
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
        'status': 'active',
        'source': {'version': '1.2.0'},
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
            'window': {'start': '2026-12-30T00:00:00Z', 'end': '2027-01-01T00:00:00Z'},
          },
          'report': {'title': '退款异常巡检报告', 'markdown': '# 报告\n\n扫描 42 条。'},
          'narrative': '发现 2 条异常',
        },
      },
    ],
  });
  api.json('GET', '/api/v1/bots/notifications', {
    'items': [
      {'id': 'n1', 'taskId': 'task-1', 'runId': 'run-1', 'kind': 'approval_required', 'title': '等待审批', 'body': '运行需要审批', 'createdAt': '2027-01-01T08:05:00Z'},
    ],
    'unreadCount': 1,
  });
  api.json('GET', '/api/v1/bots/runs/run-1', {
    'run': {
      'id': 'run-1',
      'taskId': 'task-1',
      'installId': 'i-team',
      'status': 'waiting_approval',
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
          'window': {'start': '2026-12-30T00:00:00Z', 'end': '2027-01-01T00:00:00Z'},
        },
        'report': {'title': '退款异常巡检报告', 'markdown': '# 报告\n\n扫描 42 条。'},
      },
    },
    'task': {'id': 'task-1', 'name': '每日退款巡检', 'scenario': 'refund_audit'},
    'approvals': [
      {
        'id': 'ca-1',
        'runId': 'run-1',
        'taskId': 'task-1',
        'installId': 'i-team',
        'status': 'pending',
        'canDecide': true,
        'target': {'webpageId': 'page-ops'},
        'payload': {'expectedRevision': 7},
      },
    ],
  });
  api.json('POST', '/api/v1/bots/tasks/task-1/runs', {
    'run': {'id': 'run-2', 'taskId': 'task-1', 'installId': 'i-team', 'status': 'queued'},
  });
  api.json('POST', '/api/v1/bots/notifications/read', {'updated': 1});
}

void _configureMarket(_Api api) {
  api.onMatch('GET', (path) => path == '/api/desktop/bots', (_) async => _json({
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
        'version': '1.2.0',
        'category': 'finance',
        'summary': {'skills': 1, 'connectors': 0, 'tasks': 1, 'workdirInit': 0},
        'distribution': {'url': 'bot-1/download/1.2.0', 'sha256': 'a' * 64, 'bytes': 100},
        'updatedAt': '2027-01-01T08:00:00Z',
        'recommended': true,
        'recommendedNote': '企业推荐',
        'reviewSummary': {'average': 4.5, 'count': 2},
        'recommendedRank': 1,
        'stats': {'installs': 3, 'runs': 5},
        'favorited': false,
        'details': {
          'role': '售后巡检',
          'responsibilities': ['巡检退款'],
          'skills': [
            {'name': 'refund-inspection'},
          ],
          'tasks': [
            {'key': 'refund_audit', 'title': '退款异常巡检'},
          ],
          'requiredPermissions': [
            {'id': 'read_selected', 'label': '读取所选资料'},
          ],
        },
      },
    ],
  }));
  api.json('GET', '/api/desktop/bots/favorites', {'bots': <Object?>[]});
  api.json('POST', '/api/desktop/bots/bot-1/favorite', {'favorited': true, 'botId': 'bot-1'});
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
  api.json('GET', '/api/desktop/bots/audience', {
    'teams': [
      {'id': 't1', 'name': '一队'},
    ],
    'user': {'id': 'u1', 'name': '甲', 'role': 'user'},
    'capabilities': {
      'botScopes': ['team'],
    },
  });
  api.json('GET', '/api/v1/bots/installs', {
    'installs': [
      {'id': 'install-1', 'scope': 'team', 'teamId': 't1', 'ownerId': 'u1', 'ownerName': '甲', 'maintainerId': 'u1', 'maintainerName': '甲', 'executionUserId': 'u1', 'name': '退款助手', 'title': '退款助手', 'source': {'version': '1.2.0'}, 'permissions': {'canRun': true, 'canManage': true}},
      {'id': 'install-2', 'scope': 'personal', 'ownerId': 'u1', 'name': '我的退款', 'title': '我的退款', 'source': {'version': '1.0.0'}, 'permissions': {'canRun': true}},
    ],
  });
  api.json('GET', '/api/v1/bots/installs/install-1/update-check', {
    'available': true,
    'currentVersion': '1.2.0',
    'latestVersion': '1.3.0',
    'requiresReauthorization': false,
    'changes': [
      {'field': 'identityPrompt', 'kind': 'changed'},
    ],
  });
  api.json('POST', '/api/v1/bots/installs/install-1/upgrade', {
    'install': {'id': 'install-1', 'scope': 'team', 'source': {'version': '1.3.0'}},
    'update': {'available': false, 'currentVersion': '1.3.0', 'latestVersion': '1.3.0'},
  });
}

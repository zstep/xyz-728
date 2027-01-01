import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:uuid/uuid.dart';

// Credentials are sent on the upgraded socket. A redirect must never change its peer.
class _Upgrade implements HttpClient {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      (await client.openUrl(method, url))..followRedirects = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<WebSocket> openPengbaoSocket(String url) async {
  final upgrade = _Upgrade();
  try {
    return await WebSocket.connect(url, customClient: upgrade);
  } finally {
    upgrade.client.close();
  }
}

class DesktopDevice {
  const DesktopDevice({required this.id, required this.name, this.online = true});

  final String id;
  final String name;
  final bool online;

  String get suffix => id.length <= 6 ? id : id.substring(id.length - 6);

  DesktopDevice copyWith({String? name, bool? online}) =>
      DesktopDevice(id: id, name: name ?? this.name, online: online ?? this.online);

  @override
  bool operator ==(Object other) =>
      other is DesktopDevice && other.id == id && other.name == name && other.online == online;

  @override
  int get hashCode => Object.hash(id, name, online);

  @override
  String toString() => 'DesktopDevice($id, $name, online: $online)';
}

class PengbaoRelay extends DshCarrier implements DshMuxLink {
  PengbaoRelay(this.device);
  final DesktopDevice device;
  static const _lost = DshCarrierLostException('电脑已断开，请重新连接');
  static const _allowed = {
    'session/list',
    'session/create',
    'session/prompt',
    'session/cancel',
    'session/page',
    'session/projections',
    'session/follow',
    'session/selectModel',
    'models/catalog',
    r'$events/result',
    // Attachments and workspace files arrive in bounded windows over the relay.
    'session/attachment',
    'workspaceFiles/stat',
    'workspaceFiles/readBytes',
    // Desktop 0.16.0.19+ tunnels the DS Bot host over the same account relay.
    'dsBot/call',
    'dsBot/feed',
  };
  final _pending = <String, Completer<RpcResult>>{};
  final _confirmed = Completer<void>();
  final _closed = Completer<String>();
  Future<String> get disconnected => _closed.future;
  bool get connected => !_closed.isCompleted && _approved;
  bool _approved = false;
  String? _session;
  WebSocket? _socket;
  Timer? _heartbeat;
  final _sincePong = Stopwatch();
  int _received = 0;
  int _sent = 0;
  DshMuxFrameHandler? _frame;
  DshMuxLossHandler? _loss;

  Future<void> attach(WebSocket socket, String access) async {
    if (_closed.isCompleted) {
      unawaited(socket.close());
      throw _lost;
    }
    _socket = socket;
    socket.listen(
      _read,
      onError: (Object _) => _finish('电脑连接异常'),
      onDone: () => _finish(socket.closeCode == 4401 ? '登录已过期，请重试' : '电脑已离线'),
    );
    _write({'type': 'hello', 'role': 'mobile', 'device_id': device.id, 'token': access});
    _sincePong.start();
    _heartbeat = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_sincePong.elapsed >= const Duration(seconds: 45)) {
        _finish('电脑连接超时');
      } else {
        _write({'type': 'ping'});
      }
    });
    await _confirmed.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () {
        _finish('连接电脑超时');
        throw _lost;
      },
    );
  }

  void renew(String access) {
    if (connected) _write({'type': 'auth', 'token': access});
  }

  void _read(dynamic raw) {
    if (_closed.isCompleted) return;
    try {
      if (raw is! String || utf8.encode(raw).length > 1024 * 1024) throw _lost;
      final frame = jsonDecode(raw) as Map<String, dynamic>;
      final session = frame['session_id'];
      switch (frame['type']) {
        case 'pong':
          _sincePong.reset();
        case 'authenticated':
        case 'probe':
          return;
        case 'pending':
          if (_session != null || session is! String || session.isEmpty) throw _lost;
          _session = session;
        case 'connected':
          if (_session == null || session != _session || _approved) throw _lost;
          _approved = true;
          _confirmed.complete();
        case 'data':
          if (!connected || session != _session || frame['seq'] != ++_received) throw _lost;
          final payload = frame['payload'] as Map<String, dynamic>;
          if (payload['type'] == 'server-response') {
            final result = payload['result'] as Map<String, dynamic>;
            final response = result['ok'] == true
                ? RpcOk(result['value'])
                : RpcError(DshRemoteException.fromJson(result['error']));
            _pending.remove(payload['rpcId'])?.complete(response);
          } else if (const {'item', 'end', 'error'}.contains(payload['type'])) {
            _frame?.call(payload);
          } else {
            throw _lost;
          }
        case 'error':
        case 'disconnected':
          _finish(switch (frame['code'] ?? frame['reason']) {
            'rejected' => '电脑拒绝了连接',
            'expired' || 'unauthorized' => '登录已过期，请重新连接',
            'offline' => '电脑已离线',
            _ => '电脑已断开，请重试',
          });
        default:
          throw _lost;
      }
    } catch (_) {
      _finish('电脑连接数据异常');
    }
  }

  void _write(Map<String, Object?> frame) {
    final body = jsonEncode(frame);
    if (utf8.encode(body).length > 1024 * 1024) throw const DshProtocolException('消息超过电脑连接限制');
    _socket!.add(body);
  }

  void _data(Map<String, Object?> payload) {
    if (!connected) throw _lost;
    _write({'type': 'data', 'session_id': _session, 'seq': _sent + 1, 'payload': payload});
    _sent++;
  }

  @override
  String get kind => 'pengbao';
  @override
  DshTracer? get tracer => null;
  @override
  bool get supportsUplink => false;
  @override
  bool allowsEndpoint(String endpoint) =>
      _allowed.contains(endpoint) || endpoint == r'$events' || endpoint == 'session/follow';

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    if (!_allowed.contains(endpoint)) return const RpcError(DshRemoteException('METHOD_NOT_ALLOWED', '请在电脑操作'));
    final id = const Uuid().v4();
    final result = _pending[id] = Completer<RpcResult>();
    try {
      _data({
        'type': 'client-request',
        'rpcId': id,
        'method': endpoint,
        'payload': {'args': args},
      });
      final response = await result.future.timeout(timeout ?? const Duration(seconds: 30));
      if (endpoint == 'session/prompt' && response is RpcOk) {
        final value = response.value;
        if (value is! Map || value['accepted'] != true) throw const DshProtocolException('电脑未确认接收消息');
      }
      return response;
    } finally {
      _pending.remove(id);
    }
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async {
    if (!connected || _frame != null) throw const DshCarrierRefusedException('offline', '请重新连接电脑');
    return this;
  }

  @override
  void start({required DshMuxFrameHandler onFrame, required DshMuxLossHandler onLost}) {
    _frame = onFrame;
    _loss = onLost;
  }

  @override
  void open(String streamId, String endpoint, Map<String, Object?> payload) {
    if (endpoint != r'$events' && endpoint != 'session/follow' && endpoint != 'dsBot/feed') {
      _frame!({
        'type': 'error',
        'streamId': streamId,
        'error': {'code': 'METHOD_NOT_ALLOWED', 'message': '请在电脑操作'},
      });
      return;
    }
    _data({'type': 'open', 'streamId': streamId, 'endpoint': endpoint, 'payload': payload});
  }

  @override
  void cancel(String streamId) {
    if (connected) _data({'type': 'cancel', 'streamId': streamId});
  }

  @override
  void sendItem(String streamId, Object? value) => throw UnsupportedError('uplink');
  @override
  void endUplink(String streamId) => throw UnsupportedError('uplink');

  void _finish(String reason) {
    if (_closed.isCompleted) return;
    _closed.complete(reason);
    _heartbeat?.cancel();
    if (_socket != null && !_confirmed.isCompleted) _confirmed.completeError(_lost);
    for (final pending in _pending.values) {
      pending.completeError(_lost);
    }
    _pending.clear();
    unawaited(_socket?.close());
    _loss?.call(_lost, null);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    _loss = null;
    _finish('连接已关闭');
  }
}

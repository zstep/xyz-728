import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';

import 'pengbao_relay.dart';
import 'pengbao_service.dart';

class PengbaoComputer extends ChangeNotifier {
  PengbaoComputer(this.cloud);
  final PengbaoCloud cloud;
  List<DesktopDevice> devices = [];
  PengbaoRelay? _relay;
  DshClient? _client;

  /// The live DSH client of the connected desktop, shared with the Bots tab.
  DshClient? get client => _client;
  StreamSubscription<DshEvent>? _events;
  DesktopDevice? _viewing;
  List<SessionSummary> sessions = [];
  String? active;
  final messages = <CloudJson>[];
  String partial = '';
  String? problem;
  String? notice;
  bool local = false;
  bool running = false;
  bool loading = false;
  bool _disposed = false;
  bool _connecting = false;
  bool _offline = false;
  bool _reconnect = false;
  Timer? _watch;
  bool _discovering = false;
  bool _auto = false;
  bool _paused = false;

  int _selection = 0;

  bool get ready => _client != null && _relay?.connected == true;
  DesktopDevice? get device {
    if (local) return null;
    final viewing = _viewing;
    if (viewing == null) return _relay?.device;
    return devices.where((d) => d.id == viewing.id).firstOrNull ?? viewing;
  }

  bool get remote => device != null && (ready || offline);
  bool get offline => _offline && _viewing != null;
  bool get pending => _connecting && _viewing != null && !ready;

  Future<void> discover({bool auto = false}) async {
    if (_discovering) return;
    _discovering = true;
    if (auto) {
      _auto = true;
      _startWatch();
    }
    final selection = _selection;
    try {
      final found = await cloud.devices();
      if (_disposed || selection != _selection) return;
      devices = found.devices;
      if (ready && _viewing != null) {
        final id = _viewing!.id;
        devices = [
          for (final device in devices)
            if (device.id == id && !device.online) device.copyWith(online: true) else device,
        ];
      }
      notice = devices.isEmpty ? '暂无同账号电脑' : '选择要连接的电脑';
      if (auto) {
        if (_viewing != null && !ready && _offline) {
          _resumeOffline();
        } else {
          local = found.local || found.preferred == null;
          if (!local) unawaited(connect(found.preferred!));
        }
      } else if (_reconnect && !local && _offline) {
        _resumeOffline();
      }
      notifyListeners();
    } finally {
      _discovering = false;
    }
  }

  void _startWatch() {
    if (_disposed || _paused) return;
    _watch ??= Timer.periodic(const Duration(seconds: 15), (_) {
      if (!_disposed && !_discovering && !_paused) unawaited(_refreshQuietly());
    });
  }

  /// The app went to the background: stop the 15 s device poll.
  void pause() {
    _paused = true;
    _watch?.cancel();
    _watch = null;
  }

  /// Back in front: cached state stays visible, the poll restarts and the
  /// device list refreshes quietly.
  Future<void> resume() async {
    _paused = false;
    if (_auto) _startWatch();
    await _refreshQuietly();
  }

  Future<void> _refreshQuietly() async {
    try {
      await discover();
    } catch (_) {
      // Keep the last known device list; opening the picker retries discovery.
    }
  }

  void _resumeOffline() {
    final id = _viewing?.id;
    if (id == null) return;
    final online = devices.where((d) => d.id == id && d.online).firstOrNull;
    if (online != null) unawaited(connect(online, resume: active));
  }

  void _detach({required bool clearView}) {
    final keepCache = ready || offline;
    _selection++;
    final relay = _relay;
    _relay = null;
    unawaited(_events?.cancel());
    _events = null;
    unawaited(_client?.close());
    _client = null;
    unawaited(relay?.close());
    _connecting = false;
    loading = false;
    if (!clearView) return;
    if (keepCache) unawaited(_cacheActive());
    _viewing = null;
    _offline = false;
    _reconnect = false;
    sessions = [];
    active = null;
    messages.clear();
    partial = '';
    problem = null;
    running = false;
  }

  Future<void> switchToLocal() async {
    _detach(clearView: true);
    local = true;
    notice = null;
    notifyListeners();
    await cloud.rememberDevice(null);
  }

  Future<void> select(DesktopDevice target) => target.online ? connect(target) : openOffline(target);

  Future<void> openOffline(DesktopDevice target) async {
    _detach(clearView: true);
    local = false;
    _viewing = target;
    _offline = true;
    _reconnect = true;
    _connecting = false;
    notice = '${target.name} 已离线';
    notifyListeners();
    await _loadCachedSessions(target.id);
  }

  Future<void> _loadCachedSessions(String deviceId) async {
    try {
      final rows = await cloud.cachedSessions(deviceId);
      if (_disposed || ready || _viewing?.id != deviceId) return;
      sessions = rows;
      notifyListeners();
    } on PengbaoFailure {
      // The account changed while the cache was read.
    }
  }

  Future<void> _loadCachedMessages(String deviceId, String sessionId) async {
    try {
      final rows = await cloud.cachedMessages(deviceId, sessionId);
      if (_disposed || ready || active != sessionId || _viewing?.id != deviceId) return;
      messages
        ..clear()
        ..addAll(rows);
      notifyListeners();
    } on PengbaoFailure {
      // The account changed while the cache was read.
    }
  }

  Future<void> _cacheActive() async {
    final id = active;
    final target = _viewing;
    if (id == null || target == null) return;
    final snapshot = [for (final message in messages) Map<String, dynamic>.from(message)];
    try {
      await cloud.cacheMessages(target.id, id, snapshot);
    } on PengbaoFailure {
      // The account changed mid-write; the stale cache is dropped.
    }
  }

  Future<void> connect(DesktopDevice target, {String? resume}) async {
    _detach(clearView: true);
    local = false;
    _viewing = target;
    _offline = false;
    _reconnect = false;
    _connecting = true;
    final relay = _relay = PengbaoRelay(target);
    notifyListeners();
    unawaited(
      relay.disconnected.then((reason) {
        if (_relay != relay) return;
        unawaited(_markOffline(relay, reason, wasReady: _client != null));
      }),
    );
    try {
      await cloud.connect(relay);
      if (_relay != relay) return;
      final client = await DshClient.connectCarrier(relay);
      if (_relay != relay) {
        await client.close();
        return;
      }
      _client = client;
      _connecting = false;
      await refresh();
      if (resume != null && ready && sessions.any((s) => s.sessionId == resume)) open(resume);
    } catch (_) {
      if (_relay != relay) return;
      await _markOffline(relay, '连接失败，请检查电脑是否在线后重试', wasReady: false);
    }
  }

  Future<void> _markOffline(PengbaoRelay relay, String reason, {required bool wasReady}) async {
    if (_relay != relay) return;
    final target = _viewing ?? relay.device;
    if (partial.isNotEmpty) {
      messages.add({'role': 'assistant', 'content': partial});
      partial = '';
    }
    running = false;
    _detach(clearView: false);
    _viewing = target;
    _offline = true;
    _connecting = false;
    _reconnect = wasReady;
    notice = reason;
    problem = null;
    devices = [
      for (final device in devices)
        if (device.id == relay.device.id && device.online) device.copyWith(online: false) else device,
    ];
    await _cacheActive();
    if (_disposed) return;
    notifyListeners();
  }

  Future<void> _request(Future<void> Function(DshClient client) action) async {
    final client = _client;
    if (client == null || loading) return;
    loading = true;
    problem = null;
    notifyListeners();
    try {
      await action(client);
    } catch (error) {
      if (_client != client) return;
      problem = error is DshRemoteException && error.code == 'METHOD_NOT_ALLOWED' ? '电脑未授权此操作' : '未确认电脑端结果，请刷新会话后再试';
    } finally {
      if (_client == client) {
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> refresh() async {
    if (!ready) {
      final target = _viewing;
      if (offline && target != null) await _loadCachedSessions(target.id);
      return;
    }
    await _request((client) async {
      final rows = await client.listSessions();
      if (_client != client) return;
      sessions = rows;
      final target = _viewing;
      if (target != null) {
        try {
          await cloud.cacheSessions(target.id, rows);
        } on PengbaoFailure {
          return;
        }
        if (_client != client) return;
      }
      if (active != null) open(active);
    });
  }

  void open(String? id) {
    if (ready && active != null) unawaited(_cacheActive());
    unawaited(_events?.cancel());
    _events = null;
    active = id;
    messages.clear();
    partial = '';
    problem = null;
    running = false;
    if (ready && id != null) {
      running = sessions.any((s) => s.sessionId == id && s.running);
      _events = _client!
          .watch(id)
          .listen(
            _event,
            onError: (Object _) {
              problem = '会话已不可用，请刷新';
              running = false;
              notifyListeners();
            },
          );
    } else if (offline && id != null && _viewing != null) {
      unawaited(_loadCachedMessages(_viewing!.id, id));
    }
    notifyListeners();
  }

  Future<void> send(String prompt, VoidCallback accepted) => _request((client) async {
    if (active == null) {
      final created = await client.createSession();
      if (_client != client) return;
      if (created.sessionId.isEmpty) throw const PengbaoFailure('电脑创建会话失败');
      open(created.sessionId);
    }
    running = true;
    try {
      await client.prompt(active!, prompt);
      if (_client == client) accepted();
    } catch (_) {
      if (_client == client) running = false;
      rethrow;
    }
  });

  Future<void> cancel() => _request((client) => client.cancel(active!));

  void _event(DshEvent event) {
    if (event is SessionSnapshotEvent) {
      messages.clear();
      partial = '';
      for (final record in event.events) {
        _apply(record);
      }
    } else {
      _apply(event);
    }
    if (event is SessionSnapshotEvent ||
        event is UserMessageEvent ||
        event is AssistantMessageEvent ||
        event is TurnEndedEvent) {
      unawaited(_cacheActive());
    }
    notifyListeners();
  }

  void _apply(DshEvent event) {
    switch (event) {
      case UserMessageEvent(:final message):
        messages.add({'role': 'user', 'content': message.text});
      case AssistantMessageEvent(:final message):
        partial = '';
        if (message.text.isNotEmpty) messages.add({'role': 'assistant', 'content': message.text});
      case AssistantChunkEvent(chunk: TextDeltaChunk(:final text)):
        partial += text;
      case TurnStartedEvent():
        running = true;
      case TurnEndedEvent(:final reason):
        running = false;
        partial = '';
        if (!reason.isCompleted) problem = reason.isAborted ? '电脑端已停止' : '电脑端执行未完成，请在电脑上检查';
      default:
        break;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _paused = true;
    _watch?.cancel();
    _watch = null;
    _detach(clearView: true);
    super.dispose();
  }
}

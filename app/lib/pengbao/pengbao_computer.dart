import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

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
  StreamSubscription<HostEvent>? _hostEvents;
  Timer? _refreshDebounce;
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
  Timer? _watch;
  bool _discovering = false;
  bool _auto = false;
  bool _paused = false;

  // Desktop 0.16.0.22 drops the entire relay for a frame over 1 MiB.
  // A single turn can span hundreds of large tool calls.
  static const _pageSize = 6;
  static const _tooLarge = '会话内容过大，超出手机连接限制，请在电脑上查看';
  int _window = _pageSize;
  bool _listed = false;
  bool _followBlocked = false;
  bool _awaitingSnapshot = false;
  SessionSnapshotEvent? _paging;
  ({String id, Completer<bool> seen})? _prompt;
  bool get syncing => ready && (loading || _awaitingSnapshot || _paging != null);
  bool get canSend => ready && _listed && !loading && (active == null || (_events != null && !_awaitingSnapshot));

  void _stopWatching() {
    final pending = _prompt;
    if (pending != null && !pending.seen.isCompleted) pending.seen.complete(false);
    _prompt = null;
    _paging = null;
    _awaitingSnapshot = false;
    unawaited(_events?.cancel());
    _events = null;
  }

  Future<void> _older(SessionSnapshotEvent snapshot) async {
    final client = _client!;
    _paging = snapshot;
    var events = snapshot.events;
    var count = 0;
    var turns = 0;
    try {
      while (events.isNotEmpty) {
        for (final row in events) {
          if (row is UserMessageEvent || row is AssistantMessageEvent) count++;
          if (row is TurnStartedEvent) turns++;
        }
        // Keep the original DSH history window, read in small pages at a
        // fixed cursor. New live events continue to append independently.
        if (count >= 500 || (count >= 50 && turns >= 2)) break;
        final page = await client.history(
          snapshot.sessionId,
          throughSeq: snapshot.cursor,
          beforeSeq: events.first.seq,
          maxMessages: _window,
        );
        if (_paging != snapshot) return;
        if (page.events.isEmpty || page.events.last.seq != events.first.seq - 1) {
          throw const DshProtocolException('电脑会话历史不连续');
        }
        events = page.events;
        messages.insertAll(0, [
          for (final row in events)
            if (row is UserMessageEvent)
              {'role': 'user', 'content': row.message.text}
            else if (row is AssistantMessageEvent && row.message.text.isNotEmpty)
              {'role': 'assistant', 'content': row.message.text},
        ]);
        notifyListeners();
        if (!page.hasMore || _paging != snapshot) break;
      }
    } catch (error) {
      if (_paging == snapshot && ready) problem = _describe(error);
    } finally {
      if (_paging == snapshot && ready) {
        _paging = null;
        unawaited(_cacheActive());
        notifyListeners();
      }
    }
  }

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
        if (_viewing != null) {
          if (!ready && !_connecting && _offline) _resumeOffline();
        } else {
          local = found.local || found.preferred == null;
          if (!local && !_connecting) unawaited(connect(found.preferred!));
        }
      } else if (!local && !ready && !_connecting && _offline) {
        // The computer can drop (network change, relay session expiry). Keep
        // retrying on each quiet poll while its account registration is online.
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
    if (online != null) unawaited(connect(online));
  }

  void _detach({required bool clearView}) {
    final keepCache = ready || offline;
    _selection++;
    _refreshDebounce?.cancel();
    _refreshDebounce = null;
    final relay = _relay;
    _relay = null;
    _listed = false;
    _stopWatching();
    unawaited(_hostEvents?.cancel());
    _hostEvents = null;
    unawaited(_client?.close());
    _client = null;
    unawaited(relay?.close());
    _connecting = false;
    loading = false;
    if (!clearView) return;
    if (keepCache) unawaited(_cacheActive());
    _window = _pageSize;
    _followBlocked = false;
    _viewing = null;
    _offline = false;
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

  Future<void> connect(DesktopDevice target) async {
    final resuming = offline && _viewing?.id == target.id;
    _detach(clearView: !resuming);
    local = false;
    _viewing = target;
    _connecting = true;
    final relay = _relay = PengbaoRelay(target);
    notifyListeners();
    unawaited(
      relay.disconnected.then((reason) {
        if (_relay != relay) return;
        unawaited(_markOffline(relay, reason));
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
      _hostEvents?.cancel();
      _hostEvents = client.hostEvents.listen(_onHostEvent);
      await refresh();
    } catch (_) {
      if (_relay != relay) return;
      await _markOffline(relay, '连接失败，请检查电脑是否在线后重试');
    }
  }

  void _onHostEvent(HostEvent event) {
    if (_disposed) return;
    if (event is! HostReadyEvent &&
        event is! SessionAddedEvent &&
        event is! SessionRemovedEvent &&
        event is! SessionStatusEvent) {
      return;
    }
    _scheduleRefresh();
  }

  void _scheduleRefresh() {
    _refreshDebounce?.cancel();
    _refreshDebounce = Timer(const Duration(milliseconds: 200), () {
      if (!_disposed && ready && !loading) unawaited(refresh());
    });
  }

  Future<void> _markOffline(PengbaoRelay relay, String reason) async {
    if (_relay != relay) return;
    final target = _viewing ?? relay.device;
    if (partial.isNotEmpty) {
      messages.add({'role': 'assistant', 'content': partial});
      partial = '';
    }
    running = false;
    if (_awaitingSnapshot || _paging != null) {
      // The old desktop only reports "offline", even for a frame too
      // large to forward. Never loop on an indivisible record.
      _window = _window == _pageSize ? 1 : 0;
    }
    final unconfirmed = _prompt != null;
    _detach(clearView: false);
    _viewing = target;
    _offline = true;
    _connecting = false;
    notice = reason;
    problem = unconfirmed ? '未确认电脑收到消息，请重连后核对会话' : null;
    devices = [
      for (final device in devices)
        if (device.id == relay.device.id && device.online) device.copyWith(online: false) else device,
    ];
    notifyListeners();
    final selection = _selection;
    if (messages.isNotEmpty) await _cacheActive();
    if (_disposed || selection != _selection) return;
    if (sessions.isEmpty) await _loadCachedSessions(target.id);
    if (_disposed || selection != _selection) return;
    if (active != null && messages.isEmpty) await _loadCachedMessages(target.id, active!);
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
      problem = _describe(error);
    } finally {
      if (_client == client) {
        loading = false;
        notifyListeners();
      }
    }
  }

  String _describe(Object error) {
    if (error is DshRemoteException) {
      switch (error.code) {
        case 'METHOD_NOT_ALLOWED':
          return '电脑未授权此操作';
        case 'session/not-found':
        case 'session/removed':
          return '会话已不可用，请刷新';
        case 'FRAME_TOO_LARGE':
          return _tooLarge;
        default:
          return error.message.trim().isNotEmpty ? error.message : '电脑端操作失败，请重试';
      }
    }
    if (error is DshCarrierLostException) return '电脑连接已断开，请重新连接';
    if (error is DshTransportException) return '电脑连接中断，请稍后重试';
    if (error is DshProtocolException && error.message.trim().isNotEmpty) return error.message;
    return '未确认电脑端结果，请刷新会话后再试';
  }

  Future<void> refresh() async {
    if (!ready) {
      final target = _viewing;
      if (offline && target != null) {
        await _loadCachedSessions(target.id);
        if (active != null) await _loadCachedMessages(target.id, active!);
      }
      return;
    }
    await _request((client) async {
      final rows = await client.listSessions();
      if (_client != client) return;
      sessions = rows;
      _listed = true;
      _offline = false;
      final target = _viewing;
      if (target != null) {
        try {
          await cloud.cacheSessions(target.id, rows);
        } on PengbaoFailure {
          return;
        }
        if (_client != client) return;
      }
      if (active != null) {
        if (rows.any((row) => row.sessionId == active)) {
          if (_window == 0) {
            problem = '同步历史时连接反复中断，请在电脑上查看或重新打开会话';
          } else if (_events == null) {
            if (_followBlocked) {
              problem = _tooLarge;
            } else {
              _watchSession(active!);
            }
          }
        } else {
          // The desktop no longer lists this session: never keep watching a
          // stale id or feeding it to a follow request.
          _stopWatching();
          active = null;
          messages.clear();
          partial = '';
          running = false;
          notifyListeners();
        }
      }
    });
  }

  void open(String? id) {
    if (ready && active != null) unawaited(_cacheActive());
    _stopWatching();
    _window = _pageSize;
    _followBlocked = false;
    active = id;
    messages.clear();
    partial = '';
    problem = null;
    running = false;
    if (ready && !offline && id != null) {
      _watchSession(id);
    } else if (offline && id != null && _viewing != null) {
      unawaited(_loadCachedMessages(_viewing!.id, id));
    }
    notifyListeners();
  }

  void _watchSession(String id) {
    final client = _client!;
    _awaitingSnapshot = true;
    running = sessions.any((s) => s.sessionId == id && s.running);
    _events = client
        .watch(id, options: WatchOptions(maxMessages: _window, turnWindow: null))
        .listen(
          (event) {
            if (!identical(_client, client) || active != id) return;
            _event(event);
          },
          onError: (Object error) {
            if (!identical(_client, client) || active != id) return;
            _stopWatching();
            problem = _describe(error);
            running = false;
            if (error is DshRemoteException && error.code == 'FRAME_TOO_LARGE') _followBlocked = true;
            if (error is DshRemoteException && (error.code == 'session/not-found' || error.code == 'session/removed')) {
              active = null;
              messages.clear();
              partial = '';
              _scheduleRefresh();
            }
            notifyListeners();
          },
        );
  }

  Future<void> send(String prompt, VoidCallback accepted) async {
    if (!canSend) return;
    await _request((client) async {
      if (active == null) {
        final created = await client.createSession();
        if (_client != client) return;
        if (created.sessionId.isEmpty) throw const PengbaoFailure('电脑创建会话失败');
        open(created.sessionId);
      }
      final pending = _prompt = (id: const Uuid().v4(), seen: Completer<bool>());
      running = true;
      notifyListeners();
      try {
        await client.prompt(active!, prompt, requestId: pending.id);
        final seen = await pending.seen.future.timeout(const Duration(seconds: 30));
        if (_client == client && _prompt == pending && seen) accepted();
      } catch (_) {
        if (_client == client && _prompt == pending) running = false;
        rethrow;
      } finally {
        if (_prompt == pending && ready) _prompt = null;
      }
    });
  }

  Future<void> cancel() => _request((client) => client.cancel(active!));

  void _event(DshEvent event) {
    if (event is SessionSnapshotEvent) {
      _awaitingSnapshot = false;
      _paging = null;
      messages.clear();
      partial = '';
      for (final record in event.events) {
        _apply(record);
      }
      if (event.hasMore) unawaited(_older(event));
    } else {
      _apply(event);
    }
    if ((event is SessionSnapshotEvent && !event.hasMore) ||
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
        final pending = _prompt;
        if (pending != null && event.requestId == pending.id && !pending.seen.isCompleted) {
          pending.seen.complete(true);
        }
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
    _refreshDebounce?.cancel();
    _refreshDebounce = null;
    _detach(clearView: true);
    super.dispose();
  }
}

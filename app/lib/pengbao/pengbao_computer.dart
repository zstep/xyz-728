import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'pengbao_relay.dart';
import 'pengbao_service.dart';

/// File and image parts of a computer-session message, kept as history file
/// entries. The relay does not forward attachment bytes today, so these cards
/// explain that the file opens on the computer instead of vanishing.
List<CloudJson> pengbaoRemoteMessageFiles(Message message) {
  final files = <CloudJson>[];
  for (final part in message.parts) {
    if (part is FilePart) {
      final attachment = part.attachment;
      files.add({
        'type': 'remote_file',
        'name': attachment.name ?? '文件${files.length + 1}',
        if (attachment.attachmentId != null) 'attachment_id': attachment.attachmentId,
        if (attachment.bytes != null) 'size': attachment.bytes,
      });
    } else if (part is ImagePart) {
      final attachment = part.attachment;
      files.add({
        'type': 'remote_image',
        'name': attachment.name ?? '图片${files.length + 1}',
        'content_type': attachment.mediaType,
        if (attachment.attachmentId.isNotEmpty) 'attachment_id': attachment.attachmentId,
        if (attachment.bytes != null) 'size': attachment.bytes,
        if (attachment.width != null) 'width': attachment.width,
        if (attachment.height != null) 'height': attachment.height,
        'attachment': attachment.toJson(),
      });
    }
  }
  return files;
}

List<CloudJson> _remoteMessages(DshEvent event) {
  if (event is UserMessageEvent) {
    final files = pengbaoRemoteMessageFiles(event.message);
    return [
      {'role': 'user', 'content': event.message.text, if (files.isNotEmpty) 'files': files},
    ];
  }
  if (event is AssistantMessageEvent) {
    final files = pengbaoRemoteMessageFiles(event.message);
    if (event.message.text.isEmpty && files.isEmpty) return const [];
    return [
      {'role': 'assistant', 'content': event.message.text, if (files.isNotEmpty) 'files': files},
    ];
  }
  return const [];
}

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

  /// Streamed text of the active assistant attempt. Chunks are appended to a
  /// buffer and materialized when read (once per coalesced UI frame) instead
  /// of copying the whole growing reply for every token.
  String _partial = '';
  final StringBuffer _partialBuffer = StringBuffer();
  bool _partialDirty = false;

  String get partial {
    if (_partialDirty) {
      _partial = _partialBuffer.toString();
      _partialDirty = false;
    }
    return _partial;
  }

  void _setPartial(String value) {
    _partial = value;
    _partialBuffer
      ..clear()
      ..write(value);
    _partialDirty = false;
  }

  void _appendPartial(String text) {
    _partialBuffer.write(text);
    _partialDirty = true;
  }

  void _clearPartial() {
    _partial = '';
    _partialBuffer.clear();
    _partialDirty = false;
  }

  /// Live chunks and paging pages publish at most once per frame so a fast
  /// token stream does not rebuild the chat tab per chunk.
  static const notifyBatch = Duration(milliseconds: 32);
  Timer? _notifyTimer;

  void _scheduleNotify() {
    if (_disposed) return;
    _notifyTimer ??= Timer(notifyBatch, () {
      _notifyTimer = null;
      if (!_disposed) notifyListeners();
    });
  }

  void _cancelScheduledNotify() {
    _notifyTimer?.cancel();
    _notifyTimer = null;
  }

  ({DesktopDevice target, String id, List<CloudJson> snapshot, int count, Object? last})? _pendingCache;
  Future<void>? _cacheWrite;
  int _cachedLength = -1;
  Object? _cachedLast;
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

  /// Desktop `models/catalog` for the connected host.
  ModelCatalog? catalog;
  bool modelsLoading = false;
  String? modelsError;
  String? modelProblem;
  bool _modelSwitching = false;
  ModelSelection? _modelSelection;
  ModelSelection? _pendingModel;
  int _modelEpoch = 0;
  int _followModelEpoch = 0;
  final Map<String, ApprovalRequest> _approvals = {};
  final Map<String, ApprovalDecision> _answering = {};
  final Map<String, ToolCallPart> _toolCalls = {};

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
  // Table of contents of the log currently in [messages]. A follow snapshot
  // that reconnects (or resyncs) must merge into this instead of replacing the
  // paged history, otherwise the phone's list jumps and loses its position.
  bool _snapshotSeen = false;
  int _lastSeq = -1;
  int? _oldestSeq;
  int? _historyThroughSeq;
  bool _moreHistory = false;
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

  void _resetHistory() {
    _snapshotSeen = false;
    _lastSeq = -1;
    _oldestSeq = null;
    _historyThroughSeq = null;
    _moreHistory = false;
  }

  Future<void> _older(SessionSnapshotEvent snapshot) async {
    final client = _client;
    if (client == null) return;
    _paging = snapshot;
    var count = 0;
    var turns = 0;
    for (final row in snapshot.events) {
      if (row is UserMessageEvent || row is AssistantMessageEvent) count++;
      if (row is TurnStartedEvent) turns++;
    }
    try {
      // Keep the original DSH history window, read in small pages at a
      // fixed cursor. New live events continue to append independently.
      while (count < 500 && (count < 50 || turns < 2)) {
        final beforeSeq = _oldestSeq;
        if (beforeSeq == null || beforeSeq <= 0) {
          _moreHistory = false;
          break;
        }
        final page = await client.history(
          snapshot.sessionId,
          throughSeq: _historyThroughSeq ?? snapshot.cursor,
          beforeSeq: beforeSeq,
          maxMessages: _window,
        );
        if (_paging != snapshot) return;
        if (page.events.isEmpty || page.events.last.seq != beforeSeq - 1) {
          throw const DshProtocolException('电脑会话历史不连续');
        }
        messages.insertAll(0, [
          for (final row in page.events) ..._remoteMessages(row),
        ]);
        _oldestSeq = page.events.first.seq;
        for (final row in page.events) {
          if (row is UserMessageEvent || row is AssistantMessageEvent) count++;
          if (row is TurnStartedEvent) turns++;
        }
        _scheduleNotify();
        if (!page.hasMore) {
          _moreHistory = false;
          break;
        }
      }
      if (count >= 500 || (count >= 50 && turns >= 2)) _moreHistory = false;
    } catch (error) {
      if (_paging == snapshot && ready) problem = _describe(error);
      if (_paging == snapshot) _moreHistory = false;
    } finally {
      if (_paging == snapshot && ready) {
        _paging = null;
        unawaited(_cacheActive());
        _scheduleNotify();
      } else if (_paging == snapshot) {
        _paging = null;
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

  /// Current or pending model of the viewed desktop session.
  ModelSelection? get modelSelection {
    final id = active;
    if (id == null) return _pendingModel ?? catalog?.defaultSelection;
    return _modelSelection ?? _sessionModel(id) ?? catalog?.defaultSelection;
  }

  /// Pending permission approvals for the session on screen.
  List<ApprovalRequest> get approvals {
    final id = active;
    if (id == null) return const [];
    return [
      for (final request in _approvals.values)
        if (request.sessionId == id) request,
    ];
  }

  ApprovalDecision? approvalDecision(String eventId) => _answering[eventId];

  ToolCallPart? toolCallFor(String? callId) => callId == null ? null : _toolCalls[callId];

  ModelSelection? _sessionModel(String id) =>
      sessions.where((row) => row.sessionId == id).firstOrNull?.projections.nextModel;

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
    _cancelScheduledNotify();
    _pendingCache = null;
    _cachedLength = -1;
    _cachedLast = null;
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
    _approvals.clear();
    _answering.clear();
    _toolCalls.clear();
    catalog = null;
    modelsLoading = false;
    modelsError = null;
    modelProblem = null;
    _modelSwitching = false;
    _modelSelection = null;
    _pendingModel = null;
    _modelEpoch++;
    _followModelEpoch = _modelEpoch;
    if (!clearView) return;
    if (keepCache) unawaited(_cacheActive());
    _window = _pageSize;
    _followBlocked = false;
    _resetHistory();
    _viewing = null;
    _offline = false;
    sessions = [];
    active = null;
    messages.clear();
    _clearPartial();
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
    final snapshot = List<CloudJson>.of(messages);
    _pendingCache = (
      target: target,
      id: id,
      snapshot: snapshot,
      count: snapshot.length,
      last: snapshot.isEmpty ? null : snapshot.last,
    );
    while (true) {
      final running = _cacheWrite;
      if (running != null) {
        await running;
        continue;
      }
      final write = _drainCache();
      _cacheWrite = write;
      try {
        await write;
      } finally {
        if (identical(_cacheWrite, write)) _cacheWrite = null;
      }
      if (_pendingCache == null) return;
    }
  }

  /// Writes the latest queued snapshot, skipping identical consecutive
  /// histories (a burst of events during one turn collapses to one write).
  Future<void> _drainCache() async {
    while (true) {
      final next = _pendingCache;
      _pendingCache = null;
      if (next == null) return;
      if (next.count == _cachedLength && identical(next.last, _cachedLast)) continue;
      try {
        await cloud.cacheMessages(next.target.id, next.id, next.snapshot);
        _cachedLength = next.count;
        _cachedLast = next.last;
      } on PengbaoFailure {
        // The account changed mid-write; the stale cache is dropped.
        _cachedLength = -1;
        _cachedLast = null;
        return;
      }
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
      unawaited(refreshModels());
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
      _clearPartial();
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
          _resetHistory();
          messages.clear();
          _clearPartial();
          running = false;
          notifyListeners();
        }
      }
    });
  }

  void open(String? id) {
    if (ready && active != null) unawaited(_cacheActive());
    final same = id != null && id == active;
    _cancelScheduledNotify();
    _stopWatching();
    _window = _pageSize;
    _followBlocked = false;
    _resetHistory();
    active = id;
    messages.clear();
    _clearPartial();
    problem = null;
    running = false;
    _approvals.clear();
    _answering.clear();
    _toolCalls.clear();
    _modelEpoch++;
    _followModelEpoch = _modelEpoch;
    if (!same) {
      _pendingModel = null;
      _modelSelection = id == null ? null : _sessionModel(id);
    }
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
              _resetHistory();
              messages.clear();
              _clearPartial();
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
        final pendingModel = _pendingModel;
        final created = await client.createSession();
        if (_client != client) return;
        if (created.sessionId.isEmpty) throw const PengbaoFailure('电脑创建会话失败');
        open(created.sessionId);
        if (pendingModel != null) {
          try {
            final selected = await client.setModelResult(
              created.sessionId,
              provider: pendingModel.provider,
              model: pendingModel.model,
              reasoningEffort: pendingModel.reasoningEffort,
            );
            if (_client == client && active == created.sessionId) {
              _modelSelection = selected.selected;
              _modelEpoch++;
              notifyListeners();
            }
          } catch (error) {
            if (_client == client) problem = _describeModel(error);
            return;
          }
        }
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

  /// Loads the connected desktop's `models/catalog` (kept per connection).
  Future<void> refreshModels({bool force = false}) async {
    final client = _client;
    if (client == null || !ready) return;
    if (!force && (catalog != null || modelsLoading)) return;
    modelsLoading = true;
    modelsError = null;
    notifyListeners();
    try {
      final value = await client.listModels();
      if (_client != client) return;
      catalog = value;
    } catch (error) {
      if (_client != client) return;
      modelsError = _describeModels(error);
    } finally {
      if (_client == client) {
        modelsLoading = false;
        notifyListeners();
      }
    }
  }

  /// Switches the desktop session's model, or holds the choice until the new
  /// desktop session is created.
  Future<bool> selectModel(ModelSelection selection) async {
    final client = _client;
    if (client == null || !ready) return false;
    final id = active;
    if (id == null) {
      _pendingModel = selection;
      _modelSelection = selection;
      modelProblem = null;
      notifyListeners();
      return true;
    }
    if (_modelSwitching) return false;
    _modelSwitching = true;
    modelProblem = null;
    notifyListeners();
    try {
      final result = await client.setModelResult(
        id,
        provider: selection.provider,
        model: selection.model,
        reasoningEffort: selection.reasoningEffort,
      );
      if (_client != client || active != id) return false;
      _modelSelection = result.selected;
      _modelEpoch++;
      return true;
    } catch (error) {
      if (_client == client && active == id) modelProblem = _describeModel(error);
      return false;
    } finally {
      if (_client == client) {
        _modelSwitching = false;
        notifyListeners();
      }
    }
  }

  /// Answers one pending desktop permission approval through `$events/result`.
  Future<bool> respondApproval(ApprovalRequest request, ApprovalDecision decision) async {
    final client = _client;
    if (client == null || !ready || _answering.containsKey(request.eventId)) return false;
    if (!_approvals.containsKey(request.eventId)) return false;
    _answering[request.eventId] = decision;
    problem = null;
    notifyListeners();
    try {
      await client.respondApproval(request, decision);
      if (_client != client) return false;
      _approvals.remove(request.eventId);
      _answering.remove(request.eventId);
      notifyListeners();
      return true;
    } catch (error) {
      if (_client != client) return false;
      _answering.remove(request.eventId);
      problem = _describeApproval(error);
      notifyListeners();
      return false;
    }
  }

  /// Rebuilds the streaming bubble from a follow snapshot's active attempt,
  /// which carries every chunk so far after a resync.
  String _activeAttemptText(SessionSnapshotEvent event) {
    final attempt = event.activeAttempt;
    if (attempt == null) return '';
    final text = StringBuffer();
    for (final timed in attempt.chunks) {
      final chunk = timed.chunk;
      if (chunk is TextDeltaChunk) text.write(chunk.text);
    }
    return text.toString();
  }

  void _rememberToolCalls(Message message) {
    for (final part in message.parts.whereType<ToolCallPart>()) {
      if (part.id.isNotEmpty) _toolCalls[part.id] = part;
    }
  }

  void _event(DshEvent event) {
    if (event is SessionSnapshotEvent) {
      _awaitingSnapshot = false;
      _paging = null;
      if (_modelEpoch == _followModelEpoch) {
        _modelSelection = event.projections.nextModel ?? _modelSelection;
      } else {
        _followModelEpoch = _modelEpoch;
      }
      // A second snapshot of the same open conversation is a reconnect or a
      // follow resync. The host only sends its recent window, so replacing
      // [messages] would drop the paged history and move the reading position;
      // merge the records we have not seen instead.
      final continuing = _snapshotSeen;
      final overlaps =
          !continuing ||
          (event.events.isEmpty ? event.cursor <= _lastSeq : event.events.first.seq <= _lastSeq + 1);
      if (continuing && overlaps) {
        for (final record in event.events) {
          if (record.seq > _lastSeq) {
            _apply(record);
          } else if (record is AssistantMessageEvent) {
            _rememberToolCalls(record.message);
          }
        }
        if (event.cursor > _lastSeq) _lastSeq = event.cursor;
      } else {
        messages.clear();
        _toolCalls.clear();
        _lastSeq = -1;
        _snapshotSeen = true;
        for (final record in event.events) {
          _apply(record);
        }
        if (event.cursor > _lastSeq) _lastSeq = event.cursor;
        _oldestSeq = event.events.isEmpty ? event.cursor + 1 : event.events.first.seq;
        _historyThroughSeq = event.cursor;
        _moreHistory = event.hasMore && event.events.isNotEmpty && (_oldestSeq ?? 0) > 0;
      }
      _setPartial(_activeAttemptText(event));
      if (_moreHistory && _paging == null) unawaited(_older(event));
    } else {
      _apply(event);
    }
    if ((event is SessionSnapshotEvent && !event.hasMore) ||
        event is UserMessageEvent ||
        event is AssistantMessageEvent ||
        event is TurnEndedEvent) {
      unawaited(_cacheActive());
    }
    _scheduleNotify();
  }

  void _apply(DshEvent event) {
    if (event is SessionLogEvent && event.seq > _lastSeq) _lastSeq = event.seq;
    switch (event) {
      case UserMessageEvent():
        final pending = _prompt;
        if (pending != null && event.requestId == pending.id && !pending.seen.isCompleted) {
          pending.seen.complete(true);
        }
        messages.addAll(_remoteMessages(event));
      case AssistantMessageEvent(:final message):
        _rememberToolCalls(message);
        _clearPartial();
        messages.addAll(_remoteMessages(event));
      case ToolCallEvent(:final callId, :final name, :final arguments):
        if (callId.isNotEmpty) _toolCalls[callId] = ToolCallPart(id: callId, name: name, arguments: arguments);
      case ModelSelectedEvent(:final selection):
        if (selection != null) _modelSelection = selection;
      case ApprovalRequestedEvent(:final request):
        if (request.sessionId == active) _approvals[request.eventId] = request;
      case HostRequestCancelledEvent(:final eventId):
        _approvals.remove(eventId);
        _answering.remove(eventId);
      case AssistantChunkEvent(chunk: TextDeltaChunk(:final text)):
        _appendPartial(text);
      case TurnStartedEvent():
        running = true;
      case TurnEndedEvent(:final reason):
        running = false;
        _clearPartial();
        if (!reason.isCompleted) problem = reason.isAborted ? '电脑端已停止' : '电脑端执行未完成，请在电脑上检查';
      default:
        break;
    }
  }

  bool _isGenericHostError(DshRemoteException error) =>
      error.code == 'HOST_ERROR' || error.message.trim() == 'Desktop request failed';

  String _describeModel(Object error) {
    if (error is DshRemoteException) {
      if (error.code == 'METHOD_NOT_ALLOWED') return '电脑端暂不支持切换模型';
      if (error.code == 'session/not-found' || error.code == 'session/removed') return '会话已不可用，请刷新';
      if (!_isGenericHostError(error) && error.message.trim().isNotEmpty) return error.message.trim();
    }
    return '切换模型失败，请稍后重试';
  }

  String _describeModels(Object error) {
    if (error is DshRemoteException) {
      if (error.code == 'METHOD_NOT_ALLOWED') return '电脑端暂不支持读取模型列表';
      if (!_isGenericHostError(error) && error.message.trim().isNotEmpty) return error.message.trim();
    }
    return '无法读取电脑端模型列表，请稍后重试';
  }

  String _describeApproval(Object error) {
    if (error is StateError) return '该审批已失效，请刷新会话';
    if (error is DshRemoteException) {
      if (error.code == 'METHOD_NOT_ALLOWED') return '电脑端暂不支持手机处理审批';
      if (error.code == 'bot/stale' || error.message.contains('no longer')) return '该审批已失效，请刷新会话';
      if (!_isGenericHostError(error) && error.message.trim().isNotEmpty) return error.message.trim();
    }
    return _describe(error);
  }

  @override
  void dispose() {
    _disposed = true;
    _paused = true;
    _watch?.cancel();
    _watch = null;
    _refreshDebounce?.cancel();
    _refreshDebounce = null;
    _cancelScheduledNotify();
    _detach(clearView: true);
    super.dispose();
  }
}

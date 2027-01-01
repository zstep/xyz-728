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
    if (online != null) unawaited(connect(online, resume: active));
  }

  void _detach({required bool clearView}) {
    final keepCache = ready || offline;
    _selection++;
    _refreshDebounce?.cancel();
    _refreshDebounce = null;
    final relay = _relay;
    _relay = null;
    unawaited(_events?.cancel());
    _events = null;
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

  Future<void> connect(DesktopDevice target, {String? resume}) async {
    _detach(clearView: true);
    local = false;
    _viewing = target;
    _offline = false;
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
      _hostEvents?.cancel();
      _hostEvents = client.hostEvents.listen(_onHostEvent);
      unawaited(refreshModels());
      await refresh();
      if (resume != null && ready && sessions.any((s) => s.sessionId == resume)) open(resume);
    } catch (_) {
      if (_relay != relay) return;
      await _markOffline(relay, '连接失败，请检查电脑是否在线后重试', wasReady: false);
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

  Future<void> _markOffline(PengbaoRelay relay, String reason, {required bool wasReady}) async {
    if (_relay != relay) return;
    final target = _viewing ?? relay.device;
    if (partial.isNotEmpty) {
      messages.add({'role': 'assistant', 'content': partial});
      partial = '';
    }
    running = false;
    final keptSessions = List<SessionSummary>.of(sessions);
    final keptMessages = List<CloudJson>.of(messages);
    final keptActive = active;
    _detach(clearView: false);
    _viewing = target;
    _offline = true;
    _connecting = false;
    notice = reason;
    problem = null;
    devices = [
      for (final device in devices)
        if (device.id == relay.device.id && device.online) device.copyWith(online: false) else device,
    ];
    await _cacheActive();
    if (_disposed) return;
    if (keptSessions.isEmpty) await _loadCachedSessions(target.id);
    if (keptActive != null && keptMessages.isEmpty) await _loadCachedMessages(target.id, keptActive);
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
        default:
          return error.message.trim().isNotEmpty ? error.message : '电脑端操作失败，请重试';
      }
    }
    if (error is DshCarrierLostException) return '电脑连接已断开，请重新连接';
    if (error is DshTransportException) return '电脑连接中断，请稍后重试';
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
          open(active);
        } else {
          // The desktop no longer lists this session: never keep watching a
          // stale id or feeding it to a follow request.
          unawaited(_events?.cancel());
          _events = null;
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
    final same = id != null && id == active;
    unawaited(_events?.cancel());
    _events = null;
    active = id;
    messages.clear();
    partial = '';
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
    if (ready && id != null) {
      final client = _client!;
      running = sessions.any((s) => s.sessionId == id && s.running);
      _events = client
          .watch(id)
          .listen(
            (event) {
              if (!identical(_client, client) || active != id) return;
              _event(event);
            },
            onError: (Object error) {
              if (!identical(_client, client) || active != id) return;
              problem = _describe(error);
              running = false;
              if (error is DshRemoteException &&
                  (error.code == 'session/not-found' || error.code == 'session/removed')) {
                active = null;
                messages.clear();
                partial = '';
                _events?.cancel();
                _events = null;
                _scheduleRefresh();
              }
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
      final pending = _pendingModel;
      final created = await client.createSession();
      if (_client != client) return;
      if (created.sessionId.isEmpty) throw const PengbaoFailure('电脑创建会话失败');
      open(created.sessionId);
      if (pending != null) {
        try {
          final selected = await client.setModelResult(
            created.sessionId,
            provider: pending.provider,
            model: pending.model,
            reasoningEffort: pending.reasoningEffort,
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

  void _event(DshEvent event) {
    if (event is SessionSnapshotEvent) {
      messages.clear();
      partial = '';
      _toolCalls.clear();
      if (_modelEpoch == _followModelEpoch) {
        _modelSelection = event.projections.nextModel ?? _modelSelection;
      } else {
        _followModelEpoch = _modelEpoch;
      }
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
        for (final part in message.parts.whereType<ToolCallPart>()) {
          if (part.id.isNotEmpty) _toolCalls[part.id] = part;
        }
        partial = '';
        if (message.text.isNotEmpty) messages.add({'role': 'assistant', 'content': message.text});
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
    _detach(clearView: true);
    super.dispose();
  }
}

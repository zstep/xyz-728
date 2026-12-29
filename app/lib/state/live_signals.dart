// Generic session activity signals for the live activity: which conversations
// run on the connected hosts, which requests wait on the person and what the
// conversation on screen is doing.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../notify/chat_alerts.dart' show approvalText, questionText;
import '../notify/live_activity.dart';
import 'bots_state.dart' show dsBotSessionFilterProvider;
import 'chat_state.dart';
import 'connection_state.dart';
import 'hosts_state.dart';
import 'notify_state.dart' show appForegroundProvider, chatOnScreenProvider;
import 'run_activity.dart';
import 'run_pulse.dart';
import 'session_attention_state.dart';

typedef _Lineage = ({String? title, bool isSubagent, String? parentSessionId});

_Lineage _lineage(SessionSummary s) => (title: s.title, isSubagent: s.isSubagent, parentSessionId: s.parentSessionId);

class _HostRuns {
  _HostRuns(this.host, this.client, this.clock, this.onChange) {
    _sub = client.hostEvents.listen(_onEvent, onError: (_) {});
    if (client.mux.generation != null) unawaited(_list());
  }

  final HostRef host;
  final DshClient client;
  final DateTime Function() clock;
  final void Function() onChange;
  late final StreamSubscription<HostEvent> _sub;
  final Map<String, _Lineage> _info = {};
  final Map<String, DateTime?> _running = {};
  bool _disposed = false;
  bool _listing = false;
  int _readyEpoch = 0;
  bool _listAgain = false;
  final _statusDuringList = <String>{};
  final _infoDuringList = <String>{};

  String _root(String id) {
    var current = id;
    for (var depth = 0; depth < 8; depth++) {
      final parent = _info[current]?.parentSessionId;
      if (!(_info[current]?.isSubagent ?? false) || parent == null || parent.isEmpty) return current;
      current = parent;
    }
    return current;
  }

  List<LiveRun> get runs => [
    for (final MapEntry(:key, :value) in _running.entries)
      LiveRun(
        host,
        key,
        subagent: _info[key]?.isSubagent ?? false,
        root: _root(key),
        since: value,
        title: _info[_root(key)]?.title,
      ),
  ];

  void _onEvent(HostEvent event) {
    if (_disposed) return;
    switch (event) {
      case HostReadyEvent():
        _readyEpoch++;
        if (_listing) {
          _listAgain = true;
        } else {
          unawaited(_list());
        }
      case SessionStatusEvent(:final sessionId, :final running):
        if (_listing) _statusDuringList.add(sessionId);
        if (running == _running.containsKey(sessionId)) return;
        if (running) {
          _running[sessionId] = clock();
        } else {
          _running.remove(sessionId);
        }
        if (!_info.containsKey(sessionId)) unawaited(_list());
        onChange();
      case SessionAddedEvent(:final summary):
        if (_listing) _infoDuringList.add(summary.sessionId);
        _info[summary.sessionId] = _lineage(summary);
      case SessionRemovedEvent(:final sessionId):
        if (_listing) {
          _statusDuringList.add(sessionId);
          _infoDuringList.add(sessionId);
        }
        _info.remove(sessionId);
        if (_running.containsKey(sessionId)) {
          _running.remove(sessionId);
          onChange();
        }
      default:
        break;
    }
  }

  Future<void> _list() async {
    if (_disposed || _listing) return;
    _listing = true;
    final readyEpoch = _readyEpoch;
    _statusDuringList.clear();
    _infoDuringList.clear();
    try {
      final list = await client.listSessions();
      if (_disposed || readyEpoch != _readyEpoch) return;
      final changedInfo = {
        for (final id in _infoDuringList)
          if (_info.containsKey(id)) id: _info[id]!,
      };
      final changedStatus = {
        for (final id in _statusDuringList)
          if (_running.containsKey(id)) id: _running[id],
      };
      _info
        ..clear()
        ..addEntries(
          list.where((s) => !_infoDuringList.contains(s.sessionId)).map((s) => MapEntry(s.sessionId, _lineage(s))),
        )
        ..addAll(changedInfo);
      final was = {..._running};
      _running
        ..clear()
        ..addEntries([
          for (final s in list)
            if (s.running && !_statusDuringList.contains(s.sessionId))
              MapEntry(s.sessionId, was[s.sessionId] ?? s.updatedAt),
        ])
        ..addAll(changedStatus);
      onChange();
    } catch (_) {
      // Unreachable for now: what we knew stays.
    } finally {
      _listing = false;
      _statusDuringList.clear();
      _infoDuringList.clear();
      if (_listAgain && !_disposed) {
        _listAgain = false;
        unawaited(_list());
      }
    }
  }

  void dispose() {
    _disposed = true;
    unawaited(_sub.cancel());
  }
}

class LiveRunsController extends Notifier<List<LiveRun>> {
  final Map<HostRef, _HostRuns> _hosts = {};
  bool _built = false;

  @override
  List<LiveRun> build() {
    _built = false;
    ref.onDispose(() {
      for (final h in _hosts.values) {
        h.dispose();
      }
      _hosts.clear();
    });
    ref.listen(localConnectionProvider, (_, next) => _attach(HostRef.local, next.value), fireImmediately: true);
    ref.listen(passiveActiveConnectionProvider, (_, conn) {
      final host = conn == null || conn.isLocal ? null : ref.read(activeHostProvider);
      for (final other in [..._hosts.keys]) {
        if (!other.isLocal && other != host) _attach(other, null);
      }
      if (host != null && !host.isLocal) _attach(host, conn);
    }, fireImmediately: true);
    _built = true;
    return _collect();
  }

  void _attach(HostRef host, HostConnection? connection) {
    final current = _hosts[host];
    if (current != null && identical(current.client, connection?.client)) return;
    current?.dispose();
    _hosts.remove(host);
    if (connection != null) {
      _hosts[host] = _HostRuns(host, connection.client, DateTime.now, _changed);
    }
    _changed();
  }

  List<LiveRun> _collect() => [for (final h in _hosts.values) ...h.runs];

  void _changed() {
    if (!_built) return;
    final next = _collect();
    if (next.length != state.length || !next.toSet().containsAll(state)) state = next;
  }
}

final liveRunsProvider = NotifierProvider<LiveRunsController, List<LiveRun>>(LiveRunsController.new);

const _inlineApprovableTools = {'bash', 'pwsh', 'write', 'edit', 'str_replace_editor', 'web_fetch'};

bool _isPlanReview(UserQuestionRequest request) => request.questions.any((q) => q.intent?['kind'] == 'plan-review');

class _HostPending {
  _HostPending(this.host, this.client, this.settle, this.onChange) {
    _sub = client.hostEvents.listen(_onEvent, onError: (_) {});
    _refresh();
  }

  final HostRef host;
  final DshClient client;
  final Duration settle;
  final void Function() onChange;
  late final StreamSubscription<HostEvent> _sub;
  final Map<String, _Lineage> _info = {};
  final Set<String> _ripe = {};
  final Map<String, Timer> _timers = {};
  List<LivePending> _pending = const [];
  bool _disposed = false;
  bool _listing = false;

  List<LivePending> get pending => _pending;

  String _root(String id) {
    var current = id;
    for (var depth = 0; depth < 8; depth++) {
      final parent = _info[current]?.parentSessionId;
      if (!(_info[current]?.isSubagent ?? false) || parent == null || parent.isEmpty) return current;
      current = parent;
    }
    return current;
  }

  void _onEvent(HostEvent event) {
    if (_disposed) return;
    switch (event) {
      case ApprovalRequestedEvent() || UserQuestionRequestedEvent() || HostRequestCancelledEvent() || HostReadyEvent():
        _refresh();
      case SessionAddedEvent(:final summary):
        _info[summary.sessionId] = _lineage(summary);
        if (_pending.isNotEmpty) _refresh();
      case SessionRemovedEvent(:final sessionId):
        _info.remove(sessionId);
        _refresh();
      default:
        break;
    }
  }

  void _refresh() {
    if (_disposed) return;
    final live = <String>{};
    final out = <LivePending>[];
    var needLineage = false;
    for (final event in client.mux.pendingRequests) {
      final String eventId;
      final String sessionId;
      final bool question;
      final bool approvable;
      final String? detail;
      switch (event) {
        case ApprovalRequestedEvent(:final request):
          eventId = request.eventId;
          sessionId = request.sessionId;
          question = false;
          approvable = request.callId != null && _inlineApprovableTools.contains(request.toolName);
          detail = approvalText(request);
        case UserQuestionRequestedEvent(:final request):
          eventId = request.eventId;
          sessionId = request.sessionId;
          final plan = _isPlanReview(request);
          question = !plan;
          approvable = false;
          detail = plan ? null : questionText(request);
        default:
          continue;
      }
      if (eventId.isEmpty) continue;
      live.add(eventId);
      if (!_info.containsKey(sessionId)) needLineage = true;
      if (settle > Duration.zero && !_ripe.contains(eventId)) {
        _timers.putIfAbsent(
          eventId,
          () => Timer(settle, () {
            _timers.remove(eventId);
            _ripe.add(eventId);
            _refresh();
          }),
        );
        continue;
      }
      out.add(
        LivePending(
          host: host,
          sessionId: _root(sessionId),
          key: eventId,
          question: question,
          approvable: approvable,
          detail: detail,
        ),
      );
    }
    _ripe.retainAll(live);
    for (final id in [..._timers.keys]) {
      if (!live.contains(id)) _timers.remove(id)?.cancel();
    }
    if (needLineage && live.isNotEmpty && client.mux.generation != null) {
      unawaited(_list());
    }
    if (out.length != _pending.length || !out.toSet().containsAll(_pending)) {
      _pending = out;
      onChange();
    }
  }

  Future<void> _list() async {
    if (_disposed || _listing) return;
    _listing = true;
    try {
      for (final s in await client.listSessions()) {
        if (_disposed) return;
        _info[s.sessionId] = _lineage(s);
      }
      if (!_disposed) _refresh();
    } catch (_) {
      // Unreachable for now: raw session id remains usable until lineage arrives.
    } finally {
      _listing = false;
    }
  }

  void dispose() {
    _disposed = true;
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    unawaited(_sub.cancel());
  }
}

class LiveHostPendingController extends Notifier<List<LivePending>> {
  final Map<HostRef, _HostPending> _hosts = {};
  bool _built = false;

  @override
  List<LivePending> build() {
    _built = false;
    final settle = ref.watch(pendingSettleProvider);
    ref.onDispose(() {
      for (final h in _hosts.values) {
        h.dispose();
      }
      _hosts.clear();
    });
    ref.listen(localConnectionProvider, (_, next) => _attach(HostRef.local, next.value, settle), fireImmediately: true);
    ref.listen(passiveActiveConnectionProvider, (_, conn) {
      final host = conn == null || conn.isLocal ? null : ref.read(activeHostProvider);
      for (final other in [..._hosts.keys]) {
        if (!other.isLocal && other != host) _attach(other, null, settle);
      }
      if (host != null && !host.isLocal) _attach(host, conn, settle);
    }, fireImmediately: true);
    _built = true;
    return _collect();
  }

  void _attach(HostRef host, HostConnection? connection, Duration settle) {
    final current = _hosts[host];
    if (current != null && identical(current.client, connection?.client)) return;
    current?.dispose();
    _hosts.remove(host);
    if (connection != null) {
      _hosts[host] = _HostPending(host, connection.client, settle, _changed);
    }
    _changed();
  }

  List<LivePending> _collect() => [for (final h in _hosts.values) ...h.pending];

  void _changed() {
    if (!_built) return;
    final next = _collect();
    if (next.length != state.length || !next.toSet().containsAll(state)) state = next;
  }
}

final liveHostPendingProvider = NotifierProvider<LiveHostPendingController, List<LivePending>>(
  LiveHostPendingController.new,
);

/// What the conversation [s] is doing; [activity] is [runActivityOf] of [s].
LiveFocus liveFocusOf(HostRef host, String sessionId, ChatState s, RunActivity? activity, {bool compacting = false}) {
  final approval = s.openApproval;
  final question = approval == null ? s.questions.firstOrNull : null;
  final isPlan = question != null && _isPlanReview(question);
  return LiveFocus(
    host: host,
    sessionId: sessionId,
    title: s.title,
    activity: activity?.kind,
    compacting: compacting,
    waitingKey: approval?.eventId ?? question?.eventId,
    waitingQuestion: question != null && !isPlan,
    waitingApprovable: approval != null && approval.callId != null && _inlineApprovableTools.contains(approval.toolName),
  );
}

final livePendingProvider = Provider<List<LivePending>>((ref) {
  final host = ref.watch(activeHostProvider);
  final hostPending = ref.watch(liveHostPendingProvider);
  final pending = ref.watch(pendingInteractionsProvider);
  final focus = ref.watch(liveFocusProvider);
  final own = focus?.waitingKey;
  final out = <LivePending>[];
  final covered = <(HostRef, String)>{};
  if (focus != null && own != null) {
    final matched = hostPending
        .where((p) => p.host == focus.host && p.sessionId == focus.sessionId && p.key == own)
        .firstOrNull;
    out.add(
      LivePending(
        host: focus.host,
        sessionId: focus.sessionId,
        key: own,
        question: focus.waitingQuestion,
        approvable: focus.waitingApprovable,
        detail: matched?.detail,
      ),
    );
    covered.add((focus.host, focus.sessionId));
    for (final item in hostPending) {
      if (item.host == focus.host && item.sessionId == focus.sessionId && item.key == own) continue;
      out.add(item);
      covered.add((item.host, item.sessionId));
    }
  } else {
    for (final item in hostPending) {
      out.add(item);
      covered.add((item.host, item.sessionId));
    }
  }
  for (final MapEntry(:key, :value) in pending.entries) {
    if (covered.contains((host, key))) continue;
    out.add(
      LivePending(
        host: host,
        sessionId: key,
        key: value.name,
        question: value == PendingKind.question,
        approvable: false,
        syntheticKey: true,
      ),
    );
  }
  return out;
});

class LiveCompactingController extends Notifier<bool> {
  LiveCompactingController(this.sessionId);
  final String sessionId;

  @override
  bool build() {
    final pulse = ref.watch(runPulseProvider(sessionId));
    void listener() {
      final compacting = pulse.compactingSince != null;
      if (compacting != state) state = compacting;
    }

    pulse.addListener(listener);
    ref.onDispose(() => pulse.removeListener(listener));
    return pulse.compactingSince != null;
  }
}

final liveCompactingProvider = NotifierProvider.autoDispose.family<LiveCompactingController, bool, String>(
  LiveCompactingController.new,
);

class LiveFocusController extends Notifier<LiveFocus?> {
  @override
  LiveFocus? build() => null;

  void report(LiveFocus? focus) {
    if (!ref.mounted) return;
    if (focus != state) state = focus;
  }
}

final liveFocusProvider = NotifierProvider<LiveFocusController, LiveFocus?>(LiveFocusController.new);

final liveSignalsProvider = Provider<LiveSignals>((ref) {
  final rawFocus = ref.watch(liveFocusProvider);
  final skipDsBot = ref.watch(dsBotSessionFilterProvider);
  final focus = rawFocus != null && skipDsBot(rawFocus.host, rawFocus.sessionId) ? null : rawFocus;
  final runs = [
    for (final r in ref.watch(liveRunsProvider))
      if (!skipDsBot(r.host, r.sessionId) && !skipDsBot(r.host, r.root)) r,
  ];
  final pending = [
    for (final p in ref.watch(livePendingProvider))
      if (!skipDsBot(p.host, p.sessionId)) p,
  ];
  return LiveSignals(focus: focus, runs: runs, pending: pending);
});

final liveViewedProvider = Provider<bool>((ref) {
  final focus = ref.watch(liveFocusProvider);
  return focus != null && ref.watch(appForegroundProvider) && ref.watch(chatOnScreenProvider);
});

// Mobile work-team controller: collects what the phone may actually see —
// phone-allowed DS Bot collaboration endpoints (`pengbao-works`,
// `pengbao-work-detail`, `notices`, `schedules`, room todos, approvals) and the
// authenticated cloud workspace (`/api/v1/bots/*`, capability-probed) — keeps
// it cached per account/device and never substitutes one execution source for
// another.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'pengbao_bot_host.dart';
import 'pengbao_chat_cache.dart';
import 'pengbao_service.dart';
import 'pengbao_work.dart';

extension CloudRunWorkEvidence on CloudRun {
  CloudDataRefundEvidence? get dataRefund => CloudDataRefundEvidence.fromOutput(output);
  ExternalApproval? get externalApproval => ExternalApproval.fromOutput(output);
}

class WorkActionOutcome {
  const WorkActionOutcome.ok([this.message]) : ok = true;
  const WorkActionOutcome.failed(this.message) : ok = false;
  final bool ok;
  final String? message;
}

class RoomTodo {
  const RoomTodo({required this.id, required this.text, this.done = false, this.createdAt});
  factory RoomTodo.fromJson(Object? json) {
    final map = workMap(json);
    return RoomTodo(
      id: workString(map['id']),
      text: workString(map['text']),
      done: workBool(map['done']),
      createdAt: workTime(map['createdAt']),
    );
  }
  final String id;
  final String text;
  final bool done;
  final DateTime? createdAt;
}

class PengbaoWorkController extends ChangeNotifier {
  PengbaoWorkController(this.host) : cloud = host.cloud {
    host.addListener(_onHost);
    _bindDevice(initial: true);
    final cached = _cache?.workData(account, 'cloud:work');
    if (cached != null) {
      _cloud = CloudWorkSnapshot.fromJson(cached);
      _cloudLoaded = true;
      _cloudFromCache = true;
    }
  }

  final PengbaoBotHost host;
  final PengbaoCloud cloud;
  String get account => cloud.account;
  PengbaoChatCache? get _cache => PengbaoChatCache.instance;
  String get _deviceKey => host.deviceId ?? 'local';

  String? _boundDevice;
  int _gen = 0;
  bool _disposed = false;
  bool _wasReady = false;
  int _lastRevision = -1;
  Timer? _debounce;
  Timer? _poll;
  bool _refreshing = false;

  WorkWorks _works = const WorkWorks();
  List<WorkNotice> _notices = const [];
  String _noticesBoot = '';
  int _noticesSeq = 0;
  WorkSchedules _schedules = const WorkSchedules();
  final Map<String, WorkDetail> _details = {};
  List<WorkDispatch> _dispatches = const [];
  final Map<String, WorkFeedback> _feedback = {};
  final Map<String, List<RoomTodo>> _roomTodos = {};
  final Set<String> _busy = {};
  String? _problem;
  String? _cloudProblem;
  CloudWorkSnapshot _cloud = const CloudWorkSnapshot();
  bool _cloudLoaded = false;
  bool _cloudFromCache = false;
  bool _cloudLoading = false;
  final Map<String, bool> _caps = {};

  // ── Getters ──────────────────────────────────────────────────────────────

  bool get ready => host.ready;
  bool get worksAvailable => _caps['works'] != false;
  bool get noticesAvailable => _caps['notices'] != false;
  bool get schedulesAvailable => _caps['schedules'] != false;
  bool get worksFromCache => !host.ready && _works.works.isNotEmpty;
  String? get problem => _problem;
  WorkWorks get works => _works;
  List<WorkNotice> get notices => _notices;
  WorkSchedules get schedules => _schedules;
  List<WorkDispatch> get dispatches => _dispatches;
  CloudWorkSnapshot get cloudWork => _cloud;
  bool get cloudLoaded => _cloudLoaded;
  bool get cloudFromCache => _cloudFromCache;
  bool get cloudLoading => _cloudLoading;
  String? get cloudProblem => _cloudProblem;
  bool isBusy(String key) => _busy.contains(key);

  /// Whether the cloud workspace has been deployed on the server we reached.
  bool get cloudAvailable => _cloudLoaded && !_cloud.unavailable.contains('installs');

  List<WorkApproval> get approvals {
    final out = <WorkApproval>[];
    for (final item in host.approvals) {
      final bot = host.team?.bot(item.botId);
      out.add(WorkApproval.fromDsBot(item, botName: bot?.name));
    }
    for (final item in _cloud.approvals) {
      out.add(WorkApproval.fromCloud(item.toJson()));
    }
    return out;
  }

  List<WorkApproval> get pendingApprovals => approvals.where((item) => item.pending).toList();

  List<RoomTodo> roomTodos(String? roomId) {
    if (roomId == null) return const [];
    final override = _roomTodos[roomId];
    if (override != null) return override;
    return [for (final row in host.roomTodos(roomId)) RoomTodo.fromJson(row)];
  }

  /// Todos needing the user: approvals, waiting dispatches, paused/waiting
  /// works, room to-dos and cloud runs waiting for approval.
  List<({String id, String title, String subtitle, WorkSource source, String kind})> get todos {
    final out = <({String id, String title, String subtitle, WorkSource source, String kind})>[];
    for (final approval in pendingApprovals) {
      out.add((
        id: 'approval:${approval.source.name}:${approval.id}',
        title: '待审批：${approval.title}',
        subtitle: approval.summary,
        source: approval.source,
        kind: 'approval',
      ));
    }
    for (final dispatch in _dispatches.where((item) => item.waiting)) {
      out.add((
        id: 'dispatch:${dispatch.id}',
        title: '等待发送：${dispatch.targetName}',
        subtitle: '电脑离线，恢复后由你确认发送',
        source: dispatch.source,
        kind: 'dispatch',
      ));
    }
    for (final work in _works.works) {
      final task = work.businessTask;
      if (task != null) {
        final approval = task.approval;
        if (approval != null && approval.pending) {
          out.add((
            id: 'business-approval:${work.id}',
            title: '${approval.isExternal ? '数智报告待审批' : '业务任务待审批'}：${task.title ?? (task.taskId.isEmpty ? work.titleLabel : task.taskId)}',
            subtitle: approval.summary,
            source: WorkSource.computer,
            kind: approval.isExternal ? 'externalApproval' : 'businessApproval',
          ));
        }
        final followUp = task.followUp;
        if (followUp != null && !followUp.done) {
          out.add((
            id: 'business-followup:${work.id}',
            title: '待复查：${task.title ?? (task.taskId.isEmpty ? work.titleLabel : task.taskId)}',
            subtitle: followUp.label,
            source: WorkSource.computer,
            kind: 'businessFollowup',
          ));
        }
        if (approval == null || !approval.pending) {
          if (work.status == 'needs_verification' || work.status == 'waiting' || work.status == 'paused' || task.canRetry) {
            out.add((
              id: 'work:${work.id}',
              title: task.canRetry ? '待处理：${task.title ?? work.titleLabel}' : work.titleLabel,
              subtitle: '${task.statusLabel}${task.error == null ? '' : ' · ${task.error}'}',
              source: work.source,
              kind: 'work',
            ));
          }
        }
        continue;
      }
      if (work.status == 'needs_verification' || work.status == 'waiting' || work.status == 'paused') {
        out.add((
          id: 'work:${work.id}',
          title: work.status == 'needs_verification' ? '待验收：${work.titleLabel}' : work.titleLabel,
          subtitle: work.summary ?? '${work.assigneeLabel} · ${work.statusLabel}',
          source: work.source,
          kind: 'work',
        ));
      }
    }
    for (final run in _cloud.runs) {
      final external = run.externalApproval;
      if (external != null && external.pending) {
        out.add((
          id: 'external:${run.id}',
          title: '数智报告待审批：${run.taskName.isEmpty ? run.taskId : run.taskName}',
          subtitle: '${external.summary}${run.dataRefund == null ? '' : ' · ${run.dataRefund!.snapshotLabel}'}',
          source: WorkSource.cloud,
          kind: 'externalApproval',
        ));
      } else if (run.waitingApproval) {
        out.add((
          id: 'cloudrun:${run.id}',
          title: '云端任务待审批：${run.taskName.isEmpty ? run.taskId : run.taskName}',
          subtitle: run.refundAudit?.snapshotLabel ?? run.dataRefund?.snapshotLabel ?? '等待审批后继续',
          source: WorkSource.cloud,
          kind: 'cloudrun',
        ));
      }
    }
    final roomId = host.activeRoomId;
    if (roomId != null) {
      for (final todo in roomTodos(roomId).where((item) => !item.done)) {
        out.add((
          id: 'roomtodo:${todo.id}',
          title: todo.text,
          subtitle: '群聊待办',
          source: WorkSource.computer,
          kind: 'roomtodo',
        ));
      }
    }
    return out;
  }

  int get pendingCount => pendingApprovals.length + _dispatches.where((item) => item.waiting).length + _cloud.unreadCount;

  String? currentProgress({String? activeConversation, bool phoneGenerating = false}) {
    if (phoneGenerating) return '手机处理中';
    final latest = _dispatches.isEmpty ? null : _dispatches.first;
    if (host.streaming && latest != null && latest.source == WorkSource.computer) return '电脑处理中';
    if (latest != null && latest.active) {
      final work = _matchingWork(latest);
      if (work != null) return work.statusLabel;
    }
    if (host.approvals.isNotEmpty) return '待审批 ${host.approvals.length}';
    final active = _works.active;
    if (active.isNotEmpty) return '${active.first.statusLabel} · ${active.first.titleLabel}';
    if (_cloud.pendingApprovals.isNotEmpty) return '云端待审批 ${_cloud.pendingApprovals.length}';
    return null;
  }

  WorkItem? _matchingWork(WorkDispatch dispatch) {
    for (final work in _works.works) {
      if (dispatch.targetKind == DispatchTargetKind.desktopRoom && work.roomId == dispatch.targetId) return work;
      if (dispatch.targetKind == DispatchTargetKind.desktopBot && work.botId == dispatch.targetId) return work;
    }
    return null;
  }

  // ── Lifecycle & cache ────────────────────────────────────────────────────

  void _bindDevice({bool initial = false}) {
    final device = host.deviceId;
    if (!initial && device == _boundDevice) return;
    _gen++;
    _boundDevice = device;
    _refreshing = false;
    _debounce?.cancel();
    _poll?.cancel();
    _problem = null;
    _details.clear();
    _roomTodos.clear();
    _caps.clear();
    _works = const WorkWorks();
    _notices = const [];
    _noticesBoot = '';
    _noticesSeq = 0;
    _schedules = const WorkSchedules();
    _dispatches = const [];
    final cache = _cache;
    if (cache != null) {
      final key = _deviceKey;
      final works = cache.workData(account, 'works:$key');
      if (works != null) {
        _works = WorkWorks.fromJson(works);
      }
      final notices = cache.workData(account, 'notices:$key');
      if (notices != null) {
        _noticesBoot = workString(notices['boot']);
        _noticesSeq = workInt(notices['seq']) ?? 0;
        _notices = [for (final row in workList(notices['items'])) WorkNotice.fromJson(row)];
      }
      final schedules = cache.workData(account, 'schedules:$key');
      if (schedules != null) _schedules = WorkSchedules.fromJson(schedules);
      final dispatches = cache.workData(account, 'dispatches:$key');
      if (dispatches != null) {
        _dispatches = [for (final row in workList(dispatches['items'])) WorkDispatch.fromJson(row)];
      }
      final feedback = cache.workData(account, 'feedback');
      if (feedback != null) {
        for (final entry in feedback.entries) {
          _feedback[entry.key] = WorkFeedback.fromJson(entry.value);
        }
      }
    }
    _wasReady = host.ready;
    _lastRevision = host.revision;
    if (host.ready) _scheduleRefresh(immediate: true);
    if (!initial) _safeNotify();
  }

  CloudWorkSnapshot _loadCachedCloud() {
    final raw = _cache?.workData(account, 'cloud:work');
    if (raw == null) return const CloudWorkSnapshot();
    return CloudWorkSnapshot.fromJson(raw);
  }

  void _onHost() {
    if (_disposed) return;
    if (host.deviceId != _boundDevice) {
      _bindDevice();
      return;
    }
    final ready = host.ready;
    if (ready) {
      if (!_wasReady || host.revision != _lastRevision) {
        _lastRevision = host.revision;
        _roomTodos.clear();
        _scheduleRefresh();
      }
      _poll ??= Timer.periodic(const Duration(seconds: 20), (_) {
        if (!_disposed && host.ready) unawaited(_refreshHostWork(quiet: true));
      });
    } else {
      _poll?.cancel();
      _poll = null;
      if (_wasReady) _problem = null;
    }
    _wasReady = ready;
    _syncDeliveredDispatches();
    _safeNotify();
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  void _scheduleRefresh({bool immediate = false}) {
    _debounce?.cancel();
    _debounce = Timer(immediate ? Duration.zero : const Duration(milliseconds: 180), () {
      if (!_disposed && host.ready) unawaited(_refreshHostWork());
    });
  }

  // ── Desktop phone-allowed reads ──────────────────────────────────────────

  Future<void> _refreshHostWork({bool quiet = false}) async {
    if (!host.ready || _refreshing) return;
    _refreshing = true;
    final gen = _gen;
    final device = _deviceKey;
    var changed = false;
    try {
      if (_caps['works'] != false) {
        try {
          final raw = await host.call('pengbao-works', {'limit': 100});
          if (gen != _gen || _disposed) return;
          final parsed = WorkWorks.fromJson(raw);
          _works = parsed;
                _caps['works'] = true;
          _cache?.saveWorkData(account, 'works:$device', parsed.toJson());
          changed = true;
        } catch (error) {
          if (gen != _gen || _disposed) return;
          if (isUnavailableEndpoint(error)) {
            _caps['works'] = false;
          } else if (!quiet) {
            _problem = workFailureOf(error).message;
          }
        }
      }
      if (_caps['notices'] != false) {
        try {
          final raw = await host.call('notices', {
            if (_noticesBoot.isNotEmpty) 'boot': _noticesBoot,
            if (_noticesSeq > 0) 'since': _noticesSeq,
          });
          if (gen != _gen || _disposed) return;
          final parsed = WorkNotices.fromJson(raw);
          if (parsed.reset || (parsed.boot.isNotEmpty && _noticesBoot.isNotEmpty && parsed.boot != _noticesBoot)) {
            _notices = parsed.notices;
          } else {
            final seen = _notices.map((item) => item.seq).toSet();
            _notices = [..._notices, ...parsed.notices.where((item) => seen.add(item.seq))];
          }
          if (_notices.length > 100) _notices = _notices.sublist(_notices.length - 100);
          if (parsed.boot.isNotEmpty) _noticesBoot = parsed.boot;
          _noticesSeq = parsed.seq > _noticesSeq ? parsed.seq : _noticesSeq;
          _caps['notices'] = true;
          _cache?.saveWorkData(account, 'notices:$device', {
            'boot': _noticesBoot,
            'seq': _noticesSeq,
            'items': [for (final notice in _notices) notice.toJson()],
          });
          changed = true;
        } catch (error) {
          if (gen != _gen || _disposed) return;
          if (isUnavailableEndpoint(error)) {
            _caps['notices'] = false;
          } else if (!quiet) {
            _problem = workFailureOf(error).message;
          }
        }
      }
      if (_caps['schedules'] != false) {
        try {
          final raw = await host.call('schedules', {});
          if (gen != _gen || _disposed) return;
          _schedules = WorkSchedules.fromJson(raw);
          _caps['schedules'] = true;
          _cache?.saveWorkData(account, 'schedules:$device', {
            'available': _schedules.available,
            if (_schedules.reason != null) 'reason': _schedules.reason,
            'tasks': [
              for (final task in _schedules.tasks)
                {
                  'id': task.id,
                  'title': task.title,
                  'state': task.state,
                  if (task.scheduledAt != null) 'scheduledAt': task.scheduledAt!.millisecondsSinceEpoch,
                  if (task.kind != null) 'kind': task.kind,
                  if (task.botId != null) 'botId': task.botId,
                  if (task.sessionId != null) 'sessionId': task.sessionId,
                  if (task.roomId != null) 'roomId': task.roomId,
                },
            ],
          });
          changed = true;
        } catch (error) {
          if (gen != _gen || _disposed) return;
          if (isUnavailableEndpoint(error)) {
            _caps['schedules'] = false;
          } else if (!quiet) {
            _problem = workFailureOf(error).message;
          }
        }
      }
      if (changed) _problem = null;
    } finally {
      if (gen == _gen) _refreshing = false;
      if (changed && !_disposed) _safeNotify();
    }
  }

  /// A matching desktop approval from `state.work.approvals`; local business
  /// task decisions are only offered when `approval-answer` can validate this
  /// real approval (answerable, owner, target and freshness are host-checked).
  WorkApproval? hostApprovalFor(BusinessApproval approval) {
    final id = approval.id;
    if (id == null || id.isEmpty) return null;
    for (final item in host.approvals) {
      if (item.id == id) {
        return WorkApproval.fromDsBot(item, botName: host.team?.bot(item.botId)?.name);
      }
    }
    return null;
  }

  Future<WorkDetail?> loadWorkDetail(String id, {bool refresh = false}) async {
    if (!refresh) {
      final cached = _details[id];
      if (cached != null) return cached;
    }
    final device = _deviceKey;
    if (!refresh) {
      final rawCached = _cache?.workData(account, 'detail:$device:$id');
      if (rawCached != null) {
        try {
          final detail = WorkDetail.fromJson(rawCached);
          _details[id] = detail;
          return detail;
        } on Object {
          // Ignore a damaged cache row and refetch.
        }
      }
    }
    if (!host.ready || _caps['works'] == false) return null;
    try {
      final raw = await host.call('pengbao-work-detail', {'id': id});
      final detail = WorkDetail.fromJson(raw);
      _details[id] = detail;
      _cache?.saveWorkData(account, 'detail:$device:$id', _detailJson(detail));
      return detail;
    } catch (error) {
      final failure = workFailureOf(error);
      _problem = failure.message;
      if (isUnavailableEndpoint(error)) _caps['works'] = false;
      if (failure.status == 404) _scheduleRefresh();
      _safeNotify();
      return null;
    }
  }

  /// Refreshes one work detail from the desktop host (busy-guarded for
  /// repeated taps and re-reads after external approval).
  Future<WorkDetail?> refreshWorkDetail(String id) async {
    final key = 'detail:$id';
    if (!_busy.add(key)) return _details[id];
    _safeNotify();
    try {
      return await loadWorkDetail(id, refresh: true);
    } finally {
      _busy.remove(key);
      _safeNotify();
    }
  }

  Map<String, dynamic> _detailJson(WorkDetail detail) => {
    'work': detail.work.toJson(),
    if (detail.businessTask != null) 'businessTask': detail.businessTask!.raw,
    'calls': [
      for (final call in detail.calls)
        {
          'id': call.id,
          'parentWorkId': call.parentWorkId,
          'childWorkId': call.childWorkId,
          'callerName': call.callerName,
          'calleeName': call.calleeName,
          'status': call.status,
          'deliveryStatus': call.deliveryStatus,
          'resultSummary': call.resultSummary,
          'error': call.error,
        },
    ],
    'waits': [
      for (final wait in detail.waits)
        {'id': wait.id, 'workId': wait.workId, 'kind': wait.kind, 'status': wait.status, 'targetWorkId': wait.targetWorkId},
    ],
    'inbox': [
      for (final row in detail.inbox)
        {
          'seq': row.seq,
          'kind': row.kind,
          'status': row.status,
          'senderBotId': row.senderBotId,
          'bodyPreview': row.bodyPreview,
          if (row.createdAt != null) 'createdAt': row.createdAt!.millisecondsSinceEpoch,
        },
    ],
  };

  // ── Cloud workspace (authenticated, capability-probed) ───────────────────

  Future<void> loadCloudWork({bool quiet = false}) async {
    if (_cloudLoading) return;
    _cloudLoading = true;
    if (!quiet) _safeNotify();
    try {
      final snapshot = await cloud.cloudWorkSnapshot();
      if (_disposed) return;
      _cloud = snapshot;
      _cloudLoaded = true;
      _cloudFromCache = false;
      _cloudProblem = snapshot.serviceAvailable ? null : snapshot.limitation;
      _cache?.saveWorkData(account, 'cloud:work', snapshot.toJson());
    } catch (error) {
      if (_disposed) return;
      final failure = workFailureOf(error);
      _cloudProblem = failure.message;
      if (!_cloudLoaded) {
        _cloud = _loadCachedCloud();
        if (_cloud.hasAny || _cloud.loadedAt != null) {
          _cloudLoaded = true;
          _cloudFromCache = true;
        }
      } else if (_cloud.hasAny || _cloud.unavailable.isNotEmpty) {
        // Keep the last good snapshot as read-only cache while offline.
        _cloudFromCache = true;
      }
    } finally {
      _cloudLoading = false;
      _safeNotify();
    }
  }

  Future<CloudRunDetail?> loadCloudRunDetail(String runId) async {
    try {
      final detail = await cloud.loadCloudRun(runId);
      if (detail == null) {
        _cloudProblem = '当前服务端尚未提供云端运行详情';
        _safeNotify();
        return null;
      }
      return detail;
    } catch (error) {
      _cloudProblem = workFailureOf(error).message;
      _safeNotify();
      return null;
    }
  }

  Future<WorkActionOutcome> decideApproval(WorkApproval approval, {required bool approve, String? note, bool requestChanges = false}) async {
    if (!approval.canDecide) return const WorkActionOutcome.failed('当前账号无权审批该任务');
    final key = 'approval:${approval.source.name}:${approval.id}';
    if (!_busy.add(key)) return const WorkActionOutcome.failed('正在处理，请稍候');
    _safeNotify();
    try {
      if (approval.kind == WorkApprovalKind.permission) {
        if (!host.ready || host.readOnly) return const WorkActionOutcome.failed('电脑离线或只读，审批需电脑在线后处理');
        await host.call('approval-answer', {'id': approval.id, 'choice': approve ? 'allow' : 'reject'});
        unawaited(host.refreshState());
        _scheduleRefresh();
        return WorkActionOutcome.ok(approve ? '已允许' : '已拒绝');
      }
      final decision = approve && !requestChanges;
      String? decisionNote;
      if (!decision) {
        final trimmed = (note ?? '').trim();
        if (requestChanges) {
          decisionNote = trimmed.isEmpty ? '要求修改' : '要求修改：$trimmed';
        } else if (trimmed.isNotEmpty) {
          decisionNote = trimmed;
        }
      }
      final result = await cloud.decideCloudApproval(approval.id, approve: decision, note: decisionNote);
      if (result == null) {
        _cloudProblem = '当前服务端尚未提供云端审批接口';
        return const WorkActionOutcome.failed('当前服务端尚未提供云端审批接口');
      }
      _cloud = _cloud.copyWith(
        approvals: [
          for (final item in _cloud.approvals)
            if (item.id == approval.id) result.approval else item,
        ],
        runs: [
          for (final run in _cloud.runs)
            if (result.run != null && run.id == result.run!.id) result.run! else run,
        ],
      );
      _cache?.saveWorkData(account, 'cloud:work', _cloud.toJson());
      unawaited(loadCloudWork(quiet: true));
      return WorkActionOutcome.ok(approve && !requestChanges ? '已通过' : (requestChanges ? '已要求修改' : '已拒绝'));
    } catch (error) {
      final failure = workFailureOf(error);
      if (failure.status == 409 || failure.status == 404) {
        if (approval.kind == WorkApprovalKind.permission) {
          unawaited(host.refreshState());
          _scheduleRefresh();
        } else {
          unawaited(loadCloudWork(quiet: true));
        }
        return WorkActionOutcome.failed('${failure.message}，已刷新最新状态');
      }
      if (failure.status == 403) return WorkActionOutcome.failed('当前账号无权审批该任务');
      return WorkActionOutcome.failed(failure.message);
    } finally {
      _busy.remove(key);
      _safeNotify();
    }
  }

  Future<WorkActionOutcome> cancelWork(WorkItem work) => _workAction(
    'work:${work.id}',
    'cancel-work',
    {'id': work.id},
    ok: '已请求取消，等待电脑确认',
  );

  Future<WorkActionOutcome> resumeWork(WorkItem work) => _workAction(
    'work:${work.id}',
    'resume-work',
    {'id': work.id},
    ok: '已恢复工作',
  );

  Future<WorkActionOutcome> abandonWork(WorkItem work) => _workAction(
    'wait:${work.id}',
    'abandon-work',
    {'id': work.id},
    ok: '已放弃等待',
  );

  Future<WorkActionOutcome> _workAction(String key, String endpoint, Map<String, Object?> payload, {required String ok}) async {
    if (!host.ready || host.readOnly) return const WorkActionOutcome.failed('电脑离线或只读，需电脑在线后处理');
    if (!_busy.add(key)) return const WorkActionOutcome.failed('正在处理，请稍候');
    _safeNotify();
    try {
      await host.call(endpoint, payload);
      _scheduleRefresh();
      return WorkActionOutcome.ok(ok);
    } catch (error) {
      final failure = workFailureOf(error);
      if (failure.status == 409 || failure.status == 404) _scheduleRefresh();
      return WorkActionOutcome.failed(failure.message);
    } finally {
      _busy.remove(key);
      _safeNotify();
    }
  }

  Future<WorkActionOutcome> cancelRoomTask(String roomId, String taskId) => _workAction(
    'roomtask:$taskId',
    'task-cancel',
    {'roomId': roomId, 'id': taskId},
    ok: '已取消群任务',
  );

  Future<WorkActionOutcome> noteRoomTask(String roomId, String taskId, String text) {
    if (text.trim().isEmpty) return Future.value(const WorkActionOutcome.failed('请输入补充说明'));
    return _workAction(
      'roomtask:$taskId',
      'task-note',
      {'roomId': roomId, 'id': taskId, 'text': text.trim()},
      ok: '已补充说明并通知负责 Bot',
    );
  }

  Future<WorkActionOutcome> setRoomTodo(String roomId, String todoId, {required bool done}) =>
      _roomTodoAction('roomtodo:$todoId', {'roomId': roomId, 'id': todoId, 'done': done}, done ? '已完成待办' : '已恢复待办');

  Future<WorkActionOutcome> removeRoomTodo(String roomId, String todoId) =>
      _roomTodoAction('roomtodo:$todoId', {'roomId': roomId, 'id': todoId, 'action': 'remove'}, '已移除待办');

  Future<WorkActionOutcome> clearDoneRoomTodos(String roomId) =>
      _roomTodoAction('roomtodo:clear:$roomId', {'roomId': roomId, 'action': 'clear'}, '已清除已完成待办');

  Future<WorkActionOutcome> _roomTodoAction(String key, Map<String, Object?> payload, String ok) async {
    if (!host.ready || host.readOnly) return const WorkActionOutcome.failed('电脑离线或只读，需电脑在线后处理');
    if (!_busy.add(key)) return const WorkActionOutcome.failed('正在处理，请稍候');
    _safeNotify();
    try {
      final result = await host.call('room-todo', payload);
      final map = workMap(result);
      final roomId = workString(payload['roomId']);
      if (map['todos'] is List) {
        _roomTodos[roomId] = [for (final row in workList(map['todos'])) RoomTodo.fromJson(row)];
      }
      unawaited(host.refreshState());
      return WorkActionOutcome.ok(ok);
    } catch (error) {
      final failure = workFailureOf(error);
      if (failure.status == 409 || failure.status == 404) {
        unawaited(host.refreshState());
        _scheduleRefresh();
      }
      return WorkActionOutcome.failed(failure.message);
    } finally {
      _busy.remove(key);
      _safeNotify();
    }
  }

  Future<WorkActionOutcome> setCloudTaskLifecycle(CloudTask task, String action) async {
    final key = 'ctask:${task.id}:$action';
    if (!_busy.add(key)) return const WorkActionOutcome.failed('正在处理，请稍候');
    _safeNotify();
    try {
      final updated = await cloud.setCloudTaskLifecycle(task.id, action);
      if (updated == null) {
        _cloudProblem = '当前服务端尚未提供云端任务接口';
        return const WorkActionOutcome.failed('当前服务端尚未提供云端任务接口');
      }
      _cloud = _cloud.copyWith(tasks: [for (final item in _cloud.tasks) if (item.id == task.id) updated else item]);
      _cache?.saveWorkData(account, 'cloud:work', _cloud.toJson());
      unawaited(loadCloudWork(quiet: true));
      return WorkActionOutcome.ok(switch (action) { 'pause' => '已暂停云端任务', 'resume' => '已恢复云端任务', _ => '已归档云端任务' });
    } catch (error) {
      final failure = workFailureOf(error);
      if (failure.status == 409) unawaited(loadCloudWork(quiet: true));
      return WorkActionOutcome.failed(failure.message);
    } finally {
      _busy.remove(key);
      _safeNotify();
    }
  }

  Future<WorkActionOutcome> runCloudTask(CloudTask task, {Map<String, dynamic>? input}) async {
    final key = 'crun:${task.id}';
    if (!_busy.add(key)) return const WorkActionOutcome.failed('正在运行，请勿重复点击');
    _safeNotify();
    try {
      final run = await cloud.triggerCloudTaskRun(task.id, input: input, idempotencyKey: const Uuid().v4());
      if (run == null) {
        _cloudProblem = '当前服务端尚未提供云端任务接口';
        return const WorkActionOutcome.failed('当前服务端尚未提供云端任务接口');
      }
      _cloud = _cloud.copyWith(runs: [run, ..._cloud.runs.where((item) => item.id != run.id)]);
      _cache?.saveWorkData(account, 'cloud:work', _cloud.toJson());
      unawaited(loadCloudWork(quiet: true));
      return const WorkActionOutcome.ok('已提交云端运行');
    } catch (error) {
      return WorkActionOutcome.failed(workFailureOf(error).message);
    } finally {
      _busy.remove(key);
      _safeNotify();
    }
  }

  Future<WorkActionOutcome> cancelCloudRun(CloudRun run) async {
    final key = 'cancelrun:${run.id}';
    if (!_busy.add(key)) return const WorkActionOutcome.failed('正在处理，请稍候');
    _safeNotify();
    try {
      final updated = await cloud.cancelCloudRun(run.id, reason: '手机端取消');
      if (updated == null) return const WorkActionOutcome.failed('当前服务端尚未提供云端运行取消接口');
      _cloud = _cloud.copyWith(runs: [for (final item in _cloud.runs) if (item.id == run.id) updated else item]);
      _cache?.saveWorkData(account, 'cloud:work', _cloud.toJson());
      unawaited(loadCloudWork(quiet: true));
      return const WorkActionOutcome.ok('已请求取消云端运行');
    } catch (error) {
      final failure = workFailureOf(error);
      if (failure.status == 409) unawaited(loadCloudWork(quiet: true));
      return WorkActionOutcome.failed(failure.message);
    } finally {
      _busy.remove(key);
      _safeNotify();
    }
  }

  Future<WorkActionOutcome> refreshExternalApproval(CloudRun run) async {
    final key = 'external:${run.id}';
    if (!_busy.add(key)) return const WorkActionOutcome.failed('正在查询，请稍候');
    _safeNotify();
    try {
      final result = await cloud.refreshCloudRunExternalApproval(run.id);
      if (result == null) {
        _cloudProblem = '当前服务端尚未提供数智审批状态回读';
        return const WorkActionOutcome.failed('当前服务端尚未提供数智审批状态回读');
      }
      final updated = result.run;
      final approval = ExternalApproval.fromOutput({'externalApproval': result.externalApproval});
      final merged = CloudRun(
        id: updated.id,
        taskId: updated.taskId,
        installId: updated.installId,
        triggerType: updated.triggerType,
        triggeredBy: updated.triggeredBy,
        executionUserId: updated.executionUserId,
        status: updated.status,
        dedupeKey: updated.dedupeKey,
        occurrenceAt: updated.occurrenceAt,
        attempt: updated.attempt,
        maxAttempts: updated.maxAttempts,
        cancelRequested: updated.cancelRequested,
        input: updated.input,
        output: {
          ...updated.output,
          if (approval != null) 'externalApproval': approval.raw,
        },
        artifactRefs: updated.artifactRefs,
        errorCode: updated.errorCode,
        errorDetail: updated.errorDetail,
        startedAt: updated.startedAt,
        finishedAt: updated.finishedAt,
        createdAt: updated.createdAt,
        updatedAt: updated.updatedAt,
        taskName: updated.taskName.isEmpty ? run.taskName : updated.taskName,
      );
      _cloud = _cloud.copyWith(runs: [for (final item in _cloud.runs) if (item.id == run.id) merged else item]);
      _cache?.saveWorkData(account, 'cloud:work', _cloud.toJson());
      final note = approval?.summary ?? '已刷新数智审批状态';
      return WorkActionOutcome.ok(note);
    } catch (error) {
      final failure = workFailureOf(error);
      if (failure.status == 409 || failure.status == 410 || failure.status == 404) {
        unawaited(loadCloudWork(quiet: true));
      }
      return WorkActionOutcome.failed(failure.message);
    } finally {
      _busy.remove(key);
      _safeNotify();
    }
  }

  Future<WorkActionOutcome> markCloudNotificationsRead({String? id}) async {
    final key = 'cnotif:${id ?? 'all'}';
    if (!_busy.add(key)) return const WorkActionOutcome.failed('正在处理，请稍候');
    _safeNotify();
    try {
      final ok = await cloud.markCloudNotificationsRead(id: id);
      if (ok == null) return const WorkActionOutcome.failed('当前服务端尚未提供云端通知接口');
      final now = DateTime.now().toUtc();
      _cloud = _cloud.copyWith(
        notifications: [
          for (final item in _cloud.notifications)
            if (id == null || item.id == id)
              CloudNotification(
                id: item.id,
                taskId: item.taskId,
                runId: item.runId,
                kind: item.kind,
                title: item.title,
                body: item.body,
                readAt: item.readAt ?? now,
                createdAt: item.createdAt,
              )
            else
              item,
        ],
        unreadCount: id == null ? 0 : (_cloud.unreadCount > 0 ? _cloud.unreadCount - 1 : 0),
      );
      _cache?.saveWorkData(account, 'cloud:work', _cloud.toJson());
      return const WorkActionOutcome.ok('已标记已读');
    } catch (error) {
      return WorkActionOutcome.failed(workFailureOf(error).message);
    } finally {
      _busy.remove(key);
      _safeNotify();
    }
  }

  WorkFeedback? feedbackOf(String targetId) => _feedback[targetId];

  /// Useful/not-useful feedback on a result. Cloud-backed resources go to the
  /// cloud workspace when deployed; otherwise the feedback stays on this phone
  /// and says so.
  Future<WorkActionOutcome> submitFeedback({
    required String targetId,
    required bool helpful,
    String? reasonCode,
    String? cloudResourceType,
    String? cloudResourceId,
  }) async {
    final key = 'feedback:$targetId';
    if (!_busy.add(key)) return const WorkActionOutcome.failed('正在处理，请稍候');
    _safeNotify();
    try {
      var synced = false;
      if (cloudResourceType != null && cloudResourceId != null && _cloud.serviceAvailable) {
        try {
          final result = await cloud.submitCloudFeedback(
            resourceType: cloudResourceType,
            resourceId: cloudResourceId,
            helpful: helpful,
            reasonCode: reasonCode,
          );
          synced = result != null;
        } catch (_) {
          synced = false;
        }
      }
      final entry = WorkFeedback(
        targetId: targetId,
        helpful: helpful,
        reason: reasonCode,
        at: DateTime.now().toUtc(),
      );
      _feedback[targetId] = entry;
      _cache?.saveWorkData(account, 'feedback', {
        for (final item in _feedback.entries) item.key: item.value.toJson(),
      });
      return WorkActionOutcome.ok(synced ? '反馈已提交' : '已在本机记录反馈');
    } finally {
      _busy.remove(key);
      _safeNotify();
    }
  }

  // ── Dispatch ─────────────────────────────────────────────────────────────

  List<DispatchTarget> dispatchTargets() {
    final out = <DispatchTarget>[];
    final team = host.team;
    if (team != null) {
      for (final bot in team.bots) {
        final main = team.isMain(bot.id);
        out.add(DispatchTarget(
          kind: DispatchTargetKind.desktopBot,
          id: bot.id,
          name: bot.name.isEmpty ? (main ? '鹏宝' : 'Bot') : bot.name,
          source: WorkSource.computer,
          subtitle: '${main ? '主理鹏宝 · ' : ''}${bot.role.isEmpty ? '桌面 Bot' : bot.role}',
          available: host.ready && !host.readOnly,
          isMain: main,
        ));
      }
      for (final room in team.rooms) {
        out.add(DispatchTarget(
          kind: DispatchTargetKind.desktopRoom,
          id: room.id,
          name: room.name.isEmpty ? '群聊' : room.name,
          source: WorkSource.computer,
          subtitle: '项目群 · ${room.members.length} 个 Bot',
          available: host.ready && !host.readOnly,
        ));
      }
    }
    out.add(const DispatchTarget(
      kind: DispatchTargetKind.phoneMain,
      id: 'pengbao',
      name: '鹏宝',
      source: WorkSource.phone,
      subtitle: '主理鹏宝 · 手机独立执行',
      isMain: true,
    ));
    // Desktop main first, then specialist bots/rooms, then phone.
    final main = out.where((item) => item.source == WorkSource.computer && item.isMain).toList();
    final restDesktop = out.where((item) => item.source == WorkSource.computer && !item.isMain).toList();
    final phone = out.where((item) => item.source == WorkSource.phone).toList();
    return [...main, ...restDesktop, ...phone];
  }

  DispatchTarget? defaultTarget() {
    final targets = dispatchTargets();
    final desktopMain = targets.where((item) => item.source == WorkSource.computer && item.isMain).firstOrNull;
    if (desktopMain != null && host.ready) return desktopMain;
    return targets.where((item) => item.kind == DispatchTargetKind.phoneMain).firstOrNull ?? targets.firstOrNull;
  }

  Future<WorkDispatch?> recordPhoneDispatch(String text, {String? name, String? id}) async {
    final target = DispatchTarget(
      kind: DispatchTargetKind.phoneMain,
      id: id ?? 'pengbao',
      name: name == null || name.trim().isEmpty ? '鹏宝' : name.trim(),
      source: WorkSource.phone,
      subtitle: '手机 Bot · 手机独立执行',
      isMain: id == null || id == 'pengbao',
    );
    return _recordDispatch(target, text, status: WorkDispatchStatus.sent, note: '手机 Bot 已接收');
  }

  Future<WorkDispatch?> recordDesktopDispatch(DispatchTarget target, String text, {String? requestId}) =>
      _recordDispatch(target, text, status: WorkDispatchStatus.sent, note: '已发送到电脑', requestId: requestId);

  /// The most recent dispatch for the current conversation, if any.
  WorkDispatch? latestDispatchFor({DispatchTargetKind? kind, String? id}) {
    for (final item in _dispatches) {
      if (kind != null && item.targetKind != kind) continue;
      if (id != null && item.targetId != id) continue;
      return item;
    }
    return null;
  }

  Future<WorkDispatch?> _recordDispatch(
    DispatchTarget target,
    String text, {
    required WorkDispatchStatus status,
    String? error,
    String? note,
    String? requestId,
  }) async {
    final now = DateTime.now().toUtc();
    final record = WorkDispatch(
      id: const Uuid().v4(),
      requestId: requestId ?? const Uuid().v4(),
      targetKind: target.kind,
      targetId: target.id,
      targetName: target.name,
      source: target.source,
      text: text,
      status: status,
      createdAt: now,
      updatedAt: now,
      error: error,
      note: note,
    );
    _dispatches = [record, ..._dispatches.where((item) => item.id != record.id)];
    if (_dispatches.length > 30) _dispatches = _dispatches.sublist(0, 30);
    _saveDispatches();
    _safeNotify();
    return record;
  }

  void _saveDispatches() {
    _cache?.saveWorkData(account, 'dispatches:$_deviceKey', {
      'items': [for (final item in _dispatches) item.toJson()],
    });
  }

  WorkDispatch? _updateDispatch(String id, WorkDispatch Function(WorkDispatch) update) {
    WorkDispatch? next;
    _dispatches = [
      for (final item in _dispatches)
        if (item.id == id) next = update(item) else item,
    ];
    if (next != null) _saveDispatches();
    _safeNotify();
    return next;
  }

  /// Sends work to the chosen target. Desktop sends never fall back to phone
  /// or cloud: when the computer is offline the record waits for the user to
  /// confirm sending after reconnecting.
  Future<({WorkDispatch? dispatch, WorkActionOutcome outcome})> dispatchTo(DispatchTarget target, String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return (dispatch: null, outcome: const WorkActionOutcome.failed('请先描述要做的工作'));
    if (target.source != WorkSource.computer) {
      return (dispatch: null, outcome: const WorkActionOutcome.failed('请切换到手机 Bot 后发送'));
    }
    if (!host.ready) {
      final record = await _recordDispatch(
        target,
        trimmed,
        status: WorkDispatchStatus.waiting,
        note: '电脑离线，等待上线后由你确认发送',
      );
      return (dispatch: record, outcome: const WorkActionOutcome.ok('电脑离线，已保存为等待派工'));
    }
    if (host.readOnly) return (dispatch: null, outcome: const WorkActionOutcome.failed('桌面团队当前为只读'));
    if (isBusy('dispatch:${target.key}')) return (dispatch: null, outcome: const WorkActionOutcome.failed('正在发送，请勿重复点击'));
    final session = _sessionFor(target);
    if (session == null) return (dispatch: null, outcome: const WorkActionOutcome.failed('未找到分派对象，请刷新电脑端状态'));
    final requestId = const Uuid().v4();
    final sending = await _recordDispatch(target, trimmed, status: WorkDispatchStatus.sending, requestId: requestId);
    _busy.add('dispatch:${target.key}');
    _safeNotify();
    try {
      await host.call('send', {'sessionId': session, 'text': trimmed, 'requestId': requestId}, const Duration(seconds: 40));
      final next = _updateDispatch(sending!.id, (item) => item.copyWith(status: WorkDispatchStatus.sent, updatedAt: DateTime.now().toUtc(), note: '已发送到电脑'));
      _scheduleRefresh();
      return (dispatch: next, outcome: WorkActionOutcome.ok('已分派给 ${target.name}'));
    } catch (error) {
      final failure = workFailureOf(error);
      final next = _updateDispatch(
        sending!.id,
        (item) => item.copyWith(
          status: WorkDispatchStatus.failed,
          updatedAt: DateTime.now().toUtc(),
          error: '${failure.message}（未确认电脑是否收到，请先查看会话，勿重复发送）',
        ),
      );
      return (dispatch: next, outcome: WorkActionOutcome.failed(next?.error ?? failure.message));
    } finally {
      _busy.remove('dispatch:${target.key}');
      _safeNotify();
    }
  }

  /// Explicitly sends a waiting dispatch once the computer is online.
  Future<WorkActionOutcome> sendWaiting(WorkDispatch dispatch) async {
    if (!dispatch.waiting) return const WorkActionOutcome.failed('该派工已处理');
    if (!host.ready) return const WorkActionOutcome.failed('电脑仍离线，等待上线后再发送');
    if (host.readOnly) return const WorkActionOutcome.failed('桌面团队当前为只读');
    final key = 'dispatch:${dispatch.id}';
    if (!_busy.add(key)) return const WorkActionOutcome.failed('正在发送，请勿重复点击');
    _safeNotify();
    final target = dispatchTargets().where((item) => item.kind == dispatch.targetKind && item.id == dispatch.targetId).firstOrNull;
    final session = target == null ? null : _sessionFor(target);
    if (session == null) {
      _busy.remove(key);
      _safeNotify();
      return const WorkActionOutcome.failed('电脑端未找到该分派对象，请刷新后再试');
    }
    _updateDispatch(dispatch.id, (item) => item.copyWith(status: WorkDispatchStatus.sending, updatedAt: DateTime.now().toUtc(), error: null));
    try {
      await host.call('send', {'sessionId': session, 'text': dispatch.text, 'requestId': dispatch.requestId}, const Duration(seconds: 40));
      _updateDispatch(dispatch.id, (item) => item.copyWith(status: WorkDispatchStatus.sent, updatedAt: DateTime.now().toUtc(), note: '已发送到电脑'));
      _scheduleRefresh();
      return const WorkActionOutcome.ok('已发送到电脑');
    } catch (error) {
      final failure = workFailureOf(error);
      _updateDispatch(
        dispatch.id,
        (item) => item.copyWith(
          status: WorkDispatchStatus.failed,
          updatedAt: DateTime.now().toUtc(),
          error: '${failure.message}（未确认电脑是否收到，请先查看会话，勿重复发送）',
        ),
      );
      return WorkActionOutcome.failed(failure.message);
    } finally {
      _busy.remove(key);
      _safeNotify();
    }
  }

  void removeDispatch(String id) {
    _dispatches = _dispatches.where((item) => item.id != id).toList();
    _saveDispatches();
    _safeNotify();
  }

  String? _sessionFor(DispatchTarget target) {
    final team = host.team;
    if (team == null) return null;
    if (target.kind == DispatchTargetKind.desktopRoom) return team.room(target.id)?.id ?? target.id;
    final bot = team.bot(target.id);
    return bot?.sessionId ?? target.id;
  }

  void _syncDeliveredDispatches() {
    if (_dispatches.isEmpty) return;
    var changed = false;
    _dispatches = [
      for (final item in _dispatches)
        if (item.status == WorkDispatchStatus.sent && host.wasDelivered(item.requestId))
          (() {
            changed = true;
            return item.copyWith(status: WorkDispatchStatus.delivered, updatedAt: DateTime.now().toUtc(), note: '电脑已接收');
          })()
        else
          item,
    ];
    if (changed) _saveDispatches();
  }

  Future<WorkActionOutcome> createBotViaHost(BotDraft draft, {String? model, String? effort}) async {
    if (!host.ready) return const WorkActionOutcome.failed('电脑离线，创建 Bot 需桌面在线；可改用发布到团队市场');
    if (host.readOnly) return const WorkActionOutcome.failed('桌面团队当前为只读');
    final key = 'studio:save:desktop';
    if (!_busy.add(key)) return const WorkActionOutcome.failed('正在保存，请勿重复点击');
    _safeNotify();
    try {
      final safe = draft.publishable();
      final instructions = safe.instructions.trim().isNotEmpty ? safe.instructions : buildDraftInstructions(safe);
      final result = await host.call('create-bot', {
        'name': safe.name,
        'role': safe.role.isEmpty ? null : safe.role,
        'instructions': instructions,
        'brief': safe.sentence.isEmpty ? null : safe.sentence,
        if (model != null && model.trim().isNotEmpty) 'model': model.trim(),
        if (effort != null && effort.trim().isNotEmpty) 'effort': effort.trim(),
      });
      final botId = workString(workMap(result)['id']);
      unawaited(host.refreshState());
      _scheduleRefresh();
      return WorkActionOutcome.ok(botId.isEmpty ? '已在电脑端创建 Bot' : '已在电脑端创建 Bot');
    } catch (error) {
      return WorkActionOutcome.failed(workFailureOf(error).message);
    } finally {
      _busy.remove(key);
      _safeNotify();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _gen++;
    _debounce?.cancel();
    _poll?.cancel();
    host.removeListener(_onHost);
    super.dispose();
  }
}

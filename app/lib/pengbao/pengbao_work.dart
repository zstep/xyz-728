// Mobile work-team domain: execution sources, real desktop work/task/approval
// models, refund-inspection evidence, scoped knowledge, creation drafts and
// dispatch records. Pure parsing and local fallbacks live here so the UI and
// controller share one vocabulary; network calls stay in the controller.

import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';

import 'pengbao_service.dart' show PengbaoFailure;

// ── Shared parsing helpers ──────────────────────────────────────────────────

Map<String, dynamic> workMap(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};
List<Object?> workList(Object? value) => value is List ? value : const <Object?>[];
String workString(Object? value) => value is String ? value : '';
String? workStringOrNull(Object? value) => value is String && value.trim().isNotEmpty ? value : null;
int? workInt(Object? value) => value is num ? value.toInt() : int.tryParse(value is String ? value : '');
double? workDouble(Object? value) => value is num ? value.toDouble() : double.tryParse(value is String ? value : '');
bool workBool(Object? value) => value == true;
List<String> workStrings(Object? value) => [
  for (final item in workList(value))
    if (item is String && item.trim().isNotEmpty) item,
];

DateTime? workTime(Object? value) {
  if (value is num && value > 0) {
    final n = value.toInt();
    final ms = n > 100000000000000 ? n ~/ 1000000 : n > 100000000000 ? n : n * 1000;
    return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }
  if (value is String && value.trim().isNotEmpty) return DateTime.tryParse(value.trim())?.toUtc();
  return null;
}

String workTimeLabel(DateTime? time) {
  final local = time?.toLocal();
  if (local == null) return '—';
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
}

/// Where the work actually runs. Never silently substituted for another source.
enum WorkSource { phone, computer, cloud, team }

extension WorkSourceLabel on WorkSource {
  String get label => switch (this) {
    WorkSource.phone => '手机',
    WorkSource.computer => '已连接电脑',
    WorkSource.cloud => '云端',
    WorkSource.team => '团队',
  };

  String get detail => switch (this) {
    WorkSource.phone => '此机独立执行，不依赖电脑',
    WorkSource.computer => '由已连接的同账号电脑执行',
    WorkSource.cloud => '鹏宝云端执行',
    WorkSource.team => '团队共用实例，由维护人身份执行',
  };
}

// ── Failures from the desktop Host / cloud ──────────────────────────────────

class WorkFailure implements Exception {
  const WorkFailure(this.message, {this.status = 0});
  final String message;
  final int status;

  @override
  String toString() => message;
}

/// Maps a Host/cloud failure to a stable mobile message. [computerOnly] marks
/// endpoints the desktop still fences off from paired phones.
WorkFailure workFailureOf(Object error) {
  if (error is DshRemoteException) {
    final message = error.message.toLowerCase();
    if (error.code == 'bot/stale') {
      return const WorkFailure('内容已更新或审批已过期，已刷新最新状态', status: 409);
    }
    if (error.code == 'bot/read-only') {
      return const WorkFailure('桌面团队当前为只读', status: 403);
    }
    if (error.code == 'bot/not-found') {
      return const WorkFailure('未找到对应内容，可能已被撤销或删除', status: 404);
    }
    if (error.code == 'METHOD_NOT_ALLOWED' || error.code == 'bot/unsupported') {
      return const WorkFailure('桌面端版本暂不支持此能力', status: 501);
    }
    if (error.code == 'gateway/invocation-unavailable') {
      return const WorkFailure('桌面端未启用相应能力', status: 404);
    }
    if (error.code == 'bot/refused') {
      if (message.contains('window on the computer') ||
          message.contains('on the computer') ||
          message.contains('available on the computer')) {
        return const WorkFailure('该能力仅在电脑端可用，手机端暂不可调用', status: 403);
      }
      return WorkFailure(error.message.trim().isEmpty ? '桌面端拒绝了此操作' : '桌面端拒绝了此操作：${error.message}', status: 403);
    }
    if (error.code == 'bot/invalid') {
      return WorkFailure(error.message.trim().isEmpty ? '请求内容不符合桌面端要求' : error.message, status: 400);
    }
    if (error.code == 'bot/unavailable') {
      return const WorkFailure('桌面端当前无法完成此操作', status: 503);
    }
    return WorkFailure(error.message.trim().isEmpty ? '桌面端未完成此操作，请重试' : '桌面端未完成此操作：${error.message}');
  }
  if (error is DshHttpException) {
    if (error.statusCode == 401) return const WorkFailure('账号登录已失效，请重新登录', status: 401);
    if (error.statusCode == 403) return const WorkFailure('当前账号无权执行此操作', status: 403);
    if (error.statusCode == 404 || error.statusCode == 405 || error.statusCode == 501) {
      return const WorkFailure('服务端尚未提供此能力', status: 404);
    }
    return WorkFailure('服务端未完成此操作（${error.statusCode}）', status: error.statusCode);
  }
  if (error is DshCarrierLostException || error is DshTransportException) {
    return const WorkFailure('与电脑的连接已断开，请等待重连后再试', status: 503);
  }
  if (error is DshProtocolException) {
    return const WorkFailure('对方返回了无法识别的数据', status: 502);
  }
  if (error is PengbaoFailure) {
    return WorkFailure(error.message, status: error.statusCode ?? 0);
  }
  if (error is WorkFailure) return error;
  return const WorkFailure('操作未完成，请重试');
}

/// True when an endpoint is fenced off from paired phones or unknown.
bool isUnavailableEndpoint(Object error) {
  if (error is DshRemoteException) {
    if (error.code == 'METHOD_NOT_ALLOWED' || error.code == 'bot/not-found' || error.code == 'bot/unsupported') {
      return true;
    }
    if (error.code == 'gateway/invocation-unavailable') return true;
    final message = error.message.toLowerCase();
    if (error.code == 'bot/refused' &&
        (message.contains('window on the computer') || message.contains('available on the computer'))) {
      return true;
    }
  }
  if (error is DshHttpException) {
    return error.statusCode == 404 || error.statusCode == 405 || error.statusCode == 501;
  }
  return false;
}

// ── Collaboration works (pengbao-works / pengbao-work-detail) ───────────────

const workActiveStatuses = {
  'idle',
  'queued',
  'running',
  'waiting',
  'paused',
  'needs_verification',
  'stopping',
  'awaiting_approval',
  'pending_data',
};

class WorkItem {
  const WorkItem({
    required this.id,
    this.ref,
    this.businessTask,
    this.botId,
    this.botName,
    this.kind,
    required this.status,
    this.roomId,
    this.roomName,
    this.parentId,
    this.rootId,
    this.title,
    this.summary,
    this.resultRef,
    this.error,
    this.createdAt,
    this.updatedAt,
    this.startedAt,
    this.finishedAt,
    this.source = WorkSource.computer,
  });

  factory WorkItem.fromJson(Object? json, {WorkSource source = WorkSource.computer}) {
    final map = workMap(json);
    return WorkItem(
      id: workString(map['id']),
      businessTask: BusinessTask.fromJson(map['businessTask'] ?? map['business_task']),
      ref: workStringOrNull(map['ref']),
      botId: workStringOrNull(map['botId']),
      botName: workStringOrNull(map['botName']),
      kind: workStringOrNull(map['kind']),
      status: workString(map['status']),
      roomId: workStringOrNull(map['roomId']),
      roomName: workStringOrNull(map['roomName']),
      parentId: workStringOrNull(map['parentId']),
      rootId: workStringOrNull(map['rootId']),
      title: workStringOrNull(map['title']),
      summary: workStringOrNull(map['summary']),
      resultRef: workStringOrNull(map['resultRef']),
      error: workStringOrNull(map['error']),
      createdAt: workTime(map['createdAt']),
      updatedAt: workTime(map['updatedAt']),
      startedAt: workTime(map['startedAt']),
      finishedAt: workTime(map['finishedAt']),
      source: source,
    );
  }

  final String id;
  final BusinessTask? businessTask;
  final String? ref;
  final String? botId;
  final String? botName;
  final String? kind;
  final String status;
  final String? roomId;
  final String? roomName;
  final String? parentId;
  final String? rootId;
  final String? title;
  final String? summary;
  final String? resultRef;
  final String? error;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? startedAt;
  final DateTime? finishedAt;
  final WorkSource source;

  bool get active => workActiveStatuses.contains(status);
  bool get needsVerification => status == 'needs_verification';
  String get titleLabel => title?.trim().isNotEmpty == true ? title!.trim() : (kind?.trim().isNotEmpty == true ? kind! : '未命名工作');
  String get assigneeLabel =>
      roomName?.trim().isNotEmpty == true ? roomName! : (botName?.trim().isNotEmpty == true ? botName! : '主理鹏宝');

  String get statusLabel => switch (status) {
    'idle' => '空闲',
    'queued' => '排队中',
    'running' => '进行中',
    'waiting' => '等待中',
    'paused' => '已暂停',
    'needs_verification' => '待验收',
    'stopping' => '停止中',
    'done' || 'completed' => '已完成',
    'failed' => '失败',
    'stopped' || 'cancelled' => '已停止',
    'awaiting_approval' => '待审批',
    'pending_data' => '等待数据',
    'normal' => '正常',
    'stale' => '数据过期',
    'anomaly' => '异常',
    _ => status.isEmpty ? '未知' : status,
  };

  WorkItem withBusinessTask(BusinessTask? task) => WorkItem(
    id: id,
    businessTask: task ?? businessTask,
    ref: ref,
    botId: botId,
    botName: botName,
    kind: kind,
    status: status,
    roomId: roomId,
    roomName: roomName,
    parentId: parentId,
    rootId: rootId,
    title: title,
    summary: summary,
    resultRef: resultRef,
    error: error,
    createdAt: createdAt,
    updatedAt: updatedAt,
    startedAt: startedAt,
    finishedAt: finishedAt,
    source: source,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    if (businessTask != null) 'businessTask': businessTask!.raw,
    if (ref != null) 'ref': ref,
    if (botId != null) 'botId': botId,
    if (botName != null) 'botName': botName,
    if (kind != null) 'kind': kind,
    'status': status,
    if (roomId != null) 'roomId': roomId,
    if (roomName != null) 'roomName': roomName,
    if (parentId != null) 'parentId': parentId,
    if (rootId != null) 'rootId': rootId,
    if (title != null) 'title': title,
    if (summary != null) 'summary': summary,
    if (resultRef != null) 'resultRef': resultRef,
    if (error != null) 'error': error,
    if (createdAt != null) 'createdAt': createdAt!.millisecondsSinceEpoch,
    if (updatedAt != null) 'updatedAt': updatedAt!.millisecondsSinceEpoch,
    if (startedAt != null) 'startedAt': startedAt!.millisecondsSinceEpoch,
    if (finishedAt != null) 'finishedAt': finishedAt!.millisecondsSinceEpoch,
  };
}

class WorkCall {
  const WorkCall({
    required this.id,
    this.parentWorkId,
    this.childWorkId,
    this.callerName,
    this.calleeName,
    this.status,
    this.deliveryStatus,
    this.resultSummary,
    this.error,
  });

  factory WorkCall.fromJson(Object? json) {
    final map = workMap(json);
    return WorkCall(
      id: workString(map['id']),
      parentWorkId: workStringOrNull(map['parentWorkId']),
      childWorkId: workStringOrNull(map['childWorkId']),
      callerName: workStringOrNull(map['callerName']),
      calleeName: workStringOrNull(map['calleeName']),
      status: workStringOrNull(map['status']),
      deliveryStatus: workStringOrNull(map['deliveryStatus']),
      resultSummary: workStringOrNull(map['resultSummary']),
      error: workStringOrNull(map['error']),
    );
  }

  final String id;
  final String? parentWorkId;
  final String? childWorkId;
  final String? callerName;
  final String? calleeName;
  final String? status;
  final String? deliveryStatus;
  final String? resultSummary;
  final String? error;

  String get summary =>
      '${callerName ?? '成员'} → ${calleeName ?? '成员'} · ${status ?? deliveryStatus ?? '已记录'}';
}

class WorkWait {
  const WorkWait({required this.id, this.workId, this.kind, this.status, this.targetWorkId});
  factory WorkWait.fromJson(Object? json) {
    final map = workMap(json);
    return WorkWait(
      id: workString(map['id']),
      workId: workStringOrNull(map['workId']),
      kind: workStringOrNull(map['kind']),
      status: workStringOrNull(map['status']),
      targetWorkId: workStringOrNull(map['targetWorkId']),
    );
  }
  final String id;
  final String? workId;
  final String? kind;
  final String? status;
  final String? targetWorkId;
}

class WorkInboxRow {
  const WorkInboxRow({required this.seq, this.kind, this.status, this.senderBotId, this.bodyPreview, this.createdAt});
  factory WorkInboxRow.fromJson(Object? json) {
    final map = workMap(json);
    return WorkInboxRow(
      seq: workInt(map['seq']) ?? 0,
      kind: workStringOrNull(map['kind']),
      status: workStringOrNull(map['status']),
      senderBotId: workStringOrNull(map['senderBotId']),
      bodyPreview: workStringOrNull(map['bodyPreview']),
      createdAt: workTime(map['createdAt']),
    );
  }
  final int seq;
  final String? kind;
  final String? status;
  final String? senderBotId;
  final String? bodyPreview;
  final DateTime? createdAt;
}

class WorkDetail {
  const WorkDetail({required this.work, this.calls = const [], this.waits = const [], this.inbox = const [], this.businessTask});
  factory WorkDetail.fromJson(Object? json) {
    final map = workMap(json);
    final topTask = BusinessTask.fromJson(map['businessTask'] ?? map['business_task']);
    final work = topTask == null || WorkItem.fromJson(map['work']).businessTask != null
        ? WorkItem.fromJson(map['work'])
        : WorkItem.fromJson(map['work']).withBusinessTask(topTask);
    return WorkDetail(
      work: work,
      calls: [for (final row in workList(map['calls'])) WorkCall.fromJson(row)],
      waits: [for (final row in workList(map['waits'])) WorkWait.fromJson(row)],
      inbox: [for (final row in workList(map['inbox'])) WorkInboxRow.fromJson(row)],
      businessTask: work.businessTask ?? topTask,
    );
  }
  final WorkItem work;
  final List<WorkCall> calls;
  final List<WorkWait> waits;
  final List<WorkInboxRow> inbox;
  final BusinessTask? businessTask;
}

class WorkWorks {
  const WorkWorks({this.works = const [], this.calls = const [], this.waits = const []});
  factory WorkWorks.fromJson(Object? json) {
    final map = workMap(json);
    return WorkWorks(
      works: [for (final row in workList(map['works'])) WorkItem.fromJson(row)],
      calls: [for (final row in workList(map['calls'])) WorkCall.fromJson(row)],
      waits: [for (final row in workList(map['waits'])) WorkWait.fromJson(row)],
    );
  }
  final List<WorkItem> works;
  final List<WorkCall> calls;
  final List<WorkWait> waits;

  List<WorkItem> get active => works.where((item) => item.active).toList();
  Map<String, dynamic> toJson() => {
    'works': [for (final work in works) work.toJson()],
    'calls': [
      for (final call in calls)
        {
          'id': call.id,
          if (call.parentWorkId != null) 'parentWorkId': call.parentWorkId,
          if (call.childWorkId != null) 'childWorkId': call.childWorkId,
          if (call.callerName != null) 'callerName': call.callerName,
          if (call.calleeName != null) 'calleeName': call.calleeName,
          if (call.status != null) 'status': call.status,
          if (call.deliveryStatus != null) 'deliveryStatus': call.deliveryStatus,
          if (call.resultSummary != null) 'resultSummary': call.resultSummary,
          if (call.error != null) 'error': call.error,
        },
    ],
    'waits': [
      for (final wait in waits)
        {
          'id': wait.id,
          if (wait.workId != null) 'workId': wait.workId,
          if (wait.kind != null) 'kind': wait.kind,
          if (wait.status != null) 'status': wait.status,
          if (wait.targetWorkId != null) 'targetWorkId': wait.targetWorkId,
        },
    ],
  };
}

// ── Desktop notifications and schedules ─────────────────────────────────────

class WorkNotice {
  const WorkNotice({
    required this.seq,
    required this.kind,
    this.botId,
    this.name,
    this.roomId,
    this.title,
    this.sessionId,
    this.text = '',
    this.time,
  });
  factory WorkNotice.fromJson(Object? json) {
    final map = workMap(json);
    return WorkNotice(
      seq: workInt(map['seq']) ?? 0,
      kind: workString(map['kind']),
      botId: workStringOrNull(map['botId']),
      name: workStringOrNull(map['name']),
      roomId: workStringOrNull(map['roomId']),
      title: workStringOrNull(map['title']),
      sessionId: workStringOrNull(map['sessionId']),
      text: workString(map['text']),
      time: workTime(map['time']),
    );
  }
  final int seq;
  final String kind;
  final String? botId;
  final String? name;
  final String? roomId;
  final String? title;
  final String? sessionId;
  final String text;
  final DateTime? time;

  bool get attention => kind == 'question' || kind == 'view' || kind == 'approval';
  String get kindLabel => switch (kind) {
    'approval' => '待审批',
    'question' => '待回答',
    'view' => '待确认',
    'done' => '已完成',
    'message' => '新消息',
    'group' => '群聊',
    _ => kind.isEmpty ? '通知' : kind,
  };
  String get titleLabel => title?.trim().isNotEmpty == true ? title!.trim() : (name?.trim().isNotEmpty == true ? name! : kindLabel);

  Map<String, dynamic> toJson() => {
    'seq': seq,
    'kind': kind,
    if (botId != null) 'botId': botId,
    if (name != null) 'name': name,
    if (roomId != null) 'roomId': roomId,
    if (title != null) 'title': title,
    if (sessionId != null) 'sessionId': sessionId,
    'text': text,
    if (time != null) 'time': time!.millisecondsSinceEpoch,
  };
}

class WorkNotices {
  const WorkNotices({this.boot = '', this.seq = 0, this.reset = false, this.notices = const []});
  factory WorkNotices.fromJson(Object? json) {
    final map = workMap(json);
    return WorkNotices(
      boot: workString(map['boot']),
      seq: workInt(map['seq']) ?? 0,
      reset: workBool(map['reset']),
      notices: [for (final row in workList(map['notices'])) WorkNotice.fromJson(row)],
    );
  }
  final String boot;
  final int seq;
  final bool reset;
  final List<WorkNotice> notices;
}

class WorkSchedule {
  const WorkSchedule({
    required this.id,
    required this.title,
    this.scheduledAt,
    this.state = '',
    this.kind,
    this.botId,
    this.sessionId,
    this.roomId,
  });
  factory WorkSchedule.fromJson(Object? json) {
    final map = workMap(json);
    return WorkSchedule(
      id: workString(map['id']),
      title: workString(map['title']),
      scheduledAt: workTime(map['scheduledAt']),
      state: workString(map['state']),
      kind: workStringOrNull(map['kind']),
      botId: workStringOrNull(map['botId']),
      sessionId: workStringOrNull(map['sessionId']),
      roomId: workStringOrNull(map['roomId']),
    );
  }
  final String id;
  final String title;
  final DateTime? scheduledAt;
  final String state;
  final String? kind;
  final String? botId;
  final String? sessionId;
  final String? roomId;

  String get stateLabel => switch (state) {
    'scheduled' => '已排期',
    'overdue' => '即将触发',
    'paused' => '已暂停',
    'finished' => '已结束',
    _ => state.isEmpty ? '未知' : state,
  };
}

class WorkSchedules {
  const WorkSchedules({this.available = false, this.reason, this.tasks = const []});
  factory WorkSchedules.fromJson(Object? json) {
    final map = workMap(json);
    return WorkSchedules(
      available: workBool(map['available']),
      reason: workStringOrNull(map['reason']) ?? workStringOrNull(map['error']),
      tasks: [for (final row in workList(map['tasks'])) WorkSchedule.fromJson(row)],
    );
  }
  final bool available;
  final String? reason;
  final List<WorkSchedule> tasks;
}

// ── Refund inspection evidence ──────────────────────────────────────────────

class RefundStage {
  const RefundStage({
    required this.key,
    required this.label,
    this.currentRatePct,
    this.lastWeekRatePct,
    this.deltaPp,
    this.currentRefunds,
    this.lastWeekRefunds,
    this.status = '',
    this.anomaly = false,
    this.direction,
  });
  factory RefundStage.fromJson(String key, Object? json) {
    final map = workMap(json);
    return RefundStage(
      key: key,
      label: workString(map['label']).isNotEmpty ? workString(map['label']) : (key == 'afterShipment' ? '发货后' : '发货前'),
      currentRatePct: workDouble(map['currentRatePct']),
      lastWeekRatePct: workDouble(map['lastWeekRatePct']),
      deltaPp: workDouble(map['deltaPp']),
      currentRefunds: workInt(map['currentRefunds']),
      lastWeekRefunds: workInt(map['lastWeekRefunds']),
      status: workString(map['status']),
      anomaly: workBool(map['anomaly']),
      direction: workStringOrNull(map['direction']),
    );
  }
  final String key;
  final String label;
  final double? currentRatePct;
  final double? lastWeekRatePct;
  final double? deltaPp;
  final int? currentRefunds;
  final int? lastWeekRefunds;
  final String status;
  final bool anomaly;
  final String? direction;

  bool get insufficient => status == 'insufficient_data';
  String get rateLabel => currentRatePct == null ? '—' : '${_trimNumber(currentRatePct!)}%';
  String get lastWeekLabel => lastWeekRatePct == null ? '—' : '${_trimNumber(lastWeekRatePct!)}%';
  String get deltaLabel {
    final delta = deltaPp;
    if (delta == null) return '—';
    final sign = delta > 0 ? '+' : '';
    return '$sign${_trimNumber(delta)}pp';
  }
}

String _trimNumber(double value, {int digits = 2}) {
  final fixed = value.toStringAsFixed(digits);
  return fixed.replaceFirst(RegExp(r'\.?0+$'), '');
}

class RefundDefinition {
  const RefundDefinition({required this.key, required this.label, required this.formula, this.unit});
  factory RefundDefinition.fromJson(Object? json) {
    final map = workMap(json);
    return RefundDefinition(
      key: workString(map['key']),
      label: workString(map['label']),
      formula: workString(map['formula']),
      unit: workStringOrNull(map['unit']),
    );
  }
  final String key;
  final String label;
  final String formula;
  final String? unit;
}

class RefundAttribution {
  const RefundAttribution({required this.provided, this.items = const [], this.note});
  final bool provided;
  final List<({String? stage, String text})> items;
  final String? note;
}

/// The evidence a user reviews before approving a bound webpage update.
class RefundInspectionReview {
  const RefundInspectionReview({
    required this.status,
    this.anomaly = false,
    this.quiet = false,
    this.reason,
    this.message = '',
    this.asOf,
    this.stale = false,
    this.thresholdPp,
    this.stages = const {},
    this.totals = const {},
    this.rows = 0,
    this.dataDefinitions = const [],
    this.attribution = const RefundAttribution(provided: false, note: '数据口径未提供变动原因，不推测；请人工核查。'),
  });

  factory RefundInspectionReview.fromResult(Object? json) {
    final map = workMap(json);
    final stagesRaw = workMap(map['stages']);
    final stages = <String, RefundStage>{
      for (final entry in stagesRaw.entries) entry.key: RefundStage.fromJson(entry.key, entry.value),
    };
    final attributionRaw = workMap(map['attribution']);
    final items = <({String? stage, String text})>[];
    for (final row in workList(attributionRaw['items'])) {
      final item = workMap(row);
      final text = workString(item['text']);
      if (text.isEmpty) continue;
      items.add((stage: workStringOrNull(item['stage']), text: text));
    }
    return RefundInspectionReview(
      status: workString(map['status']),
      anomaly: workBool(map['anomaly']),
      quiet: workBool(map['quiet']),
      reason: workStringOrNull(map['reason']),
      message: workString(map['message']),
      asOf: workTime(map['asOf']),
      stale: workBool(map['stale']),
      thresholdPp: workDouble(map['thresholdPp']),
      stages: stages,
      totals: workMap(map['totals']),
      rows: workInt(map['rows']) ?? 0,
      dataDefinitions: [for (final row in workList(map['dataDefinitions'])) RefundDefinition.fromJson(row)],
      attribution: RefundAttribution(
        provided: workString(attributionRaw['status']) == 'provided',
        items: items,
        note: workStringOrNull(attributionRaw['note']),
      ),
    );
  }

  final String status;
  final bool anomaly;
  final bool quiet;
  final String? reason;
  final String message;
  final DateTime? asOf;
  final bool stale;
  final double? thresholdPp;
  final Map<String, RefundStage> stages;
  final Map<String, dynamic> totals;
  final int rows;
  final List<RefundDefinition> dataDefinitions;
  final RefundAttribution attribution;

  bool get hasEvidence => stages.isNotEmpty || dataDefinitions.isNotEmpty || totals.isNotEmpty;

  String get statusLabel => switch (status) {
    'anomaly' => '异常',
    'stale' => '数据已过期',
    'normal' => '正常',
    'pending_data' => '等待数据',
    'failed' => '失败',
    _ => status.isEmpty ? '未知' : status,
  };

  String get snapshotLabel {
    final time = workTimeLabel(asOf);
    if (asOf == null) return '数据时间未知';
    return stale ? '数据时间 $time · 已过期' : '数据时间 $time · 可信快照';
  }

  String get thresholdLabel => thresholdPp == null ? '未设置阈值' : '阈值 ±${_trimNumber(thresholdPp!)}pp · 对比上周同日';

  String get attributionLabel {
    if (attribution.provided && attribution.items.isNotEmpty) {
      return attribution.items.map((item) => '${item.stage == null ? '' : '${item.stage}：'}${item.text}').join('；');
    }
    return attribution.note ?? '数据口径未提供变动原因，不推测；请人工核查。';
  }
}

// ── Business task runtime (pengbao-biztask-*) ───────────────────────────────

class WorkRun {
  const WorkRun({
    required this.id,
    required this.taskId,
    this.taskTitle,
    this.trigger,
    required this.status,
    this.attempt = 1,
    this.createdAt,
    this.updatedAt,
    this.finishedAt,
    this.result,
    this.error,
    this.approvalId,
    this.action = const {},
    this.followUp,
    this.notice,
  });

  factory WorkRun.fromJson(Object? json) {
    final map = workMap(json);
    return WorkRun(
      id: workString(map['id']),
      taskId: workString(map['taskId']),
      taskTitle: workStringOrNull(map['taskTitle']),
      trigger: workStringOrNull(map['trigger']),
      status: workString(map['status']),
      attempt: workInt(map['attempt']) ?? 1,
      createdAt: workTime(map['createdAt']),
      updatedAt: workTime(map['updatedAt']),
      finishedAt: workTime(map['finishedAt']),
      result: map['result'] is Map ? workMap(map['result']) : null,
      error: workStringOrNull(map['error']) ?? workStringOrNull(workMap(map['result'])['message']),
      approvalId: workStringOrNull(map['approvalId']),
      action: workMap(map['action']),
      followUp: map['followUp'] is Map ? workMap(map['followUp']) : null,
      notice: map['notice'] is Map ? workMap(map['notice']) : null,
    );
  }

  final String id;
  final String taskId;
  final String? taskTitle;
  final String? trigger;
  final String status;
  final int attempt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? finishedAt;
  final Map<String, dynamic>? result;
  final String? error;
  final String? approvalId;
  final Map<String, dynamic> action;
  final Map<String, dynamic>? followUp;
  final Map<String, dynamic>? notice;

  RefundInspectionReview? get refund => result == null ? null : RefundInspectionReview.fromResult(result);
  String get statusLabel => switch (status) {
    'running' => '巡检中',
    'awaiting_approval' => '待审批',
    'pending_data' => '等待数据',
    'normal' => '正常',
    'stale' => '数据过期',
    'anomaly' => '异常',
    'done' => '已完成',
    'failed' => '失败',
    'cancelled' => '已取消',
    _ => status.isEmpty ? '未知' : status,
  };
  String get actionLabel => switch (workString(action['status'])) {
    'none' => '无写入动作',
    'pending_approval' => '等待审批后更新网页',
    'written' => '已更新绑定网页',
    'rejected' => '已拒绝更新',
    'cancelled' => '已取消更新',
    'blocked' => '网页写入被阻止',
    'failed' => '网页写入失败',
    'unbound' => '未绑定网页',
    _ => '',
  };
  bool get followUpDue => followUp != null && followUp!['done'] == false;

  Map<String, dynamic> get followUpReviewStatus => {'status': workString(followUp?['reviewStatus'])};

  Map<String, dynamic> toJson() => {
    'id': id,
    'taskId': taskId,
    if (taskTitle != null) 'taskTitle': taskTitle,
    if (trigger != null) 'trigger': trigger,
    'status': status,
    'attempt': attempt,
    if (createdAt != null) 'createdAt': createdAt!.millisecondsSinceEpoch,
    if (updatedAt != null) 'updatedAt': updatedAt!.millisecondsSinceEpoch,
    if (finishedAt != null) 'finishedAt': finishedAt!.millisecondsSinceEpoch,
    if (result != null) 'result': result,
    if (error != null) 'error': error,
    if (approvalId != null) 'approvalId': approvalId,
    if (action.isNotEmpty) 'action': action,
    if (followUp != null) 'followUp': followUp,
    if (notice != null) 'notice': notice,
  };
}

class WorkApproval {
  const WorkApproval({
    required this.id,
    required this.kind,
    required this.source,
    this.status = 'pending',
    this.botId,
    this.botName,
    this.sessionId,
    this.roomId,
    this.tool,
    this.reason,
    this.taskId,
    this.taskTitle,
    this.runId,
    this.action,
    this.pageId,
    this.answerable = false,
    this.canDecide = true,
    this.decision,
    this.decidedBy,
    this.at,
    this.createdAt,
    this.updatedAt,
    this.decidedAt,
    this.proposed = const {},
    this.refund,
  });

  /// A desktop DSH approval from `state.work.approvals`.
  factory WorkApproval.fromDsBot(DsBotApproval approval, {String? botName}) => WorkApproval(
    id: approval.id,
    kind: WorkApprovalKind.permission,
    source: WorkSource.computer,
    status: 'pending',
    botId: approval.botId,
    botName: botName,
    sessionId: approval.sessionId,
    roomId: approval.roomId,
    tool: approval.tool,
    reason: approval.reason,
    answerable: approval.answerable,
    at: approval.at,
    createdAt: approval.at,
  );

  /// A local business-task approval (`pengbao-biztask-status`).
  factory WorkApproval.fromBizTask(Object? json, {WorkRun? run}) {
    final map = workMap(json);
    final proposed = workMap(map['proposed']);
    return WorkApproval(
      id: workString(map['id']),
      kind: WorkApprovalKind.bizTask,
      source: WorkSource.computer,
      status: workString(map['status']).isEmpty ? 'pending' : workString(map['status']),
      taskId: workStringOrNull(map['taskId']),
      taskTitle: workStringOrNull(map['taskTitle']),
      runId: workStringOrNull(map['runId']),
      action: workStringOrNull(map['action']),
      pageId: workStringOrNull(map['pageId']),
      reason: workStringOrNull(map['reason']),
      decision: workStringOrNull(map['decision']),
      decidedBy: workStringOrNull(map['decidedBy']),
      createdAt: workTime(map['createdAt']),
      updatedAt: workTime(map['updatedAt']),
      decidedAt: workTime(map['decidedAt']),
      proposed: proposed,
      refund: run?.refund,
    );
  }

  /// A cloud workspace approval (serialize_approval shape).
  factory WorkApproval.fromCloud(Object? json) {
    final map = workMap(json);
    final payload = workMap(map['payload']);
    final target = workMap(map['target']);
    return WorkApproval(
      id: workString(map['id']),
      kind: WorkApprovalKind.cloudTask,
      source: WorkSource.cloud,
      status: workString(map['status']).isEmpty ? 'pending' : workString(map['status']),
      taskId: workStringOrNull(map['taskId']),
      taskTitle: workStringOrNull(map['taskName']),
      runId: workStringOrNull(map['runId']),
      action: workStringOrNull(map['actionType']),
      pageId: workStringOrNull(target['pageId']) ?? workStringOrNull(target['webpageId']),
      reason: workStringOrNull(map['decisionNote']),
      canDecide: map['canDecide'] is bool ? workBool(map['canDecide']) : true,
      decision: workStringOrNull(map['decision']),
      decidedBy: workStringOrNull(map['decidedBy']),
      createdAt: workTime(map['createdAt']),
      updatedAt: workTime(map['updatedAt']),
      decidedAt: workTime(map['decidedAt']),
      proposed: {...payload, if (target.isNotEmpty) 'target': target},
    );
  }

  final String id;
  final WorkApprovalKind kind;
  final WorkSource source;
  final String status;
  final String? botId;
  final String? botName;
  final String? sessionId;
  final String? roomId;
  final String? tool;
  final String? reason;
  final String? taskId;
  final String? taskTitle;
  final String? runId;
  final String? action;
  final String? pageId;
  final bool answerable;
  final bool canDecide;
  final String? decision;
  final String? decidedBy;
  final DateTime? at;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? decidedAt;
  final Map<String, dynamic> proposed;
  final RefundInspectionReview? refund;

  bool get pending => status == 'pending';
  String get kindLabel => switch (kind) {
    WorkApprovalKind.permission => '操作审批',
    WorkApprovalKind.bizTask => '业务任务审批',
    WorkApprovalKind.cloudTask => '云端任务审批',
  };
  String get title {
    if (taskTitle?.isNotEmpty == true) return taskTitle!;
    if (botName?.isNotEmpty == true) {
      return [botName!, if (kind == WorkApprovalKind.permission && tool?.isNotEmpty == true) tool!].join(' · ');
    }
    if (kind == WorkApprovalKind.permission && tool?.isNotEmpty == true) return tool!;
    return titleFallback ?? kindLabel;
  }
  String? get titleFallback => switch (kind) {
    WorkApprovalKind.permission => '需要确认',
    WorkApprovalKind.bizTask => '更新受限网页',
    WorkApprovalKind.cloudTask => '云端任务操作',
  };
  String get summary {
    if (reason?.trim().isNotEmpty == true) return reason!;
    final raw = proposed['summary'];
    if (raw is Map && (raw['scanned'] != null || raw['anomalyCount'] != null)) {
      return '扫描 ${raw['scanned'] ?? 0} 条 · 异常 ${raw['anomalyCount'] ?? 0} 条';
    }
    if (raw != null && raw.toString().trim().isNotEmpty) return raw.toString();
    final title = proposed['title'];
    if (title is String && title.trim().isNotEmpty) return title;
    return kind == WorkApprovalKind.permission ? '桌面 Bot 请求执行操作' : '需要你核对后决定';
  }
  String get statusLabel => switch (status) {
    'pending' => '待审批',
    'approved' => '已通过',
    'rejected' => '已拒绝',
    'cancelled' => '已取消',
    'expired' => '已过期',
    _ => status.isEmpty ? '未知' : status,
  };
}

enum WorkApprovalKind { permission, bizTask, cloudTask }

class WorkBizStatus {
  const WorkBizStatus({
    this.capabilities = const {},
    this.runs = const [],
    this.approvals = const [],
    this.bindings = const [],
    this.audit = const [],
  });

  factory WorkBizStatus.fromJson(Object? json) {
    final map = workMap(json);
    final runs = [for (final row in workList(map['runs'])) WorkRun.fromJson(row)];
    final byId = {for (final run in runs) run.id: run};
    return WorkBizStatus(
      capabilities: workMap(map['capabilities']),
      runs: runs,
      approvals: [
        for (final row in workList(map['approvals']))
          WorkApproval.fromBizTask(row, run: byId[workString(workMap(row)['runId'])]),
      ],
      bindings: [for (final row in workList(map['bindings'])) workMap(row)],
      audit: [for (final row in workList(map['audit'])) workMap(row)],
    );
  }

  final Map<String, dynamic> capabilities;
  final List<WorkRun> runs;
  final List<WorkApproval> approvals;
  final List<Map<String, dynamic>> bindings;
  final List<Map<String, dynamic>> audit;

  List<WorkApproval> get pendingApprovals => approvals.where((item) => item.pending).toList();
  List<WorkRun> get activeRuns => runs
      .where((run) => const {'running', 'awaiting_approval', 'pending_data'}.contains(run.status))
      .toList();
  bool get approvalRequiredForWrites => workBool(capabilities['approvalRequiredForWrites']);
  String get offlineBehavior => workString(capabilities['offlineBehavior']);

  Map<String, dynamic> toJson() => {
    'capabilities': capabilities,
    'runs': [for (final run in runs) run.toJson()],
    'approvals': [
      for (final approval in approvals)
        {
          'id': approval.id,
          'taskId': approval.taskId,
          'taskTitle': approval.taskTitle,
          'runId': approval.runId,
          'action': approval.action,
          'pageId': approval.pageId,
          'status': approval.status,
          'createdAt': approval.createdAt?.millisecondsSinceEpoch,
          'updatedAt': approval.updatedAt?.millisecondsSinceEpoch,
          'decidedAt': approval.decidedAt?.millisecondsSinceEpoch,
          'decidedBy': approval.decidedBy,
          'decision': approval.decision,
          'reason': approval.reason,
          'proposed': approval.proposed,
        },
    ],
    'bindings': bindings,
    'audit': audit,
  };
}

// ── Scoped knowledge (personal / bot / project / team) ──────────────────────

enum KnowledgeScope { personal, bot, project, team }

extension KnowledgeScopeInfo on KnowledgeScope {
  String get label => switch (this) {
    KnowledgeScope.personal => '个人',
    KnowledgeScope.bot => 'Bot',
    KnowledgeScope.project => '项目',
    KnowledgeScope.team => '团队',
  };

  String get rule => switch (this) {
    KnowledgeScope.personal => '仅本人可见可管理，不随团队或模板发布',
    KnowledgeScope.bot => '仅该 Bot 可用，由 Bot 所有者管理',
    KnowledgeScope.project => '项目成员可用，项目管理员可管理',
    KnowledgeScope.team => '团队成员可用，创建者与团队管理员可管理',
  };

  static KnowledgeScope? parse(Object? value) => switch (value) {
    'personal' => KnowledgeScope.personal,
    'bot' => KnowledgeScope.bot,
    'project' => KnowledgeScope.project,
    'team' => KnowledgeScope.team,
    _ => null,
  };
}

class ScopedKnowledgeItem {
  const ScopedKnowledgeItem({
    required this.id,
    required this.scope,
    required this.kind,
    required this.title,
    required this.ref,
    this.note,
    this.botId,
    this.projectId,
    this.teamId,
    this.localOnly = false,
    this.ownerId,
    this.updatedAt,
    this.canManage = true,
  });

  factory ScopedKnowledgeItem.fromJson(Object? json, {RuntimeIdentity? identity}) {
    final map = workMap(json);
    final scope = KnowledgeScopeInfo.parse(map['scope']) ?? KnowledgeScope.personal;
    final ownerId = workStringOrNull(map['ownerId']);
    final teamId = workStringOrNull(map['teamId']);
    final isAdmin = identity?.isAdmin ?? false;
    return ScopedKnowledgeItem(
      id: workString(map['id']),
      scope: scope,
      kind: workString(map['kind']).isEmpty ? 'note' : workString(map['kind']),
      title: workString(map['title']),
      ref: workString(map['ref']),
      note: workStringOrNull(map['note']),
      botId: workStringOrNull(map['botId']),
      projectId: workStringOrNull(map['projectId']),
      teamId: teamId,
      localOnly: workBool(map['localOnly']) || workString(map['kind']) == 'file' || workString(map['kind']) == 'folder',
      ownerId: ownerId,
      updatedAt: workTime(map['updatedAt']),
      canManage: identity == null
          ? true
          : isAdmin ||
                (ownerId != null && ownerId == identity.id) ||
                (scope == KnowledgeScope.team && teamId != null && identity.teams.any((team) => team.id == teamId)),
    );
  }

  final String id;
  final KnowledgeScope scope;
  final String kind;
  final String title;
  final String ref;
  final String? note;
  final String? botId;
  final String? projectId;
  final String? teamId;
  final bool localOnly;
  final String? ownerId;
  final DateTime? updatedAt;
  final bool canManage;

  String get kindLabel => switch (kind) {
    'file' => '本机文件',
    'folder' => '本机文件夹',
    'url' => '网页',
    'note' => '笔记',
    _ => kind,
  };
  String get sourceLabel => localOnly ? '仅本机 · 不上云' : '资料引用';
  String get targetLabel => switch (scope) {
    KnowledgeScope.bot => 'Bot ${botId ?? ''}'.trim(),
    KnowledgeScope.project => '项目 ${projectId ?? ''}'.trim(),
    KnowledgeScope.team => '团队 ${teamId ?? ''}'.trim(),
    KnowledgeScope.personal => '仅自己',
  };

  /// Never publish personal or local-only references to a team market package.
  bool get publishable => scope == KnowledgeScope.team && !localOnly && kind != 'file' && kind != 'folder';

  Map<String, dynamic> toJson() => {
    'id': id,
    'scope': scope.name,
    'kind': kind,
    'title': title,
    'ref': ref,
    if (note != null) 'note': note,
    if (botId != null) 'botId': botId,
    if (projectId != null) 'projectId': projectId,
    if (teamId != null) 'teamId': teamId,
    'localOnly': localOnly,
    if (ownerId != null) 'ownerId': ownerId,
    if (updatedAt != null) 'updatedAt': updatedAt!.millisecondsSinceEpoch,
  };
}

class RuntimeIdentity {
  const RuntimeIdentity({this.id = 'local', this.name = '', this.teams = const [], this.isAdmin = false});
  factory RuntimeIdentity.fromJson(Object? json) {
    final map = workMap(json);
    return RuntimeIdentity(
      id: workString(map['id']).isEmpty ? 'local' : workString(map['id']),
      name: workString(map['name']),
      teams: [
        for (final row in workList(map['teams']))
          if (workString(workMap(row)['id']).isNotEmpty)
            (id: workString(workMap(row)['id']), name: workString(workMap(row)['name'])),
      ],
      isAdmin: workBool(map['isAdmin']),
    );
  }
  final String id;
  final String name;
  final List<({String id, String name})> teams;
  final bool isAdmin;
}

class ScopedKnowledgeView {
  const ScopedKnowledgeView({this.identity = const RuntimeIdentity(), this.items = const []});
  factory ScopedKnowledgeView.fromJson(Object? json) {
    final map = workMap(json);
    final identity = RuntimeIdentity.fromJson(map['identity']);
    return ScopedKnowledgeView(
      identity: identity,
      items: [for (final row in workList(map['items'])) ScopedKnowledgeItem.fromJson(row, identity: identity)],
    );
  }
  final RuntimeIdentity identity;
  final List<ScopedKnowledgeItem> items;

  List<ScopedKnowledgeItem> of(KnowledgeScope scope) => items.where((item) => item.scope == scope).toList();

  Map<String, dynamic> toJson() => {
    'identity': {
      'id': identity.id,
      'name': identity.name,
      'teams': [for (final team in identity.teams) {'id': team.id, 'name': team.name}],
      'isAdmin': identity.isAdmin,
    },
    'items': [for (final item in items) item.toJson()],
  };
}

// ── Creation studio drafts ──────────────────────────────────────────────────

class DraftKnowledge {
  const DraftKnowledge({this.id, required this.scope, this.kind = 'note', required this.title, this.ref});
  factory DraftKnowledge.fromJson(Object? json) {
    final map = workMap(json);
    return DraftKnowledge(
      id: workStringOrNull(map['id']),
      scope: KnowledgeScopeInfo.parse(map['scope']) ?? KnowledgeScope.personal,
      kind: workString(map['kind']).isEmpty ? 'note' : workString(map['kind']),
      title: workString(map['title']),
      ref: workStringOrNull(map['ref']),
    );
  }
  final String? id;
  final KnowledgeScope scope;
  final String kind;
  final String title;
  final String? ref;

  bool get existing => id != null && id!.isNotEmpty;

  Map<String, dynamic> toJson() => {
    if (id != null) 'id': id,
    'scope': scope.name,
    'kind': kind,
    'title': title,
    if (ref != null && ref!.isNotEmpty) 'ref': ref,
  };
}

class BotDraft {
  const BotDraft({
    this.version = 1,
    this.source = 'blank',
    this.origin,
    this.locale = 'zh',
    this.sentence = '',
    required this.name,
    required this.role,
    this.responsibilities = const [],
    this.steps = const [],
    this.materials = const [],
    this.skills = const [],
    this.dataRead = const [],
    this.externalWrite = 'approval-required',
    this.permissionNotes = const [],
    this.knowledge = const [],
    this.deliverables = const [],
    this.advanced = const {},
    this.samples = const [],
    this.rules = const [],
    this.instructions = '',
    this.generatedBy,
    this.generationNotice,
  });

  factory BotDraft.fromJson(Object? json) {
    final map = workMap(json);
    final permissions = workMap(map['permissions']);
    final advanced = workMap(map['advanced']);
    return BotDraft(
      version: workInt(map['version']) ?? 1,
      source: workString(map['source']).isEmpty ? 'blank' : workString(map['source']),
      origin: map['origin'] is Map ? workMap(map['origin']) : null,
      locale: workString(map['locale']).isEmpty ? 'zh' : workString(map['locale']),
      sentence: workString(map['sentence']),
      name: workString(map['name']),
      role: workString(map['role']),
      responsibilities: workStrings(map['responsibilities']),
      steps: workStrings(map['steps']),
      materials: workStrings(map['materials']),
      skills: workStrings(map['skills']),
      dataRead: workStrings(permissions['dataRead']),
      externalWrite: workString(permissions['externalWrite']).isEmpty ? 'approval-required' : workString(permissions['externalWrite']),
      permissionNotes: workStrings(permissions['notes']),
      knowledge: [for (final row in workList(map['knowledge'])) DraftKnowledge.fromJson(row)],
      deliverables: workStrings(map['deliverables']),
      advanced: advanced,
      samples: [
        for (final row in workList(map['samples']))
          if (workMap(row).isNotEmpty)
            (
              id: workString(workMap(row)['id']).isEmpty ? 'sample-1' : workString(workMap(row)['id']),
              title: workString(workMap(row)['title']),
              input: workString(workMap(row)['input']),
            ),
      ],
      rules: workStrings(map['rules']),
      instructions: workString(map['instructions']),
      generatedBy: workStringOrNull(map['generatedBy']),
      generationNotice: workStringOrNull(map['generationNotice']),
    );
  }

  final int version;
  final String source;
  final Map<String, dynamic>? origin;
  final String locale;
  final String sentence;
  final String name;
  final String role;
  final List<String> responsibilities;
  final List<String> steps;
  final List<String> materials;
  final List<String> skills;
  final List<String> dataRead;
  final String externalWrite;
  final List<String> permissionNotes;
  final List<DraftKnowledge> knowledge;
  final List<String> deliverables;
  final Map<String, dynamic> advanced;
  final List<({String id, String title, String input})> samples;
  final List<String> rules;
  final String instructions;
  final String? generatedBy;
  final String? generationNotice;

  BotDraft copyWith({
    String? name,
    String? role,
    List<String>? responsibilities,
    List<String>? steps,
    List<String>? deliverables,
    List<String>? materials,
    List<DraftKnowledge>? knowledge,
    List<String>? rules,
    String? instructions,
    Map<String, dynamic>? advanced,
    String? generatedBy,
    String? generationNotice,
  }) => BotDraft(
    version: version,
    source: source,
    origin: origin,
    locale: locale,
    sentence: sentence,
    name: name ?? this.name,
    role: role ?? this.role,
    responsibilities: responsibilities ?? this.responsibilities,
    steps: steps ?? this.steps,
    materials: materials ?? this.materials,
    skills: skills,
    dataRead: dataRead,
    externalWrite: externalWrite,
    permissionNotes: permissionNotes,
    knowledge: knowledge ?? this.knowledge,
    deliverables: deliverables ?? this.deliverables,
    advanced: advanced ?? this.advanced,
    samples: samples,
    rules: rules ?? this.rules,
    instructions: instructions ?? this.instructions,
    generatedBy: generatedBy ?? this.generatedBy,
    generationNotice: generationNotice ?? this.generationNotice,
  );

  Map<String, dynamic> toJson() => {
    'version': version,
    'source': source,
    if (origin != null) 'origin': origin,
    'locale': locale,
    'sentence': sentence,
    'name': name,
    'role': role,
    'responsibilities': responsibilities,
    'steps': steps,
    'materials': materials,
    'skills': skills,
    'permissions': {'dataRead': dataRead, 'externalWrite': externalWrite, 'notes': permissionNotes},
    'knowledge': [for (final item in knowledge) item.toJson()],
    'deliverables': deliverables,
    'advanced': advanced,
    'samples': [
      for (final sample in samples) {'id': sample.id, 'title': sample.title, 'input': sample.input},
    ],
    if (rules.isNotEmpty) 'rules': rules,
    if (instructions.isNotEmpty) 'instructions': instructions,
    if (generatedBy != null) 'generatedBy': generatedBy,
    if (generationNotice != null) 'generationNotice': generationNotice,
  };

  /// A publishable draft carries only confirmed rules and team references:
  /// personal knowledge, local paths and stale custom instructions never travel.
  BotDraft publishable() {
    List<String> safe(List<String> items) => [
      for (final item in items)
        if (sanitizePublishableText(item).isNotEmpty) sanitizePublishableText(item),
    ];
    final filtered = BotDraft(
      version: version,
      source: source,
      origin: origin,
      locale: locale,
      sentence: sanitizePublishableText(sentence),
      name: sanitizePublishableText(name),
      role: sanitizePublishableText(role),
      responsibilities: safe(responsibilities),
      steps: safe(steps),
      materials: safe(materials),
      skills: skills,
      dataRead: safe(dataRead),
      externalWrite: externalWrite,
      permissionNotes: safe(permissionNotes),
      knowledge: [
        for (final item in knowledge)
          if (item.scope == KnowledgeScope.team && item.kind != 'file' && item.kind != 'folder') item,
      ],
      deliverables: safe(deliverables),
      advanced: advanced,
      samples: samples,
      rules: safe(rules),
    );
    return filtered.copyWith(instructions: sanitizePublishableText(buildDraftInstructions(filtered)));
  }
}

class DraftDryRunStep {
  const DraftDryRunStep({required this.title, this.note = '', this.simulated = true});
  final String title;
  final String note;
  final bool simulated;
}

class DraftDryRun {
  const DraftDryRun({
    required this.readOnly,
    this.created = false,
    this.persisted = false,
    this.sampleInput = '',
    this.plan = const [],
    this.preview = '',
    this.deliverables = const [],
    this.materials = const [],
    this.knowledgeRefs = const [],
    this.checks = const [],
    this.notices = const [],
    this.wouldRequestApproval = false,
    this.wouldNotify = false,
  });

  factory DraftDryRun.fromJson(Object? json) {
    final map = workMap(json);
    final output = workMap(map['output']);
    final deliverablesRaw = output['deliverables'] is List ? output['deliverables'] : map['deliverables'];
    final materialsRaw = output['materials'] is List ? output['materials'] : map['materials'];
    return DraftDryRun(
      readOnly: map['readOnly'] != false && map['dryRun'] != false,
      created: workBool(map['created']),
      persisted: workBool(map['persisted']),
      sampleInput: workString(workMap(map['sample'])['input']),
      plan: [
        for (final row in workList(map['plan']))
          DraftDryRunStep(
            title: workString(workMap(row)['title']),
            note: workString(workMap(row)['note']),
            simulated: workMap(row)['simulated'] != false,
          ),
      ],
      preview: workString(output['preview']).isNotEmpty ? workString(output['preview']) : workString(map['message']),
      deliverables: workStrings(deliverablesRaw),
      materials: workStrings(materialsRaw),
      knowledgeRefs: [
        for (final row in workList(output['knowledgeRefs']))
          if (workString(workMap(row)['title']).isNotEmpty)
            '${workString(workMap(row)['scope'])} · ${workString(workMap(row)['title'])}',
      ],
      checks: [
        for (final row in workList(map['checks']))
          (ok: workMap(row)['ok'] != false, note: workString(workMap(row)['note'])),
      ],
      notices: workStrings(map['notices']),
      wouldRequestApproval: workBool(map['wouldRequestApproval']),
      wouldNotify: workBool(map['wouldNotify']),
    );
  }

  final bool readOnly;
  final bool created;
  final bool persisted;
  final String sampleInput;
  final List<DraftDryRunStep> plan;
  final String preview;
  final List<String> deliverables;
  final List<String> materials;
  final List<String> knowledgeRefs;
  final List<({bool ok, String note})> checks;
  final List<String> notices;
  final bool wouldRequestApproval;
  final bool wouldNotify;
}

class DraftSaveOutcome {
  const DraftSaveOutcome({
    required this.botId,
    this.botName = '',
    this.linkedKnowledge = 0,
    this.savedKnowledge = 0,
    this.fallback = false,
    this.warnings = const [],
  });
  final String botId;
  final String botName;
  final int linkedKnowledge;
  final int savedKnowledge;
  final bool fallback;
  final List<String> warnings;
}

class ConversationExcerpt {
  const ConversationExcerpt({this.id, this.messageId, this.role, required this.text});
  final String? id;
  final String? messageId;
  final String? role;
  final String text;

  Map<String, dynamic> toJson() => {
    if (id != null) 'id': id,
    if (messageId != null) 'messageId': messageId,
    if (role != null) 'role': role,
    'text': text,
  };
}

class ExtractedWorkDraft {
  const ExtractedWorkDraft({
    required this.draft,
    this.rules = const [],
    this.selectedCount = 0,
    this.copiedSession = false,
    this.notices = const [],
    this.local = false,
  });
  factory ExtractedWorkDraft.fromJson(Object? json) {
    final map = workMap(json);
    return ExtractedWorkDraft(
      draft: BotDraft.fromJson(map['draft']),
      rules: workStrings(map['rules']),
      selectedCount: workList(map['selected']).length,
      copiedSession: workBool(map['copiedSession']),
      notices: workStrings(map['notices']),
    );
  }
  final BotDraft draft;
  final List<String> rules;
  final int selectedCount;
  final bool copiedSession;
  final List<String> notices;
  final bool local;
}

// ── Dispatch records ────────────────────────────────────────────────────────

enum DispatchTargetKind { phoneMain, desktopBot, desktopRoom, cloud, team }

class DispatchTarget {
  const DispatchTarget({
    required this.kind,
    required this.id,
    required this.name,
    required this.source,
    this.subtitle = '',
    this.available = true,
    this.isMain = false,
  });

  final DispatchTargetKind kind;
  final String id;
  final String name;
  final WorkSource source;
  final String subtitle;
  final bool available;
  final bool isMain;

  String get key => '${kind.name}:$id';
  String get kindLabel => switch (kind) {
    DispatchTargetKind.phoneMain => '主理鹏宝 · 手机 Bot',
    DispatchTargetKind.desktopBot => isMain ? '主理鹏宝' : '专业 Bot',
    DispatchTargetKind.desktopRoom => '项目群',
    DispatchTargetKind.cloud => '云端会话',
    DispatchTargetKind.team => '团队共用 Bot',
  };
}

enum WorkDispatchStatus { sending, waiting, failed, sent, delivered }

class WorkDispatch {
  const WorkDispatch({
    required this.id,
    required this.requestId,
    required this.targetKind,
    required this.targetId,
    required this.targetName,
    required this.source,
    required this.text,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.error,
    this.note,
  });

  factory WorkDispatch.fromJson(Object? json) {
    final map = workMap(json);
    return WorkDispatch(
      id: workString(map['id']),
      requestId: workString(map['requestId']),
      targetKind: DispatchTargetKind.values.firstWhere(
        (kind) => kind.name == map['targetKind'],
        orElse: () => DispatchTargetKind.desktopBot,
      ),
      targetId: workString(map['targetId']),
      targetName: workString(map['targetName']),
      source: WorkSource.values.firstWhere(
        (source) => source.name == map['source'],
        orElse: () => WorkSource.computer,
      ),
      text: workString(map['text']),
      status: WorkDispatchStatus.values.firstWhere(
        (status) => status.name == map['status'],
        orElse: () => WorkDispatchStatus.sent,
      ),
      createdAt: workTime(map['createdAt']) ?? DateTime.now().toUtc(),
      updatedAt: workTime(map['updatedAt']) ?? DateTime.now().toUtc(),
      error: workStringOrNull(map['error']),
      note: workStringOrNull(map['note']),
    );
  }

  final String id;
  final String requestId;
  final DispatchTargetKind targetKind;
  final String targetId;
  final String targetName;
  final WorkSource source;
  final String text;
  final WorkDispatchStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? error;
  final String? note;

  bool get waiting => status == WorkDispatchStatus.waiting;
  bool get active => status == WorkDispatchStatus.sending || status == WorkDispatchStatus.sent;

  String get statusLabel => switch (status) {
    WorkDispatchStatus.sending => '发送中',
    WorkDispatchStatus.waiting => '等待电脑上线',
    WorkDispatchStatus.failed => '发送失败',
    WorkDispatchStatus.sent => '已分派',
    WorkDispatchStatus.delivered => '电脑已接收',
  };

  WorkDispatch copyWith({WorkDispatchStatus? status, DateTime? updatedAt, String? error, String? note}) => WorkDispatch(
    id: id,
    requestId: requestId,
    targetKind: targetKind,
    targetId: targetId,
    targetName: targetName,
    source: source,
    text: text,
    status: status ?? this.status,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    error: error ?? this.error,
    note: note ?? this.note,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'requestId': requestId,
    'targetKind': targetKind.name,
    'targetId': targetId,
    'targetName': targetName,
    'source': source.name,
    'text': text,
    'status': status.name,
    'createdAt': createdAt.millisecondsSinceEpoch,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
    if (error != null) 'error': error,
    if (note != null) 'note': note,
  };
}

class WorkFeedback {
  const WorkFeedback({required this.targetId, required this.helpful, this.reason, required this.at});
  factory WorkFeedback.fromJson(Object? json) {
    final map = workMap(json);
    return WorkFeedback(
      targetId: workString(map['targetId']),
      helpful: workBool(map['helpful']),
      reason: workStringOrNull(map['reason']),
      at: workTime(map['at']) ?? DateTime.now().toUtc(),
    );
  }
  final String targetId;
  final bool helpful;
  final String? reason;
  final DateTime at;
  Map<String, dynamic> toJson() => {
    'targetId': targetId,
    'helpful': helpful,
    if (reason != null) 'reason': reason,
    'at': at.millisecondsSinceEpoch,
  };
}

/// Trusted data-service report approval page; only the fixed data host and
/// path are accepted. Payload URLs on other hosts are ignored.
Uri trustedReportApprovalUri({String? baseUrl, required String approvalId, String? draftId}) {
  const trustedHost = 'data.ecombus.net';
  const trustedPath = '/report-approvals';
  Uri base = Uri.https(trustedHost, trustedPath);
  final raw = baseUrl?.trim() ?? '';
  if (raw.isNotEmpty) {
    final parsed = Uri.tryParse(raw);
    if (parsed != null &&
        parsed.scheme == 'https' &&
        parsed.host == trustedHost &&
        (parsed.path.isEmpty || parsed.path == '/' || parsed.path == trustedPath)) {
      base = Uri(scheme: 'https', host: trustedHost, path: trustedPath);
    }
  }
  return base.replace(queryParameters: {
    'approval_id': approvalId,
    if (draftId != null && draftId.trim().isNotEmpty) 'draft_id': draftId.trim(),
  });
}

// ── Optional businessTask extension on pengbao-works / pengbao-work-detail ──

class BusinessFollowUp {
  const BusinessFollowUp({this.scheduledFor, this.done = false, this.runId, this.reviewStatus, this.reviewedAt, this.raw = const {}});
  factory BusinessFollowUp.fromJson(Object? json) {
    final map = workMap(json);
    return BusinessFollowUp(
      scheduledFor: workTime(map['scheduledFor']),
      done: workBool(map['done']),
      runId: workStringOrNull(map['runId']),
      reviewStatus: workStringOrNull(map['reviewStatus']),
      reviewedAt: workTime(map['reviewedAt']),
      raw: map,
    );
  }
  final DateTime? scheduledFor;
  final bool done;
  final String? runId;
  final String? reviewStatus;
  final DateTime? reviewedAt;
  final Map<String, dynamic> raw;

  String get label {
    if (done) {
      return [
        '已完成复查',
        if (reviewStatus?.isNotEmpty == true) _businessStatusLabel(reviewStatus!),
        if (reviewedAt != null) workTimeLabel(reviewedAt),
      ].where((part) => part.isNotEmpty).join(' · ');
    }
    if (scheduledFor == null) return '待安排复查';
    return '待复查 · 计划 ${workTimeLabel(scheduledFor)}';
  }
}

String _businessStatusLabel(String status) => switch (status) {
  'running' => '进行中',
  'awaiting_approval' => '待审批',
  'pending_data' => '等待数据',
  'normal' => '正常',
  'stale' => '数据过期',
  'anomaly' => '异常',
  'done' => '已完成',
  'completed' => '已完成',
  'failed' => '失败',
  'cancelled' => '已取消',
  _ => status.isEmpty ? '未知' : status,
};

class BusinessApproval {
  const BusinessApproval({
    this.id,
    this.approvalId,
    this.draftId,
    this.taskId,
    this.runId,
    this.action,
    this.pageId,
    this.status = 'pending',
    this.decision,
    this.reason,
    this.decidedAt,
    this.expiresAt,
    this.createdAt,
    this.requiresApproval = true,
    this.proposed = const {},
    this.service,
    this.applyStatus,
    this.appliedVersion,
    this.external = false,
    this.interactiveOnly = false,
    this.url,
    this.raw = const {},
  });

  factory BusinessApproval.fromJson(Object? json) {
    final map = workMap(json);
    final service = workStringOrNull(map['service']);
    final interactive = workBool(map['interactiveOnly']) || workBool(map['interactive_only']);
    final draft = workStringOrNull(map['draftId']) ?? workStringOrNull(map['draft_id']);
    final action = workStringOrNull(map['action']) ?? workStringOrNull(map['actionType']) ?? workStringOrNull(map['action_type']);
    final id = workStringOrNull(map['id']) ?? workStringOrNull(map['approvalId']) ?? workStringOrNull(map['approval_id']);
    final approvalId = workStringOrNull(map['approvalId']) ?? workStringOrNull(map['approval_id']) ?? id;
    return BusinessApproval(
      id: id,
      approvalId: approvalId,
      draftId: draft,
      taskId: workStringOrNull(map['taskId']) ?? workStringOrNull(map['task_id']),
      runId: workStringOrNull(map['runId']) ?? workStringOrNull(map['run_id']),
      action: action,
      pageId: workStringOrNull(map['pageId']) ?? workStringOrNull(map['page_id']) ?? workStringOrNull(workMap(map['target'])['webpageId']) ?? workStringOrNull(workMap(map['target'])['pageId']),
      status: workString(map['status']).isEmpty ? 'pending' : workString(map['status']),
      decision: workStringOrNull(map['decision']),
      reason: workStringOrNull(map['reason']) ?? workStringOrNull(map['decisionNote']),
      decidedAt: workTime(map['decidedAt'] ?? map['decided_at']),
      expiresAt: workTime(map['expiresAt'] ?? map['expires_at']),
      createdAt: workTime(map['createdAt'] ?? map['created_at']),
      requiresApproval: map['requiresApproval'] != false,
      proposed: workMap(map['proposed'] ?? map['payload']),
      service: service,
      applyStatus: workStringOrNull(map['applyStatus']) ?? workStringOrNull(map['apply_status']),
      appliedVersion: map['appliedVersion'] ?? map['applied_version'],
      external: workBool(map['external']) || workBool(map['reportApproval']) || workBool(map['report_approval']),
      interactiveOnly: interactive,
      url: workStringOrNull(map['url']),
      raw: map,
    );
  }

  final String? id;
  final String? approvalId;
  final String? draftId;
  final String? taskId;
  final String? runId;
  final String? action;
  final String? pageId;
  final String status;
  final String? decision;
  final String? reason;
  final DateTime? decidedAt;
  final DateTime? expiresAt;
  final DateTime? createdAt;
  final bool requiresApproval;
  final Map<String, dynamic> proposed;
  final String? service;
  final String? applyStatus;
  final Object? appliedVersion;
  final bool external;
  final bool interactiveOnly;
  final String? url;
  final Map<String, dynamic> raw;

  /// Report approvals from pengbao-data are interactive-only and must open the
  /// trusted data page; the cloud/desktop never approves on the user's behalf.
  bool get isExternal =>
      external ||
      interactiveOnly ||
      service == 'pengbao-data' ||
      draftId != null ||
      (action ?? '').contains('report');
  bool get pending => status == 'pending';
  String get statusLabel => switch (status) {
    'pending' => '待审批',
    'approved' => '已批准',
    'rejected' => '已拒绝',
    'expired' => '已过期',
    'cancelled' => '已取消',
    'applied' => '已应用',
    _ => status.isEmpty ? '未知' : _businessStatusLabel(status),
  };
  String get applyStatusLabel => switch (applyStatus) {
    'none' => '未更新',
    'pending' => '更新中',
    'applied' => '已更新网页${appliedVersion == null ? '' : ' · 版本 $appliedVersion'}',
    'failed' => '更新失败',
    'conflict' => '版本冲突',
    _ => applyStatus ?? '',
  };
  String get summary {
    final proposedSummary = proposed['summary'];
    if (proposedSummary is String && proposedSummary.trim().isNotEmpty) return proposedSummary.trim();
    final reasonText = reason?.trim();
    if (reasonText != null && reasonText.isNotEmpty) return reasonText;
    if (isExternal) {
      return '数智报告审批${approvalId == null ? '' : ' $approvalId'} · $statusLabel${applyStatusLabel.isEmpty ? '' : ' · $applyStatusLabel'}';
    }
    return '${action ?? 'update_webpage'}${pageId == null ? '' : ' · 网页 $pageId'} · $statusLabel';
  }

  Map<String, dynamic> toJson() => raw;
}

class BusinessAllowedActions {
  const BusinessAllowedActions({this.actions = const {}, this.endpoints = const {}});
  factory BusinessAllowedActions.fromJson(Object? json) {
    final actions = <String>{};
    final endpoints = <String, String>{};
    void add(String name, [Object? endpoint]) {
      final key = name.trim();
      if (key.isEmpty) return;
      actions.add(key);
      if (endpoint is String && endpoint.trim().isNotEmpty) endpoints[key] = endpoint.trim();
    }
    if (json is List) {
      for (final item in json) {
        if (item is String) add(item);
        if (item is Map) {
          final map = workMap(item);
          if (map['allowed'] == false) continue;
          final action = workString(map['action'] ?? map['name'] ?? map['id']);
          add(action, map['endpoint']);
        }
      }
    } else if (json is Map) {
      for (final entry in json.entries) {
        final value = entry.value;
        if (value == true) add(entry.key);
        if (value is Map) {
          final map = workMap(value);
          if (map['allowed'] != false) add(entry.key, map['endpoint']);
        }
        if (value is String && value.isNotEmpty) add(entry.key, value);
      }
    }
    return BusinessAllowedActions(actions: actions, endpoints: endpoints);
  }

  final Set<String> actions;
  final Map<String, String> endpoints;

  bool has(String action) => actions.contains(action);
  bool get isEmpty => actions.isEmpty;
  Iterable<String> get names => actions;
  String? endpointFor(String action) => endpoints[action];
}

class BusinessTask {
  const BusinessTask({
    required this.taskId,
    required this.runId,
    required this.status,
    this.title,
    this.message,
    this.error,
    this.evidence = const {},
    this.followUp,
    this.approval,
    this.allowedActions = const BusinessAllowedActions(),
    this.raw = const {},
  });

  static BusinessTask? fromJson(Object? json) {
    final map = workMap(json);
    if (map.isEmpty) return null;
    final taskId = workStringOrNull(map['taskId']) ?? workStringOrNull(map['task_id']);
    final runId = workStringOrNull(map['runId']) ?? workStringOrNull(map['run_id']);
    if (taskId == null && runId == null) return null;
    final evidenceRaw = workMap(map['evidence']);
    final approvalRaw = map['approval'];
    return BusinessTask(
      taskId: taskId ?? '',
      runId: runId ?? '',
      status: workString(map['status']).isEmpty ? 'unknown' : workString(map['status']),
      title: workStringOrNull(map['title']),
      message: workStringOrNull(map['message']) ?? workStringOrNull(workMap(evidenceRaw)['message']),
      error: workStringOrNull(map['error']),
      evidence: evidenceRaw,
      followUp: map['followUp'] is Map ? BusinessFollowUp.fromJson(map['followUp']) : null,
      approval: approvalRaw is Map && approvalRaw.isNotEmpty ? BusinessApproval.fromJson(approvalRaw) : null,
      allowedActions: BusinessAllowedActions.fromJson(map['allowedActions'] ?? map['allowed_actions']),
      raw: map,
    );
  }

  final String taskId;
  final String runId;
  final String status;
  final String? title;
  final String? message;
  final String? error;

  /// Authorized minimal evidence filtered by the host for this account/team.
  final Map<String, dynamic> evidence;
  final BusinessFollowUp? followUp;
  final BusinessApproval? approval;
  final BusinessAllowedActions allowedActions;
  final Map<String, dynamic> raw;

  bool get active => const {'running', 'awaiting_approval', 'pending_data', 'waiting'}.contains(status);
  bool get failed => status == 'failed';
  bool get pendingData => status == 'pending_data';
  bool get awaitingApproval => status == 'awaiting_approval' || (approval?.pending ?? false);
  bool get externalApproval => approval?.isExternal == true;
  bool get canRetry => failed || pendingData;
  String get statusLabel => _businessStatusLabel(status);
  String get label => '业务任务 ${taskId.isEmpty ? runId : taskId}';

  /// Runtime-style refund evidence (stages, pp delta, definitions, attribution).
  RefundInspectionReview? get runtimeReview {
    if (evidence.isEmpty) return null;
    if (evidence['stages'] is Map ||
        evidence['thresholdPp'] != null ||
        evidence['dataDefinitions'] is List ||
        evidence['attribution'] is Map ||
        evidence['asOf'] != null) {
      return RefundInspectionReview.fromResult({
        'status': evidence['status'] ?? status,
        ...evidence,
      });
    }
    return null;
  }

  /// pengbao_data-style refund evidence (calibres, anomalies, findings, source).
  CloudDataRefundEvidence? get dataReview => CloudDataRefundEvidence.fromEvidence(evidence);

  /// Only known scalar evidence fields are shown when the structure is not one
  /// of the recognized refund shapes; unknown keys are never dumped.
  String get evidenceNote {
    if (evidence.isEmpty) return '';
    final parts = <String>[];
    final asOf = workString(evidence['asOf'] ?? evidence['businessDate'] ?? evidence['business_date']);
    if (asOf.isNotEmpty) parts.add('数据时间 $asOf');
    final compare = workString(evidence['compareDate'] ?? evidence['compare_date']);
    if (compare.isNotEmpty) parts.add('对比 $compare');
    final threshold = evidence['thresholdPp'];
    if (threshold is num) parts.add('阈值 ±$threshold pp');
    final note = workString(evidence['note'] ?? evidence['attributionNote']);
    if (note.isNotEmpty) parts.add(note);
    return parts.join(' · ');
  }

  Map<String, dynamic> toJson() => raw;
}

// ── Data-service refund inspection evidence (pengbao_data output) ───────────

class DataRefundCalibre {
  const DataRefundCalibre({
    required this.key,
    required this.label,
    this.status = '',
    this.orderRatePct,
    this.amountRatePct,
    this.previousOrderPct,
    this.previousAmountPct,
    this.orderDeltaPp,
    this.amountDeltaPp,
    this.numeratorOrders,
    this.denominatorOrders,
    this.previousAvailable = false,
  });

  factory DataRefundCalibre.fromJson(String key, Object? json) {
    final map = workMap(json);
    final rates = workMap(map['rates_percent']);
    final previous = workMap(map['previous']);
    final previousRates = workMap(previous['rates_percent']);
    final pp = workMap(map['pp_change']);
    final numerator = workMap(map['numerator']);
    final denominator = workMap(map['denominator']);
    return DataRefundCalibre(
      key: key,
      label: workString(map['label']).isNotEmpty
          ? workString(map['label'])
          : switch (key) {
              'pre_shipment' => '发货前',
              'post_shipment' => '发货后',
              'total' => '全部退款',
              _ => key,
            },
      status: workString(map['status']),
      orderRatePct: workDouble(rates['order_refund_rate']),
      amountRatePct: workDouble(rates['amount_refund_rate']),
      previousOrderPct: workDouble(previousRates['order_refund_rate']),
      previousAmountPct: workDouble(previousRates['amount_refund_rate']),
      orderDeltaPp: workDouble(pp['order_refund_rate']),
      amountDeltaPp: workDouble(pp['amount_refund_rate']),
      numeratorOrders: workInt(numerator['orders']),
      denominatorOrders: workInt(denominator['orders']),
      previousAvailable: workBool(previous['available']),
    );
  }

  final String key;
  final String label;
  final String status;
  final double? orderRatePct;
  final double? amountRatePct;
  final double? previousOrderPct;
  final double? previousAmountPct;
  final double? orderDeltaPp;
  final double? amountDeltaPp;
  final int? numeratorOrders;
  final int? denominatorOrders;
  final bool previousAvailable;

  String get statusLabel => switch (status) {
    'normal' => '正常',
    'anomaly' => '异常',
    'data_delayed' => '数据延迟',
    'missing_day' => '缺天',
    'zero_denominator' => '零分母',
    _ => status.isEmpty ? '—' : status,
  };
  String get orderRateLabel => orderRatePct == null ? '—' : '${orderRatePct!.toStringAsFixed(2)}%';
  String get amountRateLabel => amountRatePct == null ? '—' : '${amountRatePct!.toStringAsFixed(2)}%';
  String get previousOrderLabel => previousOrderPct == null ? '—' : '${previousOrderPct!.toStringAsFixed(2)}%';
  String get previousAmountLabel => previousAmountPct == null ? '—' : '${previousAmountPct!.toStringAsFixed(2)}%';
  String get orderDeltaLabel => _ppLabel(orderDeltaPp);
  String get amountDeltaLabel => _ppLabel(amountDeltaPp);
  String get volumeLabel =>
      '${numeratorOrders ?? '—'} / ${denominatorOrders ?? '—'} 单（退款 / 分母）';
}

String _ppLabel(double? value) {
  if (value == null) return '—';
  final sign = value > 0 ? '+' : '';
  return '$sign${value.toStringAsFixed(2)}pp';
}

class DataRefundAnomaly {
  const DataRefundAnomaly({
    required this.code,
    this.level = 'anomaly',
    this.calibre = '',
    this.metric = '',
    this.currentRatePercent,
    this.previousRatePercent,
    this.ppChange,
    this.thresholdKind = '',
    this.thresholdValue,
    this.thresholdUnit = '',
    this.numeratorOrders,
    this.denominatorOrders,
    this.source = const {},
    this.records = const [],
    this.recordsAvailable = false,
    this.recordsError,
    this.suggestions = const [],
    this.factorsToVerify = const [],
    this.causalityNote,
  });

  factory DataRefundAnomaly.fromJson(Object? json) {
    final map = workMap(json);
    final basis = workMap(map['basis']);
    final metrics = workMap(basis['metrics']);
    final threshold = workMap(metrics['threshold'] ?? map['threshold']);
    final source = workMap(basis['source'] ?? map['source']);
    final numerator = workMap(metrics['numerator'] ?? map['numerator']);
    final denominator = workMap(metrics['denominator'] ?? map['denominator']);
    return DataRefundAnomaly(
      code: workString(map['code']),
      level: workString(map['level']).isEmpty ? 'anomaly' : workString(map['level']),
      calibre: workString(map['calibre']),
      metric: workString(map['metric']),
      currentRatePercent: workDouble(map['current_rate_percent'] ?? metrics['current_rate_percent']),
      previousRatePercent: workDouble(map['previous_rate_percent'] ?? metrics['previous_rate_percent']),
      ppChange: workDouble(map['pp_change'] ?? metrics['pp_change']),
      thresholdKind: workString(threshold['kind']),
      thresholdValue: workDouble(threshold['value']),
      thresholdUnit: workString(threshold['unit']),
      numeratorOrders: workInt(numerator['orders']),
      denominatorOrders: workInt(denominator['orders']),
      source: source,
      records: [for (final row in workList(basis['records'])) workMap(row)],
      recordsAvailable: workBool(basis['records_available']),
      recordsError: workStringOrNull(basis['records_error']),
      suggestions: workStrings(map['suggestions']),
      factorsToVerify: workStrings(map['factors_to_verify']),
      causalityNote: workStringOrNull(map['causality_note']),
    );
  }

  final String code;
  final String level;
  final String calibre;
  final String metric;
  final double? currentRatePercent;
  final double? previousRatePercent;
  final double? ppChange;
  final String thresholdKind;
  final double? thresholdValue;
  final String thresholdUnit;
  final int? numeratorOrders;
  final int? denominatorOrders;
  final Map<String, dynamic> source;
  final List<Map<String, dynamic>> records;
  final bool recordsAvailable;
  final String? recordsError;
  final List<String> suggestions;
  final List<String> factorsToVerify;
  final String? causalityNote;

  String get codeLabel => switch (code) {
    'refund_rate_spike' => '退款率上涨',
    'refund_rate_drop' => '退款率下降',
    'refund_rate_high' => '退款率偏高',
    'amount_refund_rate_spike' => '退款金额占比上涨',
    'amount_refund_rate_drop' => '退款金额占比下降',
    'amount_refund_rate_high' => '退款金额占比偏高',
    _ => code.isEmpty ? '异常' : code,
  };
  String get calibreLabel => switch (calibre) {
    'pre_shipment' => '发货前',
    'post_shipment' => '发货后',
    'total' => '全部退款',
    _ => calibre.isEmpty ? '未标注口径' : calibre,
  };
  String get metricLabel => switch (metric) {
    'order_refund_rate' => '退款单量占比',
    'amount_refund_rate' => '退款金额占比',
    _ => metric.isEmpty ? '退款率' : metric,
  };
  String get thresholdLabel {
    if (thresholdValue == null) return '';
    final unit = switch (thresholdUnit) {
      'percentage_points' => 'pp',
      'percent' => '%',
      _ => thresholdUnit,
    };
    return '阈值 $thresholdValue$unit';
  }
  String get rateSummary {
    final current = currentRatePercent == null ? '—' : '${currentRatePercent!.toStringAsFixed(2)}%';
    final previous = previousRatePercent == null ? '—' : '${previousRatePercent!.toStringAsFixed(2)}%';
    return '$metricLabel 当前 $current · 上周同日 $previous · ${_ppLabel(ppChange)}';
  }
  String get sourceLabel {
    final project = workString(source['project_slug']);
    final mdl = source['mdl_version'];
    final business = workString(source['business_date']);
    final compare = workString(source['compare_date']);
    return [
      if (project.isNotEmpty) '项目 $project',
      if (mdl != null) '模型版本 $mdl',
      if (business.isNotEmpty) '业务日 $business',
      if (compare.isNotEmpty) '对比 $compare',
    ].join(' · ');
  }
  String get evidenceSummary {
    if (records.isEmpty) {
      if (recordsError?.isNotEmpty == true) return '记录证据读取失败：$recordsError';
      return recordsAvailable ? '未返回可展示的记录摘要' : '记录证据未随结果返回';
    }
    return '原始记录证据 ${records.length} 条：${records.take(3).map((row) => row.entries.map((e) => '${e.key}=${e.value}').join(', ')).join('；')}';
  }
}

class DataRefundFinding {
  const DataRefundFinding({
    required this.code,
    this.level = 'data_quality',
    this.businessDate,
    this.source = const {},
    this.latestBusinessDate,
    this.lagDays,
    this.zeroDenominatorCalibres = const [],
    this.suggestions = const [],
    this.factorsToVerify = const [],
    this.causalityNote,
  });

  factory DataRefundFinding.fromJson(Object? json) {
    final map = workMap(json);
    final basis = workMap(map['basis']);
    final source = workMap(basis['source']);
    return DataRefundFinding(
      code: workString(map['code']),
      level: workString(map['level']).isEmpty ? 'data_quality' : workString(map['level']),
      businessDate: workStringOrNull(map['business_date']) ?? workStringOrNull(basis['business_date']),
      source: source,
      latestBusinessDate: workStringOrNull(basis['latest_business_date']) ?? workStringOrNull(source['latest_business_date']),
      lagDays: workInt(basis['lag_days'] ?? source['lag_days']),
      zeroDenominatorCalibres: workStrings(basis['zero_denominator_calibres']),
      suggestions: workStrings(map['suggestions']),
      factorsToVerify: workStrings(map['factors_to_verify']),
      causalityNote: workStringOrNull(map['causality_note']),
    );
  }

  final String code;
  final String level;
  final String? businessDate;
  final Map<String, dynamic> source;
  final String? latestBusinessDate;
  final int? lagDays;
  final List<String> zeroDenominatorCalibres;
  final List<String> suggestions;
  final List<String> factorsToVerify;
  final String? causalityNote;

  String get codeLabel => switch (code) {
    'data_delayed' => '数据延迟',
    'missing_day' => '业务日缺天',
    'zero_denominator' => '分母为零',
    'comparison_data_delayed' => '上周同日数据延迟',
    'comparison_missing_day' => '上周同日缺天',
    'comparison_zero_denominator' => '上周同日分母为零',
    _ => code.isEmpty ? '数据质量提示' : code,
  };
  String get detail {
    final parts = <String>[
      if (businessDate?.isNotEmpty == true) '业务日 $businessDate',
      if (latestBusinessDate?.isNotEmpty == true) '数据源最新业务日 $latestBusinessDate',
      if (lagDays != null) '滞后 ${lagDays!} 天',
      if (zeroDenominatorCalibres.isNotEmpty) '零分母口径：${zeroDenominatorCalibres.join('、')}',
    ];
    return parts.join(' · ');
  }
}

/// Evidence from a cloud task using the `pengbao_data` adapter (`output.dataService`).
class CloudDataRefundEvidence {
  const CloudDataRefundEvidence({
    required this.status,
    this.contractVersion = '',
    this.hasAnomalies = false,
    this.businessDate,
    this.compareDate,
    this.timezone = '',
    this.calibres = const [],
    this.anomalies = const [],
    this.findings = const [],
    this.source = const {},
    this.calibreDefinition = const {},
    this.reportDraftId,
    this.generatedAt,
  });

  /// Parses a direct evidence map (or one nested under `dataService`).
  static CloudDataRefundEvidence? fromEvidence(Map<String, dynamic> evidence) {
    if (evidence.isEmpty) return null;
    final nested = workMap(evidence['dataService']);
    final source = nested.isNotEmpty ? nested : evidence;
    if (source['calibres'] is Map || source['findings'] is List || (source['status'] is String && source['anomalies'] is List)) {
      return fromOutput({
        'scenario': 'refund_inspection',
        if (evidence['dataStatus'] != null) 'dataStatus': evidence['dataStatus'],
        if (evidence['reportDraftId'] != null) 'reportDraftId': evidence['reportDraftId'],
        if (evidence['generatedAt'] != null) 'generatedAt': evidence['generatedAt'],
        'dataService': source,
      });
    }
    return null;
  }

  /// Parses `run.output`; null when this run is not a pengbao_data refund inspection.
  static CloudDataRefundEvidence? fromOutput(Map<String, dynamic> output) {
    final dataService = workMap(output['dataService']);
    if (dataService.isEmpty) return null;
    final scenario = workString(output['scenario']);
    if (scenario.isNotEmpty && scenario != 'refund_inspection') return null;
    final status = workString(dataService['status']).isNotEmpty
        ? workString(dataService['status'])
        : workString(output['dataStatus']);
    if (status.isEmpty) return null;
    final calibreMap = workMap(dataService['calibres']);
    final calibres = <DataRefundCalibre>[
      for (final key in const ['pre_shipment', 'post_shipment', 'total'])
        if (calibreMap[key] is Map) DataRefundCalibre.fromJson(key, calibreMap[key]),
      for (final entry in calibreMap.entries)
        if (!const ['pre_shipment', 'post_shipment', 'total'].contains(entry.key) && entry.value is Map)
          DataRefundCalibre.fromJson(entry.key, entry.value),
    ];
    return CloudDataRefundEvidence(
      status: status,
      contractVersion: workString(dataService['contract_version'] ?? output['contractVersion']),
      hasAnomalies: workBool(dataService['has_anomalies'] ?? output['hasAnomalies']),
      businessDate: workStringOrNull(dataService['business_date']),
      compareDate: workStringOrNull(dataService['compare_date']),
      timezone: workString(dataService['timezone']),
      calibres: calibres,
      anomalies: [for (final row in workList(dataService['anomalies'])) DataRefundAnomaly.fromJson(row)],
      findings: [for (final row in workList(dataService['findings'])) DataRefundFinding.fromJson(row)],
      source: workMap(dataService['source']),
      calibreDefinition: workMap(dataService['calibre_definition']),
      reportDraftId: workStringOrNull(output['reportDraftId']) ?? workStringOrNull(workMap(workMap(dataService['report_draft']))['id']),
      generatedAt: workTime(output['generatedAt']),
    );
  }

  final String status;
  final String contractVersion;
  final bool hasAnomalies;
  final String? businessDate;
  final String? compareDate;
  final String timezone;
  final List<DataRefundCalibre> calibres;
  final List<DataRefundAnomaly> anomalies;
  final List<DataRefundFinding> findings;
  final Map<String, dynamic> source;
  final Map<String, dynamic> calibreDefinition;
  final String? reportDraftId;
  final DateTime? generatedAt;

  String get statusLabel => switch (status) {
    'normal' => '正常',
    'anomaly' => '异常',
    'data_delayed' => '数据延迟',
    'missing_day' => '缺天',
    'zero_denominator' => '零分母',
    _ => status,
  };
  bool get attention => status != 'normal';

  /// Trusted snapshot header: business day, comparison day, timezone and source freshness.
  String get snapshotLabel {
    final latest = workString(source['latest_business_date']);
    final lag = source['lag_days'];
    final availability = workString(source['availability']);
    return [
      if (businessDate?.isNotEmpty == true) '业务日 $businessDate',
      if (compareDate?.isNotEmpty == true) '对比上周同日 $compareDate',
      if (timezone.isNotEmpty) timezone,
      if (latest.isNotEmpty) '数据源最新业务日 $latest',
      if (lag != null) '滞后 $lag 天',
      if (availability.isNotEmpty) '可用性 $availability',
    ].join(' · ');
  }

  String get sourceLabel {
    final project = workString(source['project_slug']);
    final type = workString(source['type']);
    final mdl = source['mdl_version'];
    final updated = workString(source['updated_at'] ?? source['data_updated_at']);
    final citation = workString(workMap(source['citation'])['label'] ?? workMap(source['citation'])['url'] ?? source['citation']);
    return [
      if (project.isNotEmpty) '项目 $project',
      if (type.isNotEmpty) '来源 $type',
      if (mdl != null) 'MDL v$mdl',
      if (updated.isNotEmpty) '数据时间 $updated',
      if (citation.isNotEmpty) '依据 $citation',
    ].join(' · ');
  }

  String get statusMessage {
    if (status == 'data_delayed') {
      final latest = workString(source['latest_business_date']);
      return '目标业务日 $businessDate 数据尚未就绪${latest.isEmpty ? '' : '（数据源最新业务日 $latest）'}，不做结论，等待数据后复检。';
    }
    if (status == 'missing_day') return '目标业务日 $businessDate 缺少数据，但已有更晚业务日数据，请检查缺失原因。';
    if (status == 'zero_denominator') return '目标业务日存在数据但分母订单为 0，无法计算百分比，请核对分母口径。';
    if (status == 'normal') return '所有口径均在阈值内，无异常。';
    final top = anomalies.where((item) => item.code.contains('spike') || item.code.contains('high')).toList();
    if (top.isEmpty) return '发现 ${anomalies.length} 项异常，请核对依据与待核实因素。';
    return top.map((item) => '${item.calibreLabel}${item.rateSummary}').join('；');
  }
}

/// External data-service report approval referenced by a cloud run.
class ExternalApproval {
  const ExternalApproval({
    required this.approvalId,
    this.service = 'pengbao-data',
    this.draftId,
    this.status = 'pending',
    this.approvalStatus,
    this.effectiveStatus,
    this.applyStatus = 'none',
    this.appliedVersionId,
    this.appliedVersion,
    this.previousVersionId,
    this.decidedAt,
    this.dataUpdatedAt,
    this.lastCheckedAt,
    this.draftStatus,
    this.url,
    this.interactiveOnly = true,
    this.raw = const {},
  });

  static ExternalApproval? fromOutput(Map<String, dynamic> output) {
    final map = workMap(output['externalApproval']);
    if (map.isEmpty) return null;
    final id = workString(map['approvalId']);
    if (id.isEmpty) return null;
    return ExternalApproval(
      approvalId: id,
      service: workString(map['service']).isEmpty ? 'pengbao-data' : workString(map['service']),
      draftId: workStringOrNull(map['draftId']),
      status: workString(map['status']).isEmpty ? 'pending' : workString(map['status']),
      approvalStatus: workStringOrNull(map['approvalStatus']),
      effectiveStatus: workStringOrNull(map['effectiveStatus']),
      applyStatus: workString(map['applyStatus']).isEmpty ? 'none' : workString(map['applyStatus']),
      appliedVersionId: workStringOrNull(map['appliedVersionId']),
      appliedVersion: map['appliedVersion'],
      previousVersionId: workStringOrNull(map['previousVersionId']),
      decidedAt: workTime(map['decidedAt']),
      dataUpdatedAt: workTime(map['dataUpdatedAt']),
      lastCheckedAt: workTime(map['lastCheckedAt']),
      draftStatus: workStringOrNull(map['draftStatus']),
      url: workStringOrNull(map['url']),
      interactiveOnly: map['interactiveOnly'] != false,
      raw: map,
    );
  }

  final String approvalId;
  final String service;
  final String? draftId;
  final String status;
  final String? approvalStatus;
  final String? effectiveStatus;
  final String applyStatus;
  final String? appliedVersionId;
  final Object? appliedVersion;
  final String? previousVersionId;
  final DateTime? decidedAt;
  final DateTime? dataUpdatedAt;
  final DateTime? lastCheckedAt;
  final String? draftStatus;
  final String? url;
  final bool interactiveOnly;
  final Map<String, dynamic> raw;

  bool get pending => status == 'pending';
  bool get applied => applyStatus == 'applied';

  String get statusLabel => switch (status) {
    'pending' => '待审批',
    'approved' => '已批准',
    'rejected' => '已拒绝',
    'expired' => '已过期',
    'cancelled' => '已取消',
    _ => status,
  };
  String get applyStatusLabel => switch (applyStatus) {
    'none' => '未更新',
    'pending' => '更新中',
    'applied' => '已更新网页${appliedVersion == null ? '' : ' · 版本 $appliedVersion'}',
    'failed' => '更新失败',
    'conflict' => '版本冲突',
    _ => applyStatus,
  };
  String get summary => '数智报告审批 $approvalId · $statusLabel · $applyStatusLabel';

  ExternalApproval copyWith({String? status, String? applyStatus, Object? appliedVersion, String? appliedVersionId, String? url}) =>
      ExternalApproval(
        approvalId: approvalId,
        service: service,
        draftId: draftId,
        status: status ?? this.status,
        approvalStatus: approvalStatus,
        effectiveStatus: effectiveStatus,
        applyStatus: applyStatus ?? this.applyStatus,
        appliedVersionId: appliedVersionId ?? this.appliedVersionId,
        appliedVersion: appliedVersion ?? this.appliedVersion,
        previousVersionId: previousVersionId,
        decidedAt: decidedAt,
        dataUpdatedAt: dataUpdatedAt,
        lastCheckedAt: lastCheckedAt,
        draftStatus: draftStatus,
        url: url ?? this.url,
        interactiveOnly: interactiveOnly,
        raw: raw,
      );
}

// ── Local creation fallbacks (same rules as the desktop runtime) ────────────

class _DraftRule {
  const _DraftRule({
    required this.pattern,
    required this.role,
    required this.skills,
    required this.materials,
    required this.deliverables,
    required this.steps,
    required this.dataRead,
  });
  final RegExp pattern;
  final String role;
  final List<String> skills;
  final List<String> materials;
  final List<String> deliverables;
  final List<String> steps;
  final List<String> dataRead;
}

final _draftRules = <_DraftRule>[
  _DraftRule(
    pattern: RegExp(r'退款|售后|退货|refund', caseSensitive: false),
    role: '售后巡检',
    skills: const ['refund-inspection'],
    materials: const ['退款明细', '上周同日对比', '绑定网页'],
    deliverables: const ['退款巡检结论', '异常提醒', '网页更新审批'],
    steps: const ['确认退款快照已就绪', '按发货前/发货后拆分退款率', '对比上周同日百分点变动', '超阈值提示并等待审批更新网页', '复查更新结果'],
    dataRead: const ['退款快照'],
  ),
  _DraftRule(
    pattern: RegExp(r'经营|财务|营收|利润|日报|周报|月报|business', caseSensitive: false),
    role: '经营分析',
    skills: const ['business-analysis'],
    materials: const ['经营指标', '口径说明'],
    deliverables: const ['经营分析报告', '异常指标清单'],
    steps: const ['读取经营指标口径', '计算同比与环比', '定位偏差较大的指标', '输出分析结论与建议'],
    dataRead: const ['经营数据'],
  ),
  _DraftRule(
    pattern: RegExp(r'数据|报表|图表|统计|分析|data', caseSensitive: false),
    role: '数据分析',
    skills: const ['data-analysis'],
    materials: const ['数据集', '指标定义'],
    deliverables: const ['数据分析报告', '图表或表格'],
    steps: const ['校验数据范围与字段口径', '清洗并聚合数据', '生成图表与关键结论', '标注数据限制与未覆盖项'],
    dataRead: const ['数据集'],
  ),
  _DraftRule(
    pattern: RegExp(r'汇报|报告|总结|PPT|简报|report', caseSensitive: false),
    role: '项目汇报',
    skills: const ['project-report'],
    materials: const ['项目进展', '证据与里程碑'],
    deliverables: const ['项目汇报文档', '进度与风险摘要'],
    steps: const ['收集项目进展与证据', '梳理里程碑与偏差', '生成汇报结构', '校对责任人与下一步'],
    dataRead: const ['项目资料'],
  ),
  _DraftRule(
    pattern: RegExp(r'品牌|知识库|资料库|规范|文案|brand|knowledge', caseSensitive: false),
    role: '品牌知识',
    skills: const ['brand-knowledge'],
    materials: const ['品牌规范', '知识条目'],
    deliverables: const ['品牌知识卡片', '引用来源清单'],
    steps: const ['整理品牌与知识条目范围', '核对来源与版本', '生成可引用内容', '标明资料范围与更新方式'],
    dataRead: const ['品牌知识'],
  ),
];

_DraftRule? _pickDraftRule(String sentence) {
  for (final rule in _draftRules) {
    if (rule.pattern.hasMatch(sentence)) return rule;
  }
  return null;
}

String _clip(String text, int max) {
  final runes = text.trim().runes.toList();
  if (runes.length <= max) return String.fromCharCodes(runes);
  return String.fromCharCodes(runes.take(max));
}

String _suggestDraftName(String sentence, _DraftRule? rule) {
  final named = RegExp(r'(?:叫做?|名为|名字是|named?)\s*["“]?([^\s，。,！!？?的]{1,16})', caseSensitive: false).firstMatch(sentence);
  if (named != null) {
    final candidate = _clip(named.group(1) ?? '', 40);
    if (candidate.isNotEmpty) return candidate;
  }
  if (rule != null) return '${rule.role}助手';
  final stem = sentence.replaceAll(RegExp(r'[，。,.！!？?\s]'), '');
  final clipped = _clip(stem, 8);
  return clipped.isNotEmpty ? '$clipped助手' : '新助手';
}

String buildDraftInstructions(BotDraft draft) {
  final lines = <String>[
    '你是${draft.name}，角色：${draft.role}。',
    '',
    '职责：',
    ...draft.responsibilities.map((item) => '- $item'),
    '',
    '工作步骤：',
    for (var i = 0; i < draft.steps.length; i++) '${i + 1}. ${draft.steps[i]}',
    '',
    '交付要求：',
    ...draft.deliverables.map((item) => '- $item'),
    '',
    '权限与边界：',
    ...draft.permissionNotes.map((item) => '- $item'),
    '- 对外写入、发布或修改网页前必须经过用户审批。',
    '- 未知原因或缺失数据不要臆测，明确标注数据口径与未覆盖项。',
    '- 个人记忆、凭据与本机路径不随模板发布，也不跨用户/设备读取。',
  ];
  if (draft.knowledge.isNotEmpty) {
    lines.addAll(['', '关联资料范围：']);
    for (final item in draft.knowledge) {
      lines.add('- [${item.scope.label}] ${item.title}${item.ref?.isNotEmpty == true ? ' (${item.ref})' : ''}');
    }
  }
  if (draft.rules.isNotEmpty) {
    lines.addAll(['', '用户确认的规则：', ...draft.rules.map((item) => '- ${_clip(item, 300)}')]);
  }
  return lines.join('\n');
}

BotDraft localBotDraft(String sentence, {String locale = 'zh', List<ScopedKnowledgeItem> existing = const []}) {
  final text = _clip(sentence, 600);
  if (text.isEmpty) throw const WorkFailure('请先描述要做的工作');
  final rule = _pickDraftRule(text);
  final name = _suggestDraftName(text, rule);
  final role = rule?.role ?? '专业助手';
  final knowledge = [
    for (final item in existing
        .where((item) => item.scope == KnowledgeScope.personal || item.scope == KnowledgeScope.team)
        .take(10))
      DraftKnowledge(id: item.id, scope: item.scope, kind: item.kind, title: item.title),
  ];
  final draft = BotDraft(
    source: 'blank',
    locale: locale,
    sentence: text,
    name: name,
    role: role,
    responsibilities: rule != null ? [text, '${rule.role}相关任务的执行、记录与汇报'] : [text, '按用户目标完成专业任务并保留证据'],
    steps: rule?.steps ?? const ['明确目标与交付物', '确认可用资料与权限范围', '执行任务并记录证据', '交付结果并等待反馈'],
    materials: rule?.materials ?? const ['任务资料'],
    skills: rule?.skills ?? const [],
    dataRead: rule?.dataRead ?? const ['任务关联资料'],
    permissionNotes: const ['默认只读资料；对外写入、网页修改和发布均需用户审批', '不自动上传本地文件，不读取其他用户/项目的私有资料'],
    knowledge: knowledge,
    deliverables: rule?.deliverables ?? const ['任务结果摘要', '执行记录'],
    advanced: const {'model': null, 'effort': null, 'agentPreset': null},
    samples: [(id: 'sample-1', title: '按默认口径试跑', input: text)],
    generatedBy: 'local-template',
  );
  return draft.copyWith(instructions: buildDraftInstructions(draft));
}

final _ruleLine = RegExp(
  r'^(?:[-*•]\s*)?(?:规则|要求|必须|不要|禁止|始终|总是|每次|偏好|风格|口径|rule|always|never|must|prefer|style)\b',
  caseSensitive: false,
);
final _ruleHead = RegExp(r'(必须|不要|禁止|始终|总是|每次|统一|一律|口径|规则|风格|偏好|要求|always|never|must|should|prefer|tone|format)', caseSensitive: false);

List<String> extractRulesFromExcerpts(List<String> texts) {
  final rules = <String>[];
  for (final raw in texts) {
    for (final rawLine in raw.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim().replaceFirst(RegExp(r'^[-*•\d.)、]+\s*'), '');
      if (line.runes.length < 4 || line.runes.length > 300) continue;
      if (_ruleLine.hasMatch(line) || (_ruleHead.hasMatch(line) && line.runes.length <= 160)) {
        if (!rules.contains(line)) rules.add(line);
      }
      if (rules.length >= 20) break;
    }
    if (rules.length >= 20) break;
  }
  return rules;
}

/// Only the excerpts the user explicitly selected are read; the transcript is
/// never copied into the draft.
ExtractedWorkDraft localExtractDraft(List<ConversationExcerpt> selections, {String? name, String locale = 'zh', String? sessionId}) {
  if (selections.isEmpty) throw const WorkFailure('请先选择要提炼的会话片段');
  if (selections.length > 20) throw const WorkFailure('最多选择 20 条片段');
  var total = 0;
  for (final item in selections) {
    if (item.text.trim().isEmpty) throw const WorkFailure('所选片段不能为空');
    final length = item.text.trim().runes.length;
    if (length > 4000) throw const WorkFailure('单条片段不能超过 4000 字');
    total += length;
    if (total > 20000) throw const WorkFailure('所选片段合计不能超过 20000 字');
  }
  final combined = selections.map((item) => item.text.trim()).join('\n');
  final rules = extractRulesFromExcerpts([combined]);
  final chosen = rules.isNotEmpty
      ? rules
      : [_clip(combined.split(RegExp(r'\r?\n')).firstWhere((line) => line.trim().isNotEmpty, orElse: () => combined), 300)];
  final rule = _pickDraftRule(combined);
  final draft = BotDraft(
    source: 'conversation',
    origin: sessionId == null ? null : {'sessionId': sessionId, 'copiesSession': false},
    locale: locale,
    sentence: _clip(combined, 600),
    name: _clip(name?.trim().isNotEmpty == true ? name! : '规则助手', 40),
    role: rule?.role ?? '规则执行',
    responsibilities: const ['按用户确认的规则处理同类任务'],
    steps: rule?.steps ?? const ['读取用户确认的规则', '按规则处理任务', '输出结果并标注依据', '等待用户反馈'],
    materials: rule?.materials ?? const ['用户确认的规则'],
    skills: rule?.skills ?? const [],
    dataRead: rule?.dataRead ?? const ['任务关联资料'],
    permissionNotes: const ['规则来自用户显式选中的会话片段；未拷贝原会话', '对外写入仍需审批'],
    deliverables: rule?.deliverables ?? const ['按规则执行的结果'],
    advanced: const {'model': null, 'effort': null, 'agentPreset': null},
    rules: chosen,
    samples: [(id: 'sample-1', title: '按选中规则试跑', input: chosen.first)],
  );
  return ExtractedWorkDraft(
    draft: draft.copyWith(instructions: '${buildDraftInstructions(draft)}\n\n用户确认的规则：\n${chosen.map((item) => '- $item').join('\n')}'),
    rules: chosen,
    selectedCount: selections.length,
    copiedSession: false,
    notices: const ['仅使用用户显式选中的片段提炼规则；未读取或复制原会话内容'],
    local: true,
  );
}

DraftDryRun localDryRunDraft(BotDraft draft, {String? sampleId, String? sampleInput}) {
  if (draft.name.trim().isEmpty || draft.role.trim().isEmpty || draft.steps.isEmpty) {
    throw const WorkFailure('草稿需要名称、角色和至少一个步骤');
  }
  final input = sampleInput?.trim().isNotEmpty == true
      ? _clip(sampleInput!, 500)
      : (draft.sentence.trim().isNotEmpty ? _clip(draft.sentence, 500) : draft.name);
  final first = _clip(draft.steps.first, 80);
  return DraftDryRun(
    readOnly: true,
    created: false,
    persisted: false,
    sampleInput: input,
    plan: [
      for (var i = 0; i < draft.steps.length; i++)
        DraftDryRunStep(title: _clip(draft.steps[i], 300), note: '只读试跑：仅展示步骤，不调用工具、外部服务或写入任何数据'),
    ],
    preview: '${draft.name}（${draft.role}）将先完成「$first」，再按 ${draft.steps.length} 个步骤处理样例输入。',
    deliverables: draft.deliverables,
    materials: draft.materials,
    knowledgeRefs: [for (final item in draft.knowledge) '${item.scope.label} · ${item.title}'],
    checks: [
      (ok: true, note: '外部写入需审批：${draft.externalWrite == 'approval-required' ? '是' : '按草稿设置'}'),
      (ok: true, note: '不会复制会话内容、上传本地文件或读取其他用户资料'),
    ],
    notices: const ['只读试跑不会创建 Bot、保存知识或触发审批'],
  );
}

// ── Publish safety (mirrors the cloud publish guard) ────────────────────────

final _publishPatterns = <RegExp>[
  RegExp(r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----'),
  RegExp(r'(?:sk-[A-Za-z0-9_-]{16,}|ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16})'),
  RegExp(r'\bBearer\s+[A-Za-z0-9._~+/-]{20,}', caseSensitive: false),
  RegExp(r'[a-z][a-z0-9+.-]*://[^/\s:@]+:[^/\s@]+@', caseSensitive: false),
  RegExp(r"""\b(?:password|passwd|api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret)\b\s*[:=]\s*['"]?[A-Za-z0-9_\-./+]{8,}""", caseSensitive: false),
  RegExp(r'(?<![\w])(?:/(?:Users|home|private|Volumes|var/folders)/[A-Za-z0-9._-]+|[A-Za-z]:\\Users\\[A-Za-z0-9._-]+|/tmp/[A-Za-z0-9._-]+)'),
];

/// Removes local absolute paths and credential-like lines before publishing.
String sanitizePublishableText(String text) {
  final out = <String>[];
  for (final line in text.split(RegExp(r'\r?\n'))) {
    if (_publishPatterns.any((pattern) => pattern.hasMatch(line))) continue;
    out.add(line);
  }
  return out.join('\n').trim();
}

/// Returns the first publish-safety finding, or null when the text is safe.
String? publishSafetyFinding(Object? value, {String path = ''}) {
  if (value is Map) {
    for (final entry in value.entries) {
      final key = entry.key.toString();
      final normalized = key.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      if (_privatePublishFields.contains(normalized)) return path.isEmpty ? key : '$path.$key';
      final found = publishSafetyFinding(entry.value, path: path.isEmpty ? key : '$path.$key');
      if (found != null) return found;
    }
    return null;
  }
  if (value is List) {
    for (var i = 0; i < value.length; i++) {
      final found = publishSafetyFinding(value[i], path: '$path[$i]');
      if (found != null) return found;
    }
    return null;
  }
  if (value is String) {
    if (_publishPatterns.any((pattern) => pattern.hasMatch(value))) return path.isEmpty ? 'text' : path;
  }
  return null;
}

const _privatePublishFields = {
  'messages', 'messagehistory', 'history', 'chat', 'chats', 'chatlog', 'transcript', 'conversations',
  'conversation', 'memory', 'memories', 'memorylog', 'credentials', 'credential', 'secrets', 'secret',
  'tokens', 'token', 'cookies', 'apikey', 'apikeys', 'accesstoken', 'refreshtoken', 'password', 'passwords',
  'privatekey', 'privatekeys', 'authorization', 'env', 'headers', 'localpath', 'localpaths', 'filepath',
  'filepaths', 'machineid', 'workdir', 'knowledgeids', 'fileids', 'webpageids', 'projectids', 'promptids',
  'toolids', 'skillids', 'modelids', 'connectorids', 'folderids',
};

String encodeJson(Object? value) => jsonEncode(value);

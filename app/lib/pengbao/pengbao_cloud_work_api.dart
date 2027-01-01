part of 'pengbao_service.dart';

// Authenticated cloud Bot workspace (`/api/v1/bots/*` in open-webui): installs,
// schedules/conditions/events tasks, approvals, notifications, feedback,
// refund-audit evidence and chat-to-Bot distillation. Every section is
// capability-probed so an older cloud reports its limit honestly; nothing here
// weakens the desktop relay allow-list.

class CloudTask {
  const CloudTask({
    required this.id,
    required this.installId,
    this.name = '',
    this.description = '',
    this.scenario = 'prompt',
    this.definition = const {},
    this.triggerType = 'manual',
    this.triggerConfig = const {},
    this.timezone = 'UTC',
    this.status = 'active',
    this.nextRunAt,
    this.lastRunAt,
    this.hasEventSecret = false,
    this.permissions = const {},
    this.createdAt,
    this.updatedAt,
  });

  factory CloudTask.fromJson(Object? json) {
    final map = _mMap(json);
    return CloudTask(
      id: _mStr(map['id']),
      installId: _mStr(map['installId']),
      name: _mStr(map['name']),
      description: _mStr(map['description']),
      scenario: _mStr(map['scenario']).isEmpty ? 'prompt' : _mStr(map['scenario']),
      definition: _mMap(map['definition']),
      triggerType: _mStr(map['triggerType']).isEmpty ? 'manual' : _mStr(map['triggerType']),
      triggerConfig: _mMap(map['triggerConfig']),
      timezone: _mStr(map['timezone']).isEmpty ? 'UTC' : _mStr(map['timezone']),
      status: _mStr(map['status']).isEmpty ? 'active' : _mStr(map['status']),
      nextRunAt: _marketTime(map['nextRunAt']),
      lastRunAt: _marketTime(map['lastRunAt']),
      hasEventSecret: _mBool(map['hasEventSecret']),
      permissions: {for (final entry in _mMap(map['permissions']).entries) entry.key: _mBool(entry.value)},
      createdAt: _marketTime(map['createdAt']),
      updatedAt: _marketTime(map['updatedAt']),
    );
  }

  final String id;
  final String installId;
  final String name;
  final String description;
  final String scenario;
  final Map<String, dynamic> definition;
  final String triggerType;
  final Map<String, dynamic> triggerConfig;
  final String timezone;
  final String status;
  final DateTime? nextRunAt;
  final DateTime? lastRunAt;
  final bool hasEventSecret;
  final Map<String, bool> permissions;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  bool get canRun => permissions['canRun'] != false;
  bool get canManage => permissions['canManage'] == true;
  bool get canView => permissions['canView'] != false;
  bool get active => status == 'active';

  String get triggerLabel => switch (triggerType) {
    'manual' => '手动',
    'schedule' => '云端定时',
    'condition' => '条件触发',
    'event' => '事件触发',
    _ => triggerType,
  };
  String get statusLabel => switch (status) {
    'active' => '运行中',
    'paused' => '已暂停',
    'archived' => '已归档',
    _ => status,
  };
  String get triggerSummary => switch (triggerType) {
    'manual' => '仅手动运行',
    'schedule' => '${_mStr(triggerConfig['rrule']).isEmpty ? '未配置规则' : _mStr(triggerConfig['rrule'])} · $timezone',
    'condition' => '${_mStr(triggerConfig['rrule'])} · 条件 ${_mStr(_mMap(triggerConfig['condition'])['op'])} · $timezone',
    'event' => '事件驱动${hasEventSecret ? ' · 已配置事件密钥' : ''}',
    _ => triggerType,
  };
  String get nextRunLabel => nextRunAt == null ? '未安排下次运行' : '下次运行 ${_formatCloudTime(nextRunAt)}';

  List<String> get policyLines {
    final approval = _mMap(definition['approval']);
    final quota = _mMap(definition['quota']);
    final action = _mMap(definition['action']);
    final lines = <String>[
      if (scenario == 'refund_audit') '退款异常巡检场景（只读快照，不推断原因）',
      if (_mBool(approval['required']))
        '审批后写入：${_mStr(action['webpageId']).isEmpty ? '已授权网页' : _mStr(action['webpageId'])}'
      else
        '无需审批写入',
      if (_mStr(definition['modelId']).isNotEmpty) '模型 ${_mStr(definition['modelId'])}',
      if (quota.isNotEmpty) '配额 ${quota.entries.map((e) => '${e.key}=${e.value}').join(' / ')}',
      if (definition['highValueThreshold'] != null) '高额退款阈值 ${definition['highValueThreshold']}',
      if (definition['pendingTimeoutHours'] != null) '待处理超时 ${definition['pendingTimeoutHours']} 小时',
    ];
    return lines;
  }

  String get policySummary => policyLines.isEmpty ? '默认云端策略' : policyLines.take(2).join(' · ');
  String get scenarioLabel => switch (scenario) {
    'refund_audit' => '退款异常巡检',
    'prompt' => '云端提示词任务',
    _ => scenario,
  };

  Map<String, dynamic> toJson() => {
    'id': id,
    'installId': installId,
    'name': name,
    'description': description,
    'scenario': scenario,
    'definition': definition,
    'triggerType': triggerType,
    'triggerConfig': triggerConfig,
    'timezone': timezone,
    'status': status,
    if (nextRunAt != null) 'nextRunAt': nextRunAt!.toIso8601String(),
    if (lastRunAt != null) 'lastRunAt': lastRunAt!.toIso8601String(),
    'hasEventSecret': hasEventSecret,
    'permissions': permissions,
    if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
    if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
  };
}

class CloudRefundAnomaly {
  const CloudRefundAnomaly({
    required this.code,
    this.severity = '',
    this.message = '',
    this.refundId,
    this.orderId,
    this.evidence = const {},
  });
  factory CloudRefundAnomaly.fromJson(Object? json) {
    final map = _mMap(json);
    return CloudRefundAnomaly(
      code: _mStr(map['code']),
      severity: _mStr(map['severity']),
      message: _mStr(map['message']),
      refundId: _mStrOrNull(map['refundId']),
      orderId: _mStrOrNull(map['orderId']),
      evidence: _mMap(map['evidence']),
    );
  }
  final String code;
  final String severity;
  final String message;
  final String? refundId;
  final String? orderId;
  final Map<String, dynamic> evidence;

  String get severityLabel => switch (severity) {
    'high' => '高',
    'medium' => '中',
    'low' => '低',
    _ => severity,
  };

  String get evidenceLabel {
    if (evidence.isEmpty) return '';
    return evidence.entries.map((entry) => '${entry.key}=${entry.value}').join(' · ');
  }
}

/// Evidence from a cloud `refund_audit` run output (open-webui bot_tasks).
class CloudRefundAudit {
  const CloudRefundAudit({
    required this.scanned,
    this.validRecords = 0,
    this.totalRefundAmount = 0,
    this.anomalyCount = 0,
    this.severityCounts = const {},
    this.ruleCounts = const {},
    this.anomalies = const [],
    this.threshold,
    this.pendingTimeoutHours,
    this.asOf,
    this.windowStart,
    this.windowEnd,
    this.snapshotSha256 = '',
    this.generatedAt,
    this.reportTitle = '',
    this.reportMarkdown = '',
    this.narrative,
    this.applied = const {},
  });

  static CloudRefundAudit? fromOutput(Map<String, dynamic> output) {
    final analysis = _mMap(output['analysis']);
    if (analysis.isEmpty) return null;
    if (_mStr(output['scenario']).isNotEmpty && _mStr(output['scenario']) != 'refund_audit') return null;
    final report = _mMap(output['report']);
    return CloudRefundAudit(
      scanned: _mInt(analysis['scanned']),
      validRecords: _mInt(analysis['validRecords']),
      totalRefundAmount: _mDouble(analysis['totalRefundAmount']),
      anomalyCount: _mInt(analysis['anomalyCount']),
      severityCounts: {
        for (final entry in _mMap(analysis['severityCounts']).entries) entry.key: _mInt(entry.value),
      },
      ruleCounts: {
        for (final entry in _mMap(analysis['ruleCounts']).entries) entry.key: _mInt(entry.value),
      },
      anomalies: [for (final row in _mList(analysis['anomalies'])) CloudRefundAnomaly.fromJson(row)],
      threshold: analysis['threshold'] is num ? (analysis['threshold'] as num).toDouble() : null,
      pendingTimeoutHours: analysis['pendingTimeoutHours'] is num ? (analysis['pendingTimeoutHours'] as num).toDouble() : null,
      asOf: _marketTime(analysis['asOf']),
      windowStart: _marketTime(_mMap(analysis['window'])['start']),
      windowEnd: _marketTime(_mMap(analysis['window'])['end']),
      snapshotSha256: _mStr(analysis['snapshotSha256']),
      generatedAt: _marketTime(analysis['generatedAt']),
      reportTitle: _mStr(report['title']),
      reportMarkdown: _mStr(report['markdown']),
      narrative: _mStrOrNull(output['narrative']),
      applied: _mMap(output['applied']),
    );
  }

  final int scanned;
  final int validRecords;
  final double totalRefundAmount;
  final int anomalyCount;
  final Map<String, int> severityCounts;
  final Map<String, int> ruleCounts;
  final List<CloudRefundAnomaly> anomalies;
  final double? threshold;
  final double? pendingTimeoutHours;
  final DateTime? asOf;
  final DateTime? windowStart;
  final DateTime? windowEnd;
  final String snapshotSha256;
  final DateTime? generatedAt;
  final String reportTitle;
  final String reportMarkdown;
  final String? narrative;
  final Map<String, dynamic> applied;

  bool get appliedToPage => applied.isNotEmpty;
  String get snapshotLabel {
    final time = _formatCloudTime(asOf);
    final window = windowStart != null && windowEnd != null
        ? ' · 对比/统计时段 ${_formatCloudTime(windowStart)} – ${_formatCloudTime(windowEnd)}'
        : '';
    final digest = snapshotSha256.length >= 12 ? ' · 快照校验 ${snapshotSha256.substring(0, 12)}' : '';
    return '数据时间 $time$window$digest';
  }
  String get severitySummary {
    final high = severityCounts['high'] ?? 0, medium = severityCounts['medium'] ?? 0, low = severityCounts['low'] ?? 0;
    return '高 $high / 中 $medium / 低 $low';
  }
  String get thresholdLabel => threshold == null ? '未配置高额阈值' : '高额退款阈值 ${threshold!.toStringAsFixed(0)}';

  Map<String, dynamic> toJson() => {
    'scanned': scanned,
    'anomalyCount': anomalyCount,
    'asOf': asOf?.toIso8601String(),
    'snapshotSha256': snapshotSha256,
  };
}

class CloudRun {
  const CloudRun({
    required this.id,
    required this.taskId,
    required this.installId,
    this.triggerType = 'manual',
    this.triggeredBy = '',
    this.executionUserId = '',
    this.status = '',
    this.dedupeKey,
    this.occurrenceAt,
    this.attempt = 1,
    this.maxAttempts = 1,
    this.cancelRequested = false,
    this.input = const {},
    this.output = const {},
    this.artifactRefs = const [],
    this.errorCode,
    this.errorDetail,
    this.startedAt,
    this.finishedAt,
    this.createdAt,
    this.updatedAt,
    this.taskName = '',
  });

  factory CloudRun.fromJson(Object? json, {String taskName = ''}) {
    final map = _mMap(json);
    return CloudRun(
      id: _mStr(map['id']),
      taskId: _mStr(map['taskId']),
      installId: _mStr(map['installId']),
      triggerType: _mStr(map['triggerType']).isEmpty ? 'manual' : _mStr(map['triggerType']),
      triggeredBy: _mStr(map['triggeredBy']),
      executionUserId: _mStr(map['executionUserId']),
      status: _mStr(map['status']),
      dedupeKey: _mStrOrNull(map['dedupeKey']),
      occurrenceAt: _marketTime(map['occurrenceAt']),
      attempt: _mInt(map['attempt']) == 0 ? 1 : _mInt(map['attempt']),
      maxAttempts: _mInt(map['maxAttempts']) == 0 ? 1 : _mInt(map['maxAttempts']),
      cancelRequested: _mBool(map['cancelRequested']),
      input: _mMap(map['input']),
      output: _mMap(map['output']),
      artifactRefs: [for (final row in _mList(map['artifactRefs'])) _mMap(row)],
      errorCode: _mStrOrNull(map['errorCode']),
      errorDetail: _mStrOrNull(map['errorDetail']),
      startedAt: _marketTime(map['startedAt']),
      finishedAt: _marketTime(map['finishedAt']),
      createdAt: _marketTime(map['createdAt']),
      updatedAt: _marketTime(map['updatedAt']),
      taskName: taskName,
    );
  }

  final String id;
  final String taskId;
  final String installId;
  final String triggerType;
  final String triggeredBy;
  final String executionUserId;
  final String status;
  final String? dedupeKey;
  final DateTime? occurrenceAt;
  final int attempt;
  final int maxAttempts;
  final bool cancelRequested;
  final Map<String, dynamic> input;
  final Map<String, dynamic> output;
  final List<Map<String, dynamic>> artifactRefs;
  final String? errorCode;
  final String? errorDetail;
  final DateTime? startedAt;
  final DateTime? finishedAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final String taskName;

  bool get terminal => _terminalStatuses.contains(status);
  bool get running => const {'queued', 'running'}.contains(status);
  bool get waitingApproval => status == 'waiting_approval' || status == 'awaiting_approval';
  CloudRefundAudit? get refundAudit => CloudRefundAudit.fromOutput(output);
  String get statusLabel => switch (status) {
    'queued' => '排队中',
    'running' => '运行中',
    'waiting_approval' || 'awaiting_approval' => '待审批',
    'succeeded' || 'completed' || 'success' => '已完成',
    'failed' => '失败',
    'cancelled' => '已取消',
    'revoked' => '已撤销',
    'skipped' => '已跳过',
    _ => status.isEmpty ? '未知' : status,
  };
  String get triggerLabel => switch (triggerType) {
    'manual' => '手动',
    'schedule' => '定时',
    'condition' => '条件',
    'event' => '事件',
    _ => triggerType,
  };
  String get errorLabel => [errorCode, errorDetail].where((item) => item != null && item.isNotEmpty).join(' · ');

  Map<String, dynamic> toJson() => {
    'id': id,
    'taskId': taskId,
    'installId': installId,
    'triggerType': triggerType,
    'status': status,
    'attempt': attempt,
    'maxAttempts': maxAttempts,
    'output': output,
    'artifactRefs': artifactRefs,
    if (errorCode != null) 'errorCode': errorCode,
    if (errorDetail != null) 'errorDetail': errorDetail,
    if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
    if (finishedAt != null) 'finishedAt': finishedAt!.toIso8601String(),
    if (taskName.isNotEmpty) 'taskName': taskName,
  };
}

const _terminalStatuses = <String>{'succeeded', 'completed', 'success', 'failed', 'cancelled', 'revoked', 'skipped'};

class CloudApproval {
  const CloudApproval({
    required this.id,
    required this.runId,
    required this.taskId,
    required this.installId,
    this.taskName = '',
    this.runStatus = '',
    this.stepKey = '',
    this.actionType = '',
    this.target = const {},
    this.payload = const {},
    this.status = 'pending',
    this.requestedBy = '',
    this.executionUserId = '',
    this.decidedBy,
    this.decisionNote,
    this.decidedAt,
    this.createdAt,
    this.updatedAt,
    this.canDecide = false,
  });

  factory CloudApproval.fromJson(Object? json) {
    final map = _mMap(json);
    return CloudApproval(
      id: _mStr(map['id']),
      runId: _mStr(map['runId']),
      taskId: _mStr(map['taskId']),
      installId: _mStr(map['installId']),
      taskName: _mStr(map['taskName']),
      runStatus: _mStr(map['runStatus']),
      stepKey: _mStr(map['stepKey']),
      actionType: _mStr(map['actionType']),
      target: _mMap(map['target']),
      payload: _mMap(map['payload']),
      status: _mStr(map['status']).isEmpty ? 'pending' : _mStr(map['status']),
      requestedBy: _mStr(map['requestedBy']),
      executionUserId: _mStr(map['executionUserId']),
      decidedBy: _mStrOrNull(map['decidedBy']),
      decisionNote: _mStrOrNull(map['decisionNote']),
      decidedAt: _marketTime(map['decidedAt']),
      createdAt: _marketTime(map['createdAt']),
      updatedAt: _marketTime(map['updatedAt']),
      canDecide: _mBool(map['canDecide']),
    );
  }

  final String id;
  final String runId;
  final String taskId;
  final String installId;
  final String taskName;
  final String runStatus;
  final String stepKey;
  final String actionType;
  final Map<String, dynamic> target;
  final Map<String, dynamic> payload;
  final String status;
  final String requestedBy;
  final String executionUserId;
  final String? decidedBy;
  final String? decisionNote;
  final DateTime? decidedAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final bool canDecide;

  bool get pending => status == 'pending';
  String get title => taskName.isNotEmpty ? taskName : (_mStr(target['title']).isNotEmpty ? _mStr(target['title']) : '云端任务审批');
  String get webpageId => _mStr(target['webpageId']).isNotEmpty ? _mStr(target['webpageId']) : _mStr(payload['webpageId']);
  String get summary {
    final summary = _mMap(payload['summary']);
    if (summary.isNotEmpty) {
      return '扫描 ${summary['scanned'] ?? 0} 条 · 异常 ${summary['anomalyCount'] ?? 0} 条';
    }
    return _mStr(payload['title']).isNotEmpty ? _mStr(payload['title']) : '更新授权网页前需要你核对报告';
  }
  String get statusLabel => switch (status) {
    'pending' => '待审批',
    'approved' => '已通过',
    'rejected' => '已拒绝',
    'cancelled' => '已取消',
    _ => status,
  };
  String get expectedVersionLabel {
    final revision = payload['expectedRevision'];
    final versionId = _mStr(payload['expectedVersionId']);
    return [
      if (revision != null) '预期版本 $revision',
      if (versionId.isNotEmpty) '版本 ${versionId.length > 10 ? versionId.substring(0, 10) : versionId}',
    ].join(' · ');
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'runId': runId,
    'taskId': taskId,
    'installId': installId,
    'taskName': taskName,
    'runStatus': runStatus,
    'stepKey': stepKey,
    'actionType': actionType,
    'target': target,
    'payload': payload,
    'status': status,
    'canDecide': canDecide,
    if (decidedAt != null) 'decidedAt': decidedAt!.toIso8601String(),
    if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
  };
}

class CloudNotification {
  const CloudNotification({
    required this.id,
    this.taskId,
    this.runId,
    this.kind = '',
    this.title = '',
    this.body = '',
    this.readAt,
    this.createdAt,
  });
  factory CloudNotification.fromJson(Object? json) {
    final map = _mMap(json);
    return CloudNotification(
      id: _mStr(map['id']),
      taskId: _mStrOrNull(map['taskId']),
      runId: _mStrOrNull(map['runId']),
      kind: _mStr(map['kind']),
      title: _mStr(map['title']),
      body: _mStr(map['body']),
      readAt: _marketTime(map['readAt']),
      createdAt: _marketTime(map['createdAt']),
    );
  }
  final String id;
  final String? taskId;
  final String? runId;
  final String kind;
  final String title;
  final String body;
  final DateTime? readAt;
  final DateTime? createdAt;

  bool get unread => readAt == null;
  String get kindLabel => switch (kind) {
    'approval_required' => '待审批',
    'external_approval_updated' => '数智审批更新',
    'run_succeeded' => '运行完成',
    'run_failed' => '运行失败',
    'run_cancelled' => '运行取消',
    'task_paused' => '任务暂停',
    'install_status_changed' => '副本状态变化',
    _ => kind.isEmpty ? '通知' : kind,
  };

  Map<String, dynamic> toJson() => {
    'id': id,
    if (taskId != null) 'taskId': taskId,
    if (runId != null) 'runId': runId,
    'kind': kind,
    'title': title,
    'body': body,
    if (readAt != null) 'readAt': readAt!.toIso8601String(),
    if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
  };
}

class CloudRunDetail {
  const CloudRunDetail({required this.run, this.taskName = '', this.scenario = '', this.approvals = const []});
  factory CloudRunDetail.fromJson(Object? json) {
    final map = _mMap(json);
    final task = _mMap(map['task']);
    return CloudRunDetail(
      run: CloudRun.fromJson(map['run'], taskName: _mStr(task['name'])),
      taskName: _mStr(task['name']),
      scenario: _mStr(task['scenario']),
      approvals: [for (final row in _mList(map['approvals'])) CloudApproval.fromJson(row)],
    );
  }
  final CloudRun run;
  final String taskName;
  final String scenario;
  final List<CloudApproval> approvals;
}

class CloudFeedback {
  const CloudFeedback({
    this.id = '',
    this.resourceType = '',
    this.resourceId = '',
    this.helpful,
    this.corrected,
    this.timeSavedMinutes,
    this.reasonCode,
  });
  factory CloudFeedback.fromJson(Object? json) {
    final map = _mMap(json);
    return CloudFeedback(
      id: _mStr(map['id']),
      resourceType: _mStr(map['resourceType']),
      resourceId: _mStr(map['resourceId']),
      helpful: map['helpful'] is bool ? _mBool(map['helpful']) : null,
      corrected: map['corrected'] is bool ? _mBool(map['corrected']) : null,
      timeSavedMinutes: map['timeSavedMinutes'] is num ? (map['timeSavedMinutes'] as num).toInt() : null,
      reasonCode: _mStrOrNull(map['reasonCode']),
    );
  }
  final String id;
  final String resourceType;
  final String resourceId;
  final bool? helpful;
  final bool? corrected;
  final int? timeSavedMinutes;
  final String? reasonCode;

  Map<String, dynamic> toJson() => {
    'id': id,
    'resourceType': resourceType,
    'resourceId': resourceId,
    if (helpful != null) 'helpful': helpful,
    if (corrected != null) 'corrected': corrected,
    if (timeSavedMinutes != null) 'timeSavedMinutes': timeSavedMinutes,
    if (reasonCode != null) 'reasonCode': reasonCode,
  };
}

class CloudDistillResult {
  const CloudDistillResult({
    required this.install,
    this.sourceChatId = '',
    this.messageIds = const [],
    this.rules = const [],
    this.materials = const {},
    this.chatIsolated = true,
  });
  factory CloudDistillResult.fromJson(Object? json) {
    final map = _mMap(json);
    final distillation = _mMap(map['distillation']);
    return CloudDistillResult(
      install: MarketInstall.fromJson(map['install']),
      sourceChatId: _mStr(distillation['sourceChatId']),
      messageIds: [for (final item in _mList(distillation['messageIds'])) if (item is String) item],
      rules: [for (final item in _mList(distillation['rules'])) if (item is String) item],
      materials: _mMap(distillation['materials']),
      chatIsolated: distillation['chatIsolated'] != false,
    );
  }
  final MarketInstall install;
  final String sourceChatId;
  final List<String> messageIds;
  final List<String> rules;
  final Map<String, dynamic> materials;
  final bool chatIsolated;

  Map<String, dynamic> toJson() => {
    'install': install.toJson(),
    'distillation': {
      'sourceChatId': sourceChatId,
      'messageIds': messageIds,
      'rules': rules,
      'materials': materials,
      'chatIsolated': chatIsolated,
    },
  };
}

class CloudTemplateTry {
  const CloudTemplateTry({
    required this.templateId,
    this.modelId = '',
    this.output = '',
    this.durationMs = 0,
    this.sideEffects = false,
    this.note = '',
  });
  factory CloudTemplateTry.fromJson(Object? json) {
    final map = _mMap(json);
    return CloudTemplateTry(
      templateId: _mStr(map['templateId']),
      modelId: _mStr(map['modelId']),
      output: _mStr(map['output']),
      durationMs: _mInt(map['durationMs']),
      sideEffects: _mBool(map['sideEffects']),
      note: _mStr(map['note']),
    );
  }
  final String templateId;
  final String modelId;
  final String output;
  final int durationMs;
  final bool sideEffects;
  final String note;
}

class CloudWorkSnapshot {
  const CloudWorkSnapshot({
    this.installs = const [],
    this.tasks = const [],
    this.runs = const [],
    this.approvals = const [],
    this.notifications = const [],
    this.unreadCount = 0,
    this.unavailable = const {},
    this.problems = const {},
    this.loadedAt,
  });

  factory CloudWorkSnapshot.fromJson(Object? json) {
    final map = _mMap(json);
    return CloudWorkSnapshot(
      installs: [for (final row in _mList(map['installs'])) MarketInstall.fromJson(row)],
      tasks: [for (final row in _mList(map['tasks'])) CloudTask.fromJson(row)],
      runs: [for (final row in _mList(map['runs'])) CloudRun.fromJson(row)],
      approvals: [for (final row in _mList(map['approvals'])) CloudApproval.fromJson(row)],
      notifications: [for (final row in _mList(map['notifications'])) CloudNotification.fromJson(row)],
      unreadCount: _mInt(map['unreadCount']),
      unavailable: {for (final item in _mList(map['unavailable'])) if (item is String) item},
      problems: {for (final entry in _mMap(map['problems']).entries) entry.key: entry.value.toString()},
      loadedAt: _marketTime(map['loadedAt']),
    );
  }

  final List<MarketInstall> installs;
  final List<CloudTask> tasks;
  final List<CloudRun> runs;
  final List<CloudApproval> approvals;
  final List<CloudNotification> notifications;
  final int unreadCount;
  final Set<String> unavailable;
  final Map<String, String> problems;
  final DateTime? loadedAt;

  bool get serviceAvailable => !unavailable.contains('installs') && !unavailable.contains('tasks');
  bool get hasAny => installs.isNotEmpty || tasks.isNotEmpty || approvals.isNotEmpty || notifications.isNotEmpty;
  List<CloudApproval> get pendingApprovals => approvals.where((item) => item.pending).toList();
  List<CloudRun> get activeRuns => runs.where((run) => run.running || run.waitingApproval).toList();
  CloudTask? taskById(String id) => tasks.where((task) => task.id == id).firstOrNull;
  MarketInstall? installById(String id) => installs.where((item) => item.id == id).firstOrNull;
  List<CloudRun> runsOf(String taskId) => runs.where((run) => run.taskId == taskId).toList();
  String get limitation {
    if (serviceAvailable) return '';
    if (unavailable.contains('installs')) return '当前服务端尚未提供云端 Bot 工作区接口';
    if (unavailable.contains('tasks')) return '当前服务端尚未提供云端任务接口';
    return problems.values.join('；');
  }

  CloudWorkSnapshot copyWith({
    List<MarketInstall>? installs,
    List<CloudTask>? tasks,
    List<CloudRun>? runs,
    List<CloudApproval>? approvals,
    List<CloudNotification>? notifications,
    int? unreadCount,
    Set<String>? unavailable,
    Map<String, String>? problems,
    DateTime? loadedAt,
  }) => CloudWorkSnapshot(
    installs: installs ?? this.installs,
    tasks: tasks ?? this.tasks,
    runs: runs ?? this.runs,
    approvals: approvals ?? this.approvals,
    notifications: notifications ?? this.notifications,
    unreadCount: unreadCount ?? this.unreadCount,
    unavailable: unavailable ?? this.unavailable,
    problems: problems ?? this.problems,
    loadedAt: loadedAt ?? this.loadedAt,
  );

  Map<String, dynamic> toJson() => {
    'installs': [for (final item in installs) item.toJson()],
    'tasks': [for (final item in tasks) item.toJson()],
    'runs': [for (final item in runs) item.toJson()],
    'approvals': [for (final item in approvals) item.toJson()],
    'notifications': [for (final item in notifications) item.toJson()],
    'unreadCount': unreadCount,
    'unavailable': unavailable.toList(),
    'problems': problems,
    if (loadedAt != null) 'loadedAt': loadedAt!.toIso8601String(),
  };
}

String _formatCloudTime(DateTime? time) {
  final local = time?.toLocal();
  if (local == null) return '—';
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
}

extension CloudWorkApi on PengbaoCloud {
  Future<MarketReply> _cloud(String method, String path, {Map<String, Object?>? body}) =>
      _marketSend(this, method, path, body: body);

  /// Probes the cloud workspace and collects installs, tasks, recent runs,
  /// pending approvals and notifications. Sections the server does not expose
  /// yet are reported in [CloudWorkSnapshot.unavailable], never faked.
  Future<CloudWorkSnapshot> cloudWorkSnapshot() async {
    final caps = _capsFor(this);
    final unavailable = <String>{};
    final problems = <String, String>{};

    var installs = <MarketInstall>[];
    if (caps['cw.installs'] == false) {
      unavailable.add('installs');
    } else {
      final reply = await _cloud('GET', '/api/v1/bots/installs?scope=all');
      if (reply.missingRoute) {
        caps['cw.installs'] = false;
        unavailable.add('installs');
      } else if (!reply.ok) {
        problems['installs'] = reply.detail ?? '加载云端 Bot 失败（${reply.status}）';
      } else {
        caps['cw.installs'] = true;
        installs = [for (final row in _mList(reply.map?['installs'])) MarketInstall.fromJson(row)];
      }
    }

    final futures = <Future<void>>[];
    final tasks = <CloudTask>[];
    final runs = <CloudRun>[];
    var approvals = <CloudApproval>[];
    var notifications = <CloudNotification>[];
    var unread = 0;
    if (caps['cw.tasks'] != false) {
      futures.add(() async {
        if (installs.isEmpty && !unavailable.contains('installs')) {
          caps['cw.tasks'] = true;
          return;
        }
        if (unavailable.contains('installs')) {
          unavailable.add('tasks');
          return;
        }
        var missing = false;
        for (final install in installs.take(20)) {
          final reply = await _cloud('GET', '/api/v1/bots/installs/${Uri.encodeComponent(install.id)}/tasks');
          if (reply.missingRoute) {
            missing = true;
            break;
          }
          if (!reply.ok) {
            problems['tasks'] = reply.detail ?? '加载云端任务失败（${reply.status}）';
            continue;
          }
          for (final row in _mList(reply.map?['tasks'])) {
            tasks.add(CloudTask.fromJson(row));
          }
        }
        if (missing) {
          caps['cw.tasks'] = false;
          unavailable.add('tasks');
        } else {
          caps['cw.tasks'] = true;
        }
      }());
    } else {
      unavailable.add('tasks');
    }

    if (caps['cw.approvals'] != false) {
      futures.add(() async {
        final reply = await _cloud('GET', '/api/v1/bots/approvals?status=all');
        if (reply.missingRoute) {
          caps['cw.approvals'] = false;
          unavailable.add('approvals');
          return;
        }
        if (!reply.ok) {
          problems['approvals'] = reply.detail ?? '加载云端审批失败（${reply.status}）';
          return;
        }
        caps['cw.approvals'] = true;
        approvals = [for (final row in _mList(reply.map?['approvals'])) CloudApproval.fromJson(row)];
      }());
    } else {
      unavailable.add('approvals');
    }

    if (caps['cw.notifications'] != false) {
      futures.add(() async {
        final reply = await _cloud('GET', '/api/v1/bots/notifications?unread_only=false&limit=50');
        if (reply.missingRoute) {
          caps['cw.notifications'] = false;
          unavailable.add('notifications');
          return;
        }
        if (!reply.ok) {
          problems['notifications'] = reply.detail ?? '加载云端通知失败（${reply.status}）';
          return;
        }
        caps['cw.notifications'] = true;
        final map = reply.map ?? const <String, dynamic>{};
        notifications = [for (final row in _mList(map['items'])) CloudNotification.fromJson(row)];
        unread = _mInt(map['unreadCount']);
      }());
    } else {
      unavailable.add('notifications');
    }

    await Future.wait(futures);

    // Recent runs make results/evidence visible without opening each task.
    if (tasks.isNotEmpty && caps['cw.runs'] != false) {
      var missing = false;
      final wanted = tasks.where((task) => task.lastRunAt != null || task.scenario == 'refund_audit' || task.active).take(12).toList();
      final listed = await Future.wait([
        for (final task in wanted)
          () async {
            final reply = await _cloud('GET', '/api/v1/bots/tasks/${Uri.encodeComponent(task.id)}/runs?limit=5');
            if (reply.missingRoute) {
              missing = true;
              return const <CloudRun>[];
            }
            if (!reply.ok) return const <CloudRun>[];
            return [
              for (final row in _mList(reply.map?['runs'])) CloudRun.fromJson(row, taskName: task.name),
            ];
          }(),
      ]);
      if (missing) {
        caps['cw.runs'] = false;
        unavailable.add('runs');
      } else {
        caps['cw.runs'] = true;
        for (final list in listed) {
          runs.addAll(list);
        }
      }
    } else if (!unavailable.contains('tasks')) {
      if (caps['cw.runs'] == false) unavailable.add('runs');
    }
    runs.sort((a, b) => (b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0)).compareTo(a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0)));

    return CloudWorkSnapshot(
      installs: installs,
      tasks: tasks,
      runs: runs,
      approvals: approvals,
      notifications: notifications,
      unreadCount: unread,
      unavailable: unavailable,
      problems: problems,
      loadedAt: DateTime.now().toUtc(),
    );
  }

  Future<CloudRunDetail?> loadCloudRun(String runId) async {
    final reply = await _cloud('GET', '/api/v1/bots/runs/${Uri.encodeComponent(runId)}');
    if (reply.missingRoute) {
      _capsFor(this)['cw.runs'] = false;
      return null;
    }
    reply.ensureOk('加载云端运行详情失败');
    return CloudRunDetail.fromJson(reply.data);
  }

  Future<CloudRun?> triggerCloudTaskRun(String taskId, {Map<String, dynamic>? input, String? idempotencyKey}) async {
    final reply = await _cloud('POST', '/api/v1/bots/tasks/${Uri.encodeComponent(taskId)}/runs', body: {
      if (input != null && input.isNotEmpty) 'input': input,
      if (idempotencyKey != null && idempotencyKey.trim().isNotEmpty) 'idempotencyKey': idempotencyKey.trim(),
    });
    if (reply.missingRoute) {
      _capsFor(this)['cw.tasks'] = false;
      return null;
    }
    reply.ensureOk('运行云端任务失败');
    final map = reply.map ?? const <String, dynamic>{};
    return map['run'] is Map ? CloudRun.fromJson(map['run']) : null;
  }

  /// Reads back the external data-service approval state; the cloud endpoint
  /// never approves or applies anything on the user's behalf.
  Future<({CloudRun run, Map<String, dynamic> externalApproval})?> refreshCloudRunExternalApproval(String runId) async {
    final caps = _capsFor(this);
    if (caps['cw.externalApproval'] == false) return null;
    final reply = await _cloud('POST', '/api/v1/bots/runs/${Uri.encodeComponent(runId)}/refresh-external-approval');
    if (reply.missingRoute) {
      caps['cw.externalApproval'] = false;
      return null;
    }
    reply.ensureOk('刷新数智审批状态失败');
    caps['cw.externalApproval'] = true;
    final map = reply.map ?? const <String, dynamic>{};
    final run = map['run'] is Map ? CloudRun.fromJson(map['run']) : null;
    if (run == null) return null;
    return (run: run, externalApproval: _mMap(map['externalApproval']));
  }

  Future<CloudRun?> cancelCloudRun(String runId, {String reason = ''}) async {
    final query = reason.trim().isEmpty ? '' : '?reason=${Uri.encodeQueryComponent(reason.trim())}';
    final reply = await _cloud('POST', '/api/v1/bots/runs/${Uri.encodeComponent(runId)}/cancel$query');
    if (reply.missingRoute) return null;
    reply.ensureOk('取消云端运行失败');
    final map = reply.map ?? const <String, dynamic>{};
    return map['run'] is Map ? CloudRun.fromJson(map['run']) : null;
  }

  Future<CloudTask?> setCloudTaskLifecycle(String taskId, String action) async {
    if (!const {'pause', 'resume', 'archive'}.contains(action)) throw const PengbaoFailure('不支持的任务操作');
    final reply = await _cloud('POST', '/api/v1/bots/tasks/${Uri.encodeComponent(taskId)}/$action');
    if (reply.missingRoute) return null;
    reply.ensureOk('更新云端任务状态失败');
    final map = reply.map ?? const <String, dynamic>{};
    return map['task'] is Map ? CloudTask.fromJson(map['task']) : null;
  }

  /// Approves or rejects a cloud task approval. Throws [PengbaoFailure] with
  /// the server detail on stale/forbidden decisions; null when not deployed.
  Future<({CloudApproval approval, CloudRun? run})?> decideCloudApproval(
    String approvalId, {
    required bool approve,
    String? note,
  }) async {
    final reply = await _cloud('POST', '/api/v1/bots/approvals/${Uri.encodeComponent(approvalId)}/decision', body: {
      'decision': approve ? 'approve' : 'reject',
      if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
    });
    if (reply.missingRoute) {
      _capsFor(this)['cw.approvals'] = false;
      return null;
    }
    reply.ensureOk('审批提交失败');
    final map = reply.map ?? const <String, dynamic>{};
    return (
      approval: CloudApproval.fromJson(map['approval'] ?? const <String, dynamic>{}),
      run: map['run'] is Map ? CloudRun.fromJson(map['run']) : null,
    );
  }

  Future<bool?> markCloudNotificationsRead({String? id}) async {
    final reply = await _cloud('POST', '/api/v1/bots/notifications/read', body: {if (id != null && id.isNotEmpty) 'id': id});
    if (reply.missingRoute) return null;
    reply.ensureOk('标记通知已读失败');
    return _mInt(reply.map?['updated']) >= 0;
  }

  Future<CloudFeedback?> submitCloudFeedback({
    required String resourceType,
    required String resourceId,
    bool? helpful,
    bool? corrected,
    int? timeSavedMinutes,
    String? reasonCode,
  }) async {
    final reply = await _cloud('POST', '/api/v1/bots/feedback', body: {
      'resourceType': resourceType,
      'resourceId': resourceId,
      'helpful': ?helpful,
      'corrected': ?corrected,
      'timeSavedMinutes': ?timeSavedMinutes,
      if (reasonCode != null && reasonCode.isNotEmpty) 'reasonCode': reasonCode,
    });
    if (reply.missingRoute) return null;
    reply.ensureOk('提交反馈失败');
    return CloudFeedback.fromJson(reply.map?['feedback']);
  }

  /// Distills user-confirmed rules and explicitly selected chat messages into
  /// a personal cloud Bot. The source chat is never copied.
  Future<CloudDistillResult?> distillCloudChat({
    required String chatId,
    required List<String> rules,
    required bool confirm,
    List<String> messageIds = const [],
    Map<String, List<String>> materials = const {},
    String? name,
    String? description,
    String? modelId,
  }) async {
    final reply = await _cloud('POST', '/api/v1/bots/distill', body: {
      'chatId': chatId,
      'rules': rules,
      'confirm': confirm,
      if (messageIds.isNotEmpty) 'messageIds': messageIds,
      if (materials.isNotEmpty) 'materials': {
        for (final entry in materials.entries)
          if (entry.value.isNotEmpty) entry.key: entry.value,
      },
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      if (description != null && description.trim().isNotEmpty) 'description': description.trim(),
      if (modelId != null && modelId.trim().isNotEmpty) 'modelId': modelId.trim(),
    });
    if (reply.missingRoute) {
      _capsFor(this)['cw.distill'] = false;
      return null;
    }
    reply.ensureOk('提炼并创建云端 Bot 失败');
    return CloudDistillResult.fromJson(reply.data);
  }

  Future<CloudTemplateTry?> tryCloudTemplate(
    String templateId, {
    Object? input,
    String? modelId,
    String? installId,
  }) async {
    final reply = await _cloud('POST', '/api/v1/bots/templates/${Uri.encodeComponent(templateId)}/try', body: {
      'input': ?input,
      if (modelId != null && modelId.trim().isNotEmpty) 'modelId': modelId.trim(),
      if (installId != null && installId.trim().isNotEmpty) 'installId': installId.trim(),
    });
    if (reply.missingRoute) {
      _capsFor(this)['cw.try'] = false;
      return null;
    }
    reply.ensureOk('试跑云端模板失败');
    return CloudTemplateTry.fromJson(reply.data);
  }

  Future<List<MarketTemplate>?> cloudOfficialTemplates() async {
    final caps = _capsFor(this);
    if (caps['cw.templates'] == false) return null;
    final reply = await _cloud('GET', '/api/v1/bots/templates');
    if (reply.missingRoute) {
      caps['cw.templates'] = false;
      return null;
    }
    reply.ensureOk('获取云端模板失败');
    caps['cw.templates'] = true;
    return [for (final row in _mList(reply.map?['templates'])) MarketTemplate.fromJson(row)];
  }
}

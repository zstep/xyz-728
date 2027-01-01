// Work-team UI: unified task drawer, approval/evidence sheets, cloud task
// workspace section and refund-inspection evidence. Every state shows where it
// runs (手机 / 已连接电脑 / 云端 / 团队) and whether it is an offline cache.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../pengbao/pengbao_service.dart';
import '../../pengbao/pengbao_work.dart';
import '../../pengbao/pengbao_work_controller.dart';
import '../chat/render/markdown_body.dart';
import '../common/app_dialog.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_widgets.dart';

class WorkSourceChip extends StatelessWidget {
  const WorkSourceChip({super.key, required this.source, this.cached = false, this.prefix});
  final WorkSource source;
  final bool cached;
  final String? prefix;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final icon = switch (source) {
      WorkSource.phone => AppIcons.thisPhone,
      WorkSource.computer => AppIcons.computer,
      WorkSource.cloud => AppIcons.cloud,
      WorkSource.team => AppIcons.team,
    };
    final label = '${prefix ?? ''}${source.label}${cached ? ' · 离线缓存' : ''}';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.primary.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: colors.textTertiary),
          const SizedBox(width: 3),
          Text(label, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
        ],
      ),
    );
  }
}

String _formatTime(DateTime? time) => workTimeLabel(time);

/// Evidence from a runtime-style refund inspection result (stages, pp delta,
/// definitions and attribution).
class RefundInspectionEvidence extends StatelessWidget {
  const RefundInspectionEvidence({super.key, required this.review});
  final RefundInspectionReview review;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final stages = ['beforeShipment', 'afterShipment']
        .map((key) => review.stages[key])
        .whereType<RefundStage>()
        .toList();
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  review.anomaly ? AppIcons.warning : AppIcons.done,
                  size: 17,
                  color: review.anomaly ? colors.danger : theme.colorScheme.primary,
                ),
                const SizedBox(width: 6),
                Expanded(child: Text('退款巡检 · ${review.statusLabel}', style: theme.textTheme.titleSmall)),
              ],
            ),
            const SizedBox(height: 6),
            Text(review.snapshotLabel, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
            const SizedBox(height: 2),
            Text(review.thresholdLabel, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
            if (review.message.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(review.message, style: theme.textTheme.bodyMedium),
            ],
            for (final stage in stages) ...[
              const Divider(height: 18),
              Row(
                children: [
                  Expanded(child: Text(stage.label, style: theme.textTheme.titleSmall)),
                  Text(
                    '${stage.rateLabel} · 上周同日 ${stage.lastWeekLabel} · ${stage.deltaLabel}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: stage.anomaly ? colors.danger : colors.textTertiary,
                      fontWeight: stage.anomaly ? FontWeight.w600 : null,
                    ),
                  ),
                ],
              ),
              if (stage.insufficient)
                Text('本期或上周同日支付单量为 0，无法计算变动', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
            ],
            if (review.dataDefinitions.isNotEmpty) ...[
              const Divider(height: 18),
              Text('数据口径', style: theme.textTheme.labelMedium),
              for (final def in review.dataDefinitions)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    '${def.label}：${def.formula}${def.unit == null ? '' : '（${def.unit}）'}',
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary),
                  ),
                ),
            ],
            const Divider(height: 18),
            Text('原因依据', style: theme.textTheme.labelMedium),
            const SizedBox(height: 3),
            Text(
              review.attributionLabel,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

/// Evidence from a cloud `refund_audit` run output.
class CloudRefundEvidence extends StatelessWidget {
  const CloudRefundEvidence({super.key, required this.audit, this.targetPageId, this.expectedRevision});
  final CloudRefundAudit audit;
  final String? targetPageId;
  final String? expectedRevision;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(AppIcons.warning, size: 17, color: audit.anomalyCount > 0 ? colors.danger : theme.colorScheme.primary),
                const SizedBox(width: 6),
                Expanded(child: Text('退款异常巡检 · 扫描 ${audit.scanned} 条，异常 ${audit.anomalyCount} 条', style: theme.textTheme.titleSmall)),
              ],
            ),
            const SizedBox(height: 6),
            Text(audit.snapshotLabel, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
            const SizedBox(height: 2),
            Text(
              '${audit.thresholdLabel} · 严重度 高 ${audit.severityCounts['high'] ?? 0} / 中 ${audit.severityCounts['medium'] ?? 0} / 低 ${audit.severityCounts['low'] ?? 0} · 退款金额 ${audit.totalRefundAmount.toStringAsFixed(2)}',
              style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
            ),
            if (targetPageId != null || expectedRevision != null) ...[
              const SizedBox(height: 6),
              Text(
                '核对后才更新同一受限网页：${targetPageId ?? '授权网页'}${expectedRevision == null ? '' : ' · 预期版本 $expectedRevision'}',
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (audit.appliedToPage) ...[
              const SizedBox(height: 4),
              Text('已更新网页 ${audit.applied['webpageId'] ?? ''} · 版本 ${audit.applied['revision'] ?? '—'}', style: theme.textTheme.bodySmall),
            ],
            if (audit.narrative != null) ...[
              const SizedBox(height: 8),
              Text(audit.narrative!, style: theme.textTheme.bodySmall),
            ],
            if (audit.anomalies.isNotEmpty) ...[
              const Divider(height: 18),
              Text('异常明细（${audit.anomalies.length}）', style: theme.textTheme.labelMedium),
              for (final item in audit.anomalies.take(20))
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text(
                    '[${item.severityLabel}] ${item.message}${item.evidenceLabel.isEmpty ? '' : ' · ${item.evidenceLabel}'}',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
            ],
            if (audit.reportMarkdown.trim().isNotEmpty) ...[
              const Divider(height: 18),
              Text('巡检报告', style: theme.textTheme.labelMedium),
              const SizedBox(height: 4),
              MarkdownBody(text: audit.reportMarkdown),
            ],
          ],
        ),
      ),
    );
  }
}

Future<String?> _noteDialog(BuildContext context, String title, {String hint = '说明（可选）'}) => showAppDialog<String>(
  context: context,
  builder: (dialog) => _NoteDialog(title: title, hint: hint),
);

class _NoteDialog extends StatefulWidget {
  const _NoteDialog({required this.title, required this.hint});
  final String title;
  final String hint;
  @override
  State<_NoteDialog> createState() => _NoteDialogState();
}

class _NoteDialogState extends State<_NoteDialog> {
  final _controller = TextEditingController();
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      key: const ValueKey('work-note-field'),
      controller: _controller,
      autofocus: true,
      maxLines: 3,
      decoration: InputDecoration(hintText: widget.hint),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
      FilledButton(onPressed: () => Navigator.pop(context, _controller.text.trim()), child: const Text('提交')),
    ],
  );
}

Future<void> _decide(BuildContext context, PengbaoWorkController work, WorkApproval approval, {required bool approve, bool requestChanges = false}) async {
  String? note;
  if (requestChanges) {
    note = await _noteDialog(context, '要求修改', hint: '说明需要修改的内容');
    if (note == null) return;
  } else if (!approve && approval.kind == WorkApprovalKind.cloudTask) {
    note = await _noteDialog(context, '拒绝原因', hint: '可选：告诉维护人拒绝原因');
    if (note == null) return;
  }
  if (!context.mounted) return;
  final outcome = await work.decideApproval(approval, approve: approve, note: note, requestChanges: requestChanges);
  if (!context.mounted) return;
  if (outcome.message != null && (!outcome.ok || outcome.message!.isNotEmpty)) {
    showPengbaoBrief(context, outcome.message!);
  }
}

class ApprovalActions extends StatelessWidget {
  const ApprovalActions({super.key, required this.work, required this.approval, this.detail = false});
  final PengbaoWorkController work;
  final WorkApproval approval;

  /// Detail sheets use distinct keys so a background list card and the sheet
  /// showing the same approval never share a key.
  final bool detail;

  @override
  Widget build(BuildContext context) {
    final key = 'approval:${approval.source.name}:${approval.id}';
    final busy = work.isBusy(key);
    final enabled = approval.pending && approval.canDecide && !busy;
    final prefix = detail ? 'approval-detail-' : 'approval-';
    if (!approval.pending) {
      return Text(approval.statusLabel, style: Theme.of(context).textTheme.labelMedium);
    }
    if (approval.kind == WorkApprovalKind.permission) {
      return Row(
        children: [
          FilledButton(
            key: ValueKey('${prefix}allow-${approval.id}'),
            onPressed: enabled ? () => unawaited(_decide(context, work, approval, approve: true)) : null,
            child: const Text('允许'),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            key: ValueKey('${prefix}deny-${approval.id}'),
            onPressed: enabled ? () => unawaited(_decide(context, work, approval, approve: false)) : null,
            child: const Text('拒绝'),
          ),
        ],
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        FilledButton(
          key: ValueKey('${prefix}approve-${approval.id}'),
          onPressed: enabled ? () => unawaited(_decide(context, work, approval, approve: true)) : null,
          child: const Text('批准'),
        ),
        OutlinedButton(
          key: ValueKey('${prefix}changes-${approval.id}'),
          onPressed: enabled ? () => unawaited(_decide(context, work, approval, approve: false, requestChanges: true)) : null,
          child: const Text('要求修改'),
        ),
        TextButton(
          key: ValueKey('${prefix}reject-${approval.id}'),
          onPressed: enabled ? () => unawaited(_decide(context, work, approval, approve: false)) : null,
          child: const Text('拒绝'),
        ),
      ],
    );
  }
}

class FeedbackRow extends StatelessWidget {
  const FeedbackRow({
    super.key,
    required this.work,
    required this.targetId,
    this.cloudResourceType,
    this.cloudResourceId,
  });
  final PengbaoWorkController work;
  final String targetId;
  final String? cloudResourceType;
  final String? cloudResourceId;

  @override
  Widget build(BuildContext context) {
    final existing = work.feedbackOf(targetId);
    final busy = work.isBusy('feedback:$targetId');
    Future<void> send(bool helpful) async {
      final outcome = await work.submitFeedback(
        targetId: targetId,
        helpful: helpful,
        cloudResourceType: cloudResourceType,
        cloudResourceId: cloudResourceId,
      );
      if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
    }
    return Row(
      children: [
        Text('结果有用吗？', style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(width: 8),
        ChoiceChip(
          key: const ValueKey('feedback-helpful'),
          label: const Text('有用'),
          selected: existing?.helpful == true,
          onSelected: busy ? null : (_) => unawaited(send(true)),
        ),
        const SizedBox(width: 6),
        ChoiceChip(
          key: const ValueKey('feedback-unhelpful'),
          label: const Text('没用'),
          selected: existing?.helpful == false,
          onSelected: busy ? null : (_) => unawaited(send(false)),
        ),
      ],
    );
  }
}

Future<void> showApprovalDetailSheet(
  BuildContext context,
  PengbaoWorkController work,
  WorkApproval approval, {
  VoidCallback? onOpenConversation,
}) {
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (sheet) => _ApprovalDetailSheet(work: work, approval: approval, onOpenConversation: onOpenConversation),
  );
}

class _ApprovalDetailSheet extends StatefulWidget {
  const _ApprovalDetailSheet({required this.work, required this.approval, this.onOpenConversation});
  final PengbaoWorkController work;
  final WorkApproval approval;
  final VoidCallback? onOpenConversation;
  @override
  State<_ApprovalDetailSheet> createState() => _ApprovalDetailSheetState();
}

class _ApprovalDetailSheetState extends State<_ApprovalDetailSheet> {
  CloudRunDetail? _run;
  bool _loading = false;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    if (widget.approval.kind == WorkApprovalKind.cloudTask && widget.approval.runId != null) {
      unawaited(_loadRun());
    }
  }

  Future<void> _loadRun() async {
    if (_loading) return;
    setState(() => _loading = true);
    final detail = await widget.work.loadCloudRunDetail(widget.approval.runId!);
    if (!mounted) return;
    setState(() {
      _run = detail;
      _loading = false;
      _loaded = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: ListenableBuilder(
          listenable: widget.work,
          builder: (context, _) {
            final current = widget.work.approvals
                    .where((item) => item.id == widget.approval.id && item.source == widget.approval.source)
                    .firstOrNull ??
                widget.approval;
            final audit = _run?.run.refundAudit;
            final stages = _run?.run.output;
            final runtimeReview = stages != null && stages['stages'] is Map ? RefundInspectionReview.fromResult(stages) : null;
            final payloadRevision = audit == null ? null : current.proposed['expectedRevision']?.toString();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                SheetTitleBar('审批详情'),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(child: Text(current.title, style: theme.textTheme.titleMedium)),
                          WorkSourceChip(source: current.source, cached: current.source == WorkSource.computer && !widget.work.host.ready),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${current.kindLabel} · ${current.statusLabel}${current.pageId == null ? '' : ' · 网页 ${current.pageId}'}',
                        style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                      ),
                      const SizedBox(height: 8),
                      Text(current.summary, style: theme.textTheme.bodyMedium),
                      if (current.proposed['thresholdPp'] != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text('阈值 ±${current.proposed['thresholdPp']}pp · 数据时间 ${current.proposed['asOf'] ?? '未知'}', style: theme.textTheme.bodySmall),
                        ),
                    ],
                  ),
                ),
                if (runtimeReview != null && runtimeReview.hasEvidence)
                  Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: RefundInspectionEvidence(review: runtimeReview)),
                if (_loading)
                  const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
                if (audit != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: CloudRefundEvidence(
                      audit: audit,
                      targetPageId: current.pageId ?? _run?.approvals.firstOrNull?.webpageId,
                      expectedRevision: payloadRevision,
                    ),
                  ),
                if (_loaded && _run == null && current.kind == WorkApprovalKind.cloudTask)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
                    child: Text('未能加载运行证据：${widget.work.cloudProblem ?? '请稍后重试'}', style: TextStyle(color: colors.textTertiary)),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
                  child: ApprovalActions(work: widget.work, approval: current, detail: true),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                  child: FeedbackRow(
                    work: widget.work,
                    targetId: 'approval:${current.source.name}:${current.id}',
                    cloudResourceType: current.kind == WorkApprovalKind.cloudTask && current.runId != null ? 'run' : null,
                    cloudResourceId: current.runId,
                  ),
                ),
                if (current.kind == WorkApprovalKind.permission && widget.onOpenConversation != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                    child: TextButton.icon(
                      key: const ValueKey('approval-open-conversation'),
                      onPressed: () {
                        Navigator.pop(context);
                        widget.onOpenConversation?.call();
                      },
                      icon: const Icon(AppIcons.chat, size: 18),
                      label: const Text('查看相关对话'),
                    ),
                  ),
                if (_run != null && _run!.run.errorLabel.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
                    child: Text('运行错误：${_run!.run.errorLabel}', style: TextStyle(color: colors.danger)),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

const _phoneWorkEndpoints = {'cancel-work', 'resume-work', 'abandon-work'};
const _handledBusinessActions = {
  'approve',
  'reject',
  'retry',
  'resume',
  'cancel',
  'abandon',
  'refresh',
  'refreshStatus',
  'refresh_status',
  'viewEvidence',
  'view_evidence',
  'openExternal',
  'open_external',
};

/// Maps an allowed business-task action to an existing phone-allowed endpoint.
/// Unknown or non-whitelisted endpoints are refused instead of called.
String? businessActionEndpoint(BusinessTask task, String action) {
  final explicit = task.allowedActions.endpointFor(action);
  if (explicit != null && explicit.isNotEmpty) {
    final endpoint = explicit.trim();
    return _phoneWorkEndpoints.contains(endpoint) ? endpoint : null;
  }
  return switch (action) {
    'cancel' => 'cancel-work',
    'retry' => 'resume-work',
    'resume' => 'resume-work',
    'abandon' => 'abandon-work',
    _ => null,
  };
}

class BusinessTaskSection extends StatelessWidget {
  const BusinessTaskSection({
    super.key,
    required this.work,
    required this.workItem,
    required this.task,
    required this.onRefresh,
    this.onExternalOpened,
  });

  final PengbaoWorkController work;
  final WorkItem workItem;
  final BusinessTask task;
  final Future<void> Function() onRefresh;
  final VoidCallback? onExternalOpened;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final cached = !work.host.ready;
    final hostCanAct = work.host.ready && !work.host.readOnly;
    final runtimeReview = task.runtimeReview;
    final dataReview = task.dataReview;
    final approval = task.approval;
    final refreshing = work.isBusy('detail:${workItem.id}');
    final acting = work.isBusy('work:${workItem.id}');

    Future<void> runAction(Future<WorkActionOutcome> Function() action) async {
      final outcome = await action();
      if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
      if (outcome.ok) await onRefresh();
    }

    Future<void> decideLocal(WorkApproval approval, {required bool allow}) async {
      final outcome = await work.decideApproval(approval, approve: allow);
      if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
      if (outcome.ok) await onRefresh();
    }

    final retryEndpoint = task.allowedActions.has('retry') || task.allowedActions.has('resume')
        ? businessActionEndpoint(task, task.allowedActions.has('retry') ? 'retry' : 'resume')
        : null;
    final cancelEndpoint = task.allowedActions.has('cancel') ? businessActionEndpoint(task, 'cancel') : null;
    final showRetry = retryEndpoint == 'resume-work' && hostCanAct;
    final showCancel = cancelEndpoint == 'cancel-work' && hostCanAct;
    final otherActions = task.allowedActions.names.where((name) => !_handledBusinessActions.contains(name)).toList();
    final localApproval = approval != null && !approval.isExternal ? approval : null;
    final hostApproval = localApproval == null ? null : work.hostApprovalFor(localApproval);
    final canApprove =
        localApproval != null && localApproval.pending && hostApproval != null && task.allowedActions.has('approve');
    final canReject =
        localApproval != null && localApproval.pending && hostApproval != null && task.allowedActions.has('reject');

    return Card(
      key: const ValueKey('business-task-card'),
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                WorkSourceChip(source: WorkSource.computer, cached: cached),
                const SizedBox(width: 6),
                Expanded(child: Text('业务任务 · ${task.statusLabel}', style: theme.textTheme.titleSmall)),
                IconButton(
                  key: const ValueKey('business-refresh'),
                  tooltip: '刷新业务任务状态',
                  onPressed: refreshing ? null : () => unawaited(onRefresh()),
                  icon: const Icon(AppIcons.refresh, size: 18),
                ),
              ],
            ),
            Text(
              [
                if (task.taskId.isNotEmpty) '任务 ${task.taskId}',
                if (task.runId.isNotEmpty) '运行 ${task.runId}',
              ].join(' · '),
              style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
            ),
            if (task.title?.isNotEmpty == true) Padding(padding: const EdgeInsets.only(top: 4), child: Text(task.title!, style: theme.textTheme.titleSmall)),
            if (task.message?.isNotEmpty == true) Padding(padding: const EdgeInsets.only(top: 3), child: Text(task.message!, style: theme.textTheme.bodySmall)),
            if (task.error?.isNotEmpty == true) Padding(padding: const EdgeInsets.only(top: 3), child: Text('异常：${task.error}', style: theme.textTheme.bodySmall?.copyWith(color: colors.danger))),
            if (runtimeReview != null) ...[
              const SizedBox(height: 6),
              RefundInspectionEvidence(review: runtimeReview),
            ],
            if (dataReview != null) ...[
              const SizedBox(height: 6),
              CloudDataRefundEvidenceView(evidence: dataReview),
            ],
            if (runtimeReview == null && dataReview == null && task.evidenceNote.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 6), child: Text('证据摘要：${task.evidenceNote}', style: theme.textTheme.bodySmall)),
            if (task.followUp case final followUp?)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    const Icon(AppIcons.history, size: 15),
                    const SizedBox(width: 5),
                    Expanded(child: Text('后续复查：${followUp.label}', key: const ValueKey('business-followup'), style: theme.textTheme.bodySmall)),
                  ],
                ),
              ),
            if (approval != null) ...[
              const Divider(height: 18),
              if (approval.isExternal)
                _externalApprovalBlock(context, approval, hostCanAct, refreshing)
              else
                _localApprovalBlock(context, approval, hostApproval, canApprove, canReject, busy: acting, onDecide: decideLocal),
            ],
            if (showRetry || showCancel || task.canRetry || task.active || task.awaitingApproval || task.allowedActions.names.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (showRetry)
                    OutlinedButton(
                      key: const ValueKey('business-retry'),
                      onPressed: acting ? null : () => unawaited(runAction(() => work.resumeWork(workItem))),
                      child: const Text('重试'),
                    ),
                  if (showCancel)
                    OutlinedButton(
                      key: const ValueKey('business-cancel'),
                      onPressed: acting ? null : () => unawaited(runAction(() => work.cancelWork(workItem))),
                      child: const Text('取消任务'),
                    ),
                ],
              ),
              if (task.canRetry && !showRetry)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    task.allowedActions.has('retry') || task.allowedActions.has('resume')
                        ? '重试需电脑在线且可写后由原有动作处理（已连接电脑）'
                        : '重试需在电脑端业务任务运行时处理（已连接电脑）',
                    key: const ValueKey('business-retry-note'),
                    style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                  ),
                ),
              if ((task.active || task.awaitingApproval) && !showCancel)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    task.allowedActions.has('cancel')
                        ? '取消需电脑在线且可写后由原有动作处理（已连接电脑）'
                        : '取消需在电脑端业务任务运行时处理（已连接电脑）',
                    key: const ValueKey('business-cancel-note'),
                    style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                  ),
                ),
              if (otherActions.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('其他操作需在电脑端处理（已连接电脑）', key: const ValueKey('business-other-actions'), style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _localApprovalBlock(
    BuildContext context,
    BusinessApproval approval,
    WorkApproval? hostApproval,
    bool canApprove,
    bool canReject, {
    required bool busy,
    required Future<void> Function(WorkApproval approval, {required bool allow}) onDecide,
  }) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('审批 · ${approval.statusLabel}', style: theme.textTheme.titleSmall),
        const SizedBox(height: 3),
        Text(approval.summary, style: theme.textTheme.bodySmall),
        if (approval.pageId?.isNotEmpty == true)
          Text('受限网页 ${approval.pageId}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
        if (approval.proposed['thresholdPp'] != null)
          Text('阈值 ±${approval.proposed['thresholdPp']}pp · 数据时间 ${approval.proposed['asOf'] ?? '未知'}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
        if (approval.pending) ...[
          const SizedBox(height: 8),
          if (canApprove || canReject)
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (canApprove)
                  FilledButton(
                    key: const ValueKey('business-approve'),
                    onPressed: busy || hostApproval == null ? null : () => unawaited(onDecide(hostApproval, allow: true)),
                    child: const Text('批准'),
                  ),
                if (canReject)
                  OutlinedButton(
                    key: const ValueKey('business-reject'),
                    onPressed: busy || hostApproval == null ? null : () => unawaited(onDecide(hostApproval, allow: false)),
                    child: const Text('拒绝'),
                  ),
              ],
            ),
          if (!canApprove && !canReject)
            Text(
              hostApproval == null
                  ? '审批需由电脑端校验真实审批人、目标与时效后确认（已连接电脑）'
                  : '当前仅可查看；审批请在待审批列表或电脑端处理（已连接电脑）',
              key: const ValueKey('business-approval-source'),
              style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
            ),
        ] else if (approval.reason?.isNotEmpty == true)
          Text('说明：${approval.reason}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
      ],
    );
  }

  Future<void> _openExternal(BuildContext context, BusinessApproval approval) async {
    final id = approval.approvalId;
    if (id == null || id.isEmpty) {
      showPengbaoBrief(context, '缺少数智审批编号，无法打开');
      return;
    }
    final uri = trustedReportApprovalUri(baseUrl: approval.url, approvalId: id, draftId: approval.draftId);
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Object {
      opened = false;
    }
    if (opened) onExternalOpened?.call();
    if (!context.mounted) return;
    if (!opened) showPengbaoBrief(context, '无法打开数智审批页面：$uri');
  }

  Widget _externalApprovalBlock(BuildContext context, BusinessApproval approval, bool hostCanAct, bool refreshing) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final id = approval.approvalId ?? approval.id;
    final uri = id != null && id.isNotEmpty ? trustedReportApprovalUri(baseUrl: approval.url, approvalId: id, draftId: approval.draftId) : null;
    final applyLabel = approval.applyStatusLabel;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '数智报告审批 · ${approval.statusLabel}${applyLabel.isEmpty ? '' : ' · $applyLabel'}',
          key: const ValueKey('business-external-status'),
          style: theme.textTheme.titleSmall,
        ),
        if (id != null && id.isNotEmpty)
          Text('审批 $id${approval.draftId == null ? '' : ' · 草稿 ${approval.draftId}'}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
        if (approval.appliedVersion != null)
          Text('已更新版本 ${approval.appliedVersion}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
        const SizedBox(height: 4),
        Text('外部报告审批须由本人打开可信的数智报告审批页核对并更新同一受限网页；App 与电脑端不会代批或后台更新。', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
        if (uri != null)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text('可信审批页：$uri', key: const ValueKey('business-external-url'), style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            if (uri != null)
              FilledButton(
                key: const ValueKey('business-external-open'),
                onPressed: () => unawaited(_openExternal(context, approval)),
                child: const Text('打开数智核对审批'),
              ),
            OutlinedButton(
              key: const ValueKey('business-external-refresh'),
              onPressed: refreshing ? null : () => unawaited(onRefresh()),
              child: const Text('刷新审批状态'),
            ),
          ],
        ),
      ],
    );
  }
}

Future<void> showWorkDetailSheet(BuildContext context, PengbaoWorkController work, WorkItem item) {
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (sheet) => _WorkDetailSheet(work: work, item: item),
  );
}

class _WorkDetailSheet extends StatefulWidget {
  const _WorkDetailSheet({required this.work, required this.item});
  final PengbaoWorkController work;
  final WorkItem item;
  @override
  State<_WorkDetailSheet> createState() => _WorkDetailSheetState();
}

class _WorkDetailSheetState extends State<_WorkDetailSheet> with WidgetsBindingObserver {
  WorkDetail? _detail;
  bool _loading = true;
  bool _externalLaunched = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _externalLaunched) {
      _externalLaunched = false;
      unawaited(_load(refresh: true));
    }
  }

  Future<void> _load({bool refresh = false}) async {
    final detail = refresh
        ? await widget.work.refreshWorkDetail(widget.item.id)
        : await widget.work.loadWorkDetail(widget.item.id);
    if (!mounted) return;
    setState(() {
      if (detail != null) _detail = detail;
      _loading = false;
    });
  }

  Future<void> _act(Future<WorkActionOutcome> Function() action) async {
    final outcome = await action();
    if (!mounted) return;
    if (outcome.message != null) showPengbaoBrief(context, outcome.message!);
    if (outcome.ok) unawaited(_load(refresh: true));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: ListenableBuilder(
          listenable: widget.work,
          builder: (context, _) {
            final detail = _detail;
            final work = detail?.work ?? widget.item;
            final task = detail?.businessTask ?? detail?.work.businessTask ?? widget.item.businessTask;
            final cached = !widget.work.host.ready;
            final busy = widget.work.isBusy('work:${work.id}');
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                SheetTitleBar(work.titleLabel),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          WorkSourceChip(source: work.source, cached: cached),
                          const SizedBox(width: 6),
                          Text('${work.assigneeLabel} · ${work.statusLabel}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                        ],
                      ),
                      if (work.summary?.isNotEmpty == true) ...[
                        const SizedBox(height: 8),
                        Text(work.summary!, style: theme.textTheme.bodyMedium),
                      ],
                      if (work.error?.isNotEmpty == true) ...[
                        const SizedBox(height: 6),
                        Text('异常：${work.error}', style: theme.textTheme.bodySmall?.copyWith(color: colors.danger)),
                      ],
                      const SizedBox(height: 4),
                      Text(
                        '更新 ${_formatTime(work.updatedAt ?? work.createdAt)}${work.finishedAt == null ? '' : ' · 完成 ${_formatTime(work.finishedAt)}'}',
                        style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                      ),
                    ],
                  ),
                ),
                if (task == null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (work.active && work.status != 'stopping')
                          OutlinedButton(
                            key: const ValueKey('work-cancel'),
                            onPressed: busy || !widget.work.host.ready ? null : () => unawaited(_act(() => widget.work.cancelWork(work))),
                            child: const Text('取消工作'),
                          ),
                        if (work.status == 'paused' || work.status == 'waiting')
                          FilledButton(
                            key: const ValueKey('work-resume'),
                            onPressed: busy || !widget.work.host.ready ? null : () => unawaited(_act(() => widget.work.resumeWork(work))),
                            child: const Text('继续'),
                          ),
                        if (work.status == 'waiting')
                          TextButton(
                            key: const ValueKey('work-abandon'),
                            onPressed: busy || !widget.work.host.ready ? null : () => unawaited(_act(() => widget.work.abandonWork(work))),
                            child: const Text('放弃等待'),
                          ),
                      ],
                    ),
                  ),
                if (task != null)
                  BusinessTaskSection(
                    work: widget.work,
                    workItem: work,
                    task: task,
                    onRefresh: () => _load(refresh: true),
                    onExternalOpened: () => _externalLaunched = true,
                  ),
                if (_loading)
                  const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
                if (!_loading && detail == null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
                    child: Text(
                      widget.work.problem ?? (cached ? '桌面离线，暂无该工作的缓存证据' : '暂无更多证据'),
                      style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary),
                    ),
                  ),
                if (detail != null) ...[
                  if (detail.calls.isNotEmpty) ...[
                    Padding(padding: const EdgeInsets.fromLTRB(20, 8, 20, 4), child: Text('协作进度', style: theme.textTheme.labelMedium)),
                    for (final call in detail.calls)
                      ListTile(
                        dense: true,
                        leading: const Icon(AppIcons.team, size: 18),
                        title: Text(call.summary),
                        subtitle: call.resultSummary?.isNotEmpty == true ? Text(call.resultSummary!) : null,
                      ),
                  ],
                  if (detail.waits.isNotEmpty) ...[
                    Padding(padding: const EdgeInsets.fromLTRB(20, 8, 20, 4), child: Text('等待事项', style: theme.textTheme.labelMedium)),
                    for (final wait in detail.waits)
                      ListTile(
                        dense: true,
                        leading: const Icon(AppIcons.queued, size: 18),
                        title: Text('${wait.kind ?? '等待'} · ${wait.status ?? ''}'),
                        subtitle: wait.targetWorkId == null ? null : Text('目标 ${wait.targetWorkId}'),
                      ),
                  ],
                  if (detail.inbox.isNotEmpty) ...[
                    Padding(padding: const EdgeInsets.fromLTRB(20, 8, 20, 4), child: Text('结果与消息', style: theme.textTheme.labelMedium)),
                    for (final row in detail.inbox)
                      ListTile(
                        dense: true,
                        leading: const Icon(AppIcons.article, size: 18),
                        title: Text(row.bodyPreview ?? row.kind ?? '记录'),
                        subtitle: Text([row.kind ?? '', row.status ?? '', _formatTime(row.createdAt)].where((v) => v.isNotEmpty).join(' · ')),
                      ),
                  ],
                  if (detail.calls.isEmpty && detail.waits.isEmpty && detail.inbox.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
                      child: Text(
                        work.kind == 'biztask' ? '本机业务任务的明细由电脑端运行时保存，手机端仅显示已同步摘要' : '暂无更多协作记录',
                        style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary),
                      ),
                    ),
                ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                  child: FeedbackRow(work: widget.work, targetId: 'work:${work.id}'),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

Future<void> showCloudTaskSheet(BuildContext context, PengbaoWorkController work, CloudTask task) {
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (sheet) => ListenableBuilder(
      listenable: work,
      builder: (context, _) {
        final current = work.cloudWork.taskById(task.id) ?? task;
        final runs = work.cloudWork.runsOf(task.id);
        final theme = Theme.of(context);
        final colors = DshColors.of(context);
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                SheetTitleBar(current.name.isEmpty ? '云端任务' : current.name),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const WorkSourceChip(source: WorkSource.cloud),
                          const SizedBox(width: 6),
                          Text('${current.scenarioLabel} · ${current.statusLabel}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text('${current.triggerLabel}：${current.triggerSummary}', style: theme.textTheme.bodySmall),
                      Text(current.nextRunLabel, style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
                      for (final line in current.policyLines)
                        Text(line, style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
                      if (current.description.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(current.description, style: theme.textTheme.bodySmall),
                      ],
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (current.canRun && current.active)
                        FilledButton(
                          key: const ValueKey('cloud-task-run'),
                          onPressed: work.isBusy('crun:${current.id}') ? null : () async {
                            final outcome = await work.runCloudTask(current);
                            if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
                          },
                          child: const Text('立即运行'),
                        ),
                      if (current.canManage && current.active)
                        OutlinedButton(
                          key: const ValueKey('cloud-task-pause'),
                          onPressed: () async {
                            final outcome = await work.setCloudTaskLifecycle(current, 'pause');
                            if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
                          },
                          child: const Text('暂停'),
                        ),
                      if (current.canManage && current.status == 'paused')
                        FilledButton(
                          key: const ValueKey('cloud-task-resume'),
                          onPressed: () async {
                            final outcome = await work.setCloudTaskLifecycle(current, 'resume');
                            if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
                          },
                          child: const Text('恢复'),
                        ),
                      if (current.canManage && current.status != 'archived')
                        TextButton(
                          key: const ValueKey('cloud-task-archive'),
                          onPressed: () async {
                            final outcome = await work.setCloudTaskLifecycle(current, 'archive');
                            if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
                          },
                          child: const Text('归档'),
                        ),
                    ],
                  ),
                ),
                Padding(padding: const EdgeInsets.fromLTRB(20, 6, 20, 4), child: Text('运行结果', style: theme.textTheme.labelMedium)),
                if (runs.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                    child: Text('暂无运行记录', style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
                  ),
                for (final run in runs) CloudRunTile(work: work, run: run),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// Evidence from a cloud task driving the `pengbao_data` refund inspection.
/// Shows trusted snapshot (business day / comparison / freshness), calibre
/// rates and percentage-point changes, anomalies with basis records and
/// non-causal verification guidance, and data-quality findings.
class CloudDataRefundEvidenceView extends StatelessWidget {
  const CloudDataRefundEvidenceView({super.key, required this.evidence});
  final CloudDataRefundEvidence evidence;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final danger = evidence.attention ? colors.danger : theme.colorScheme.primary;
    return Card(
      key: const ValueKey('data-refund-evidence'),
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(evidence.attention ? AppIcons.warning : AppIcons.done, size: 17, color: danger),
                const SizedBox(width: 6),
                Expanded(child: Text('经营退款巡检 · ${evidence.statusLabel}', style: theme.textTheme.titleSmall)),
              ],
            ),
            const SizedBox(height: 6),
            Text('可信快照：${evidence.snapshotLabel}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
            if (evidence.sourceLabel.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(evidence.sourceLabel, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
              ),
            const SizedBox(height: 6),
            Text(evidence.statusMessage, style: theme.textTheme.bodySmall),
            for (final calibre in evidence.calibres) ...[
              const Divider(height: 18),
              Row(
                children: [
                  Expanded(child: Text(calibre.label, style: theme.textTheme.titleSmall)),
                  Text(calibre.statusLabel, style: theme.textTheme.labelSmall?.copyWith(color: calibre.status == 'anomaly' ? colors.danger : colors.textTertiary)),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                '订单退款率 当前 ${calibre.orderRateLabel} · 上周同日 ${calibre.previousOrderLabel} · ${calibre.orderDeltaLabel}',
                style: theme.textTheme.bodySmall,
              ),
              Text(
                '退款金额占比 当前 ${calibre.amountRateLabel} · 上周同日 ${calibre.previousAmountLabel} · ${calibre.amountDeltaLabel}',
                style: theme.textTheme.bodySmall,
              ),
              Text(calibre.volumeLabel, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
            ],
            if (evidence.anomalies.isNotEmpty) ...[
              const Divider(height: 18),
              Text('异常与核对依据（${evidence.anomalies.length}）', style: theme.textTheme.labelMedium),
              for (final item in evidence.anomalies) ...[
                const SizedBox(height: 8),
                Text('${item.codeLabel} · ${item.calibreLabel}', style: theme.textTheme.titleSmall?.copyWith(color: colors.danger)),
                Text(item.rateSummary, style: theme.textTheme.bodySmall),
                if (item.thresholdLabel.isNotEmpty)
                  Text('${item.thresholdLabel}${item.numeratorOrders == null ? '' : ' · ${item.numeratorOrders} / ${item.denominatorOrders ?? '—'} 单'}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                if (item.sourceLabel.isNotEmpty)
                  Text('依据：${item.sourceLabel}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                Text(item.evidenceSummary, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                for (final suggestion in item.suggestions.take(4))
                  Padding(padding: const EdgeInsets.only(top: 2), child: Text('· $suggestion', style: theme.textTheme.labelSmall)),
                if (item.factorsToVerify.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text('待核实因素：${item.factorsToVerify.join('、')}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                  ),
                if (item.causalityNote?.isNotEmpty == true)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(item.causalityNote!, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                  ),
              ],
            ],
            if (evidence.findings.isNotEmpty) ...[
              const Divider(height: 18),
              Text('数据质量提示', style: theme.textTheme.labelMedium),
              for (final finding in evidence.findings) ...[
                const SizedBox(height: 6),
                Text('${finding.codeLabel}${finding.detail.isEmpty ? '' : ' · ${finding.detail}'}', style: theme.textTheme.bodySmall),
                for (final suggestion in finding.suggestions.take(3))
                  Padding(padding: const EdgeInsets.only(top: 2), child: Text('· $suggestion', style: theme.textTheme.labelSmall)),
                if (finding.causalityNote?.isNotEmpty == true)
                  Padding(padding: const EdgeInsets.only(top: 2), child: Text(finding.causalityNote!, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary))),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class ExternalApprovalCard extends StatelessWidget {
  const ExternalApprovalCard({super.key, required this.work, required this.run, required this.approval});
  final PengbaoWorkController work;
  final CloudRun run;
  final ExternalApproval approval;

  Future<void> _open(BuildContext context) async {
    if (approval.approvalId.isEmpty) {
      showPengbaoBrief(context, '未提供数智审批编号');
      return;
    }
    final target = trustedReportApprovalUri(
      baseUrl: approval.url,
      approvalId: approval.approvalId,
      draftId: approval.draftId,
    );
    var opened = false;
    try {
      opened = await launchUrl(target, mode: LaunchMode.externalApplication);
    } on Object {
      opened = false;
    }
    if (!context.mounted) return;
    if (!opened) showPengbaoBrief(context, '无法打开数智审批页面，请复制链接在浏览器打开');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final busy = work.isBusy('external:${run.id}');
    return Card(
      key: const ValueKey('external-approval-card'),
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const WorkSourceChip(source: WorkSource.cloud),
                const SizedBox(width: 6),
                Expanded(child: Text('数智报告审批 · ${approval.statusLabel}', style: theme.textTheme.titleSmall)),
              ],
            ),
            const SizedBox(height: 4),
            Text('${approval.summary}${approval.draftId == null ? '' : ' · 草稿 ${approval.draftId}'}', style: theme.textTheme.bodySmall),
            if (approval.appliedVersionId?.isNotEmpty == true)
              Text('更新版本 ${approval.appliedVersionId}${approval.previousVersionId == null ? '' : '（上一版本 ${approval.previousVersionId}）'}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
            if (approval.lastCheckedAt != null)
              Text('上次核对 ${_formatTime(approval.lastCheckedAt)}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
            const SizedBox(height: 4),
            Text('审批与更新受限网页须由本人在数智核对确认；云端只回读状态，不代批、不更新网页。', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (approval.approvalId.isNotEmpty)
                  FilledButton(
                    key: const ValueKey('external-approval-open'),
                    onPressed: () => unawaited(_open(context)),
                    child: const Text('打开数智核对审批'),
                  ),
                OutlinedButton(
                  key: const ValueKey('external-approval-refresh'),
                  onPressed: busy
                      ? null
                      : () async {
                          final outcome = await work.refreshExternalApproval(run);
                          if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
                        },
                  child: const Text('刷新审批状态'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class CloudRunTile extends StatelessWidget {
  const CloudRunTile({super.key, required this.work, required this.run});
  final PengbaoWorkController work;
  final CloudRun run;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final audit = run.refundAudit;
    final data = run.dataRefund;
    final external = run.externalApproval;
    final attention = run.waitingApproval || (external?.pending ?? false) || (data?.attention ?? false);
    return Card(
      key: ValueKey('cloud-run-${run.id}'),
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: ListTile(
        dense: true,
        leading: Icon(
          attention ? AppIcons.permissions : (run.errorDetail != null ? AppIcons.error : AppIcons.done),
          size: 19,
          color: attention ? theme.colorScheme.primary : colors.textTertiary,
        ),
        title: Text('${run.statusLabel} · ${run.triggerLabel}${run.taskName.isEmpty ? '' : ' · ${run.taskName}'}'),
        subtitle: Text(
          [
            if (data != null) '${data.statusLabel} · 业务日 ${data.businessDate ?? '—'} · 异常 ${data.anomalies.length}',
            if (audit != null) '扫描 ${audit.scanned} · 异常 ${audit.anomalyCount} · ${audit.severitySummary}',
            if (external != null) external.summary,
            if (run.errorLabel.isNotEmpty) run.errorLabel,
            _formatTime(run.createdAt),
          ].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: const Icon(AppIcons.disclosure, size: 15),
        onTap: () => showCloudRunSheet(context, work, run),
      ),
    );
  }
}

Future<void> showCloudRunSheet(BuildContext context, PengbaoWorkController work, CloudRun run) {
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (sheet) => _CloudRunSheet(work: work, run: run),
  );
}

class _CloudRunSheet extends StatefulWidget {
  const _CloudRunSheet({required this.work, required this.run});
  final PengbaoWorkController work;
  final CloudRun run;
  @override
  State<_CloudRunSheet> createState() => _CloudRunSheetState();
}

class _CloudRunSheetState extends State<_CloudRunSheet> {
  CloudRunDetail? _detail;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final detail = await widget.work.loadCloudRunDetail(widget.run.id);
    if (!mounted) return;
    setState(() {
      _detail = detail;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: ListenableBuilder(
          listenable: widget.work,
          builder: (context, _) {
            final live = widget.work.cloudWork.runs.where((item) => item.id == widget.run.id).firstOrNull;
            final run = live ?? _detail?.run ?? widget.run;
            final audit = run.refundAudit;
            final data = run.dataRefund;
            final external = run.externalApproval;
            final approvals = _detail?.approvals ?? const <CloudApproval>[];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                SheetTitleBar('${run.taskName.isEmpty ? '云端运行' : run.taskName} · ${run.statusLabel}'),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const WorkSourceChip(source: WorkSource.cloud),
                          const SizedBox(width: 6),
                          Text('${run.triggerLabel} · ${_formatTime(run.createdAt)} · 尝试 ${run.attempt}/${run.maxAttempts}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                        ],
                      ),
                      if (run.errorLabel.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text('错误：${run.errorLabel}', style: theme.textTheme.bodySmall?.copyWith(color: colors.danger)),
                      ],
                    ],
                  ),
                ),
                if (_loading) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
                if (data != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: CloudDataRefundEvidenceView(evidence: data),
                  ),
                if (external != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: ExternalApprovalCard(work: widget.work, run: run, approval: external),
                  ),
                if (audit != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: CloudRefundEvidence(
                      audit: audit,
                      targetPageId: _detail?.approvals.firstOrNull?.webpageId,
                      expectedRevision: _detail?.approvals.firstOrNull?.payload['expectedRevision']?.toString(),
                    ),
                  ),
                if (data == null && audit == null && run.output['report'] is Map && workStringFromMap(run.output['report'], 'markdown').isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: MarkdownBody(text: workStringFromMap(run.output['report'], 'markdown')),
                      ),
                    ),
                  ),
                for (final approval in approvals) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${approval.title} · ${approval.statusLabel}', style: theme.textTheme.titleSmall),
                            const SizedBox(height: 4),
                            Text(approval.summary, style: theme.textTheme.bodySmall),
                            const SizedBox(height: 8),
                            ApprovalActions(work: widget.work, detail: true, approval: WorkApproval.fromCloud({
                              ...approval.toJson(),
                              'taskName': run.taskName,
                            })),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
                if (run.running)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: OutlinedButton(
                      key: const ValueKey('cloud-run-cancel'),
                      onPressed: widget.work.isBusy('cancelrun:${run.id}')
                          ? null
                          : () async {
                              final outcome = await widget.work.cancelCloudRun(run);
                              if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
                              unawaited(_load());
                            },
                      child: const Text('取消运行'),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                  child: FeedbackRow(work: widget.work, targetId: 'cloudrun:${run.id}', cloudResourceType: 'run', cloudResourceId: run.id),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

String workStringFromMap(Object? value, String key) {
  if (value is Map) {
    final item = value[key];
    if (item is String) return item;
  }
  return '';
}

/// Cloud task workspace: lazy capability-probed section shared by the task
/// drawer and the work center. Loads only when asked so offline/old servers
/// never produce phantom requests or fake data.
class CloudWorkSection extends StatelessWidget {
  const CloudWorkSection({super.key, required this.work, this.compact = false});
  final PengbaoWorkController work;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return ListenableBuilder(
      listenable: work,
      builder: (context, _) {
        final snapshot = work.cloudWork;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 4),
              child: Row(
                children: [
                  Text('云端任务', style: theme.textTheme.titleSmall),
                  const SizedBox(width: 6),
                  WorkSourceChip(source: WorkSource.cloud, cached: work.cloudFromCache),
                  const Spacer(),
                  if (work.cloudLoaded)
                    IconButton(
                      key: const ValueKey('cloud-refresh'),
                      tooltip: '刷新云端任务',
                      onPressed: work.cloudLoading ? null : () => unawaited(work.loadCloudWork()),
                      icon: const Icon(AppIcons.refresh, size: 18),
                    ),
                  if (!compact && !work.cloudLoaded)
                    TextButton(
                      key: const ValueKey('cloud-load'),
                      onPressed: work.cloudLoading ? null : () => unawaited(work.loadCloudWork()),
                      child: const Text('加载'),
                    ),
                ],
              ),
            ),
            if (!work.cloudLoaded && !work.cloudLoading)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                child: Text(
                  work.cloudProblem ?? '按需加载云端定时/事件任务、审批与通知',
                  style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                ),
              ),
            if (work.cloudLoading)
              const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
            if (work.cloudLoaded) ...[
              if (work.cloudProblem != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                  child: Text(work.cloudProblem!, style: theme.textTheme.labelSmall?.copyWith(color: colors.danger)),
                ),
              if (snapshot.installs.isNotEmpty) ...[
                Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 2), child: Text('Bot 副本', style: theme.textTheme.labelMedium)),
                for (final install in snapshot.installs)
                  ListTile(
                    key: ValueKey('cloud-install-${install.id}'),
                    dense: true,
                    leading: Icon(install.teamShared ? AppIcons.team : AppIcons.bot, size: 18),
                    title: Text(install.displayName),
                    subtitle: Text('${install.kindLabel} · v${install.sourceVersion.isEmpty ? '—' : install.sourceVersion}${install.teamShared && install.maintainerName.isNotEmpty ? ' · 维护人 ${install.maintainerName}' : ''}'),
                  ),
              ],
              if (snapshot.tasks.isNotEmpty) ...[
                Padding(padding: const EdgeInsets.fromLTRB(16, 6, 16, 2), child: Text('任务（${snapshot.tasks.length}）', style: theme.textTheme.labelMedium)),
                for (final task in snapshot.tasks)
                  Card(
                    key: ValueKey('cloud-task-${task.id}'),
                    margin: const EdgeInsets.fromLTRB(16, 3, 16, 3),
                    child: ListTile(
                      dense: true,
                      title: Text(task.name.isEmpty ? task.scenarioLabel : task.name),
                      subtitle: Text(
                        '${task.triggerLabel} · ${task.statusLabel} · ${task.policySummary}${task.nextRunAt == null ? '' : ' · ${task.nextRunLabel}'}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(AppIcons.disclosure, size: 15),
                      onTap: () => showCloudTaskSheet(context, work, task),
                    ),
                  ),
              ],
              if (snapshot.runs.isNotEmpty) ...[
                Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 2), child: Text('运行与结果', style: theme.textTheme.labelMedium)),
                for (final run in snapshot.runs.take(12)) CloudRunTile(work: work, run: run),
              ],
              if (snapshot.notifications.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 8, 2),
                  child: Row(
                    children: [
                      Text('通知${snapshot.unreadCount > 0 ? '（未读 ${snapshot.unreadCount}）' : ''}', style: theme.textTheme.labelMedium),
                      const Spacer(),
                      if (snapshot.unreadCount > 0)
                        TextButton(
                          key: const ValueKey('cloud-notify-read-all'),
                          onPressed: () async {
                            final outcome = await work.markCloudNotificationsRead();
                            if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
                          },
                          child: const Text('全部已读'),
                        ),
                    ],
                  ),
                ),
                for (final item in snapshot.notifications.take(15))
                  ListTile(
                    key: ValueKey('cloud-notice-${item.id}'),
                    dense: true,
                    leading: Icon(item.unread ? AppIcons.notificationsOn : AppIcons.notifications, size: 18),
                    title: Text('${item.kindLabel} · ${item.title}', maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text([if (item.body.isNotEmpty) item.body, _formatTime(item.createdAt)].where((v) => v.isNotEmpty).join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
                    onTap: item.unread
                        ? () async {
                            final outcome = await work.markCloudNotificationsRead(id: item.id);
                            if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
                          }
                        : null,
                  ),
              ],
              if (snapshot.limitation.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(snapshot.limitation, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                )
              else if (!snapshot.hasAny)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text('云端暂无任务、审批或通知', style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
                ),
            ],
          ],
        );
      },
    );
  }
}

class WorkDispatchesSection extends StatelessWidget {
  const WorkDispatchesSection({super.key, required this.work});
  final PengbaoWorkController work;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return ListenableBuilder(
      listenable: work,
      builder: (context, _) {
        final items = work.dispatches;
        if (items.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 4), child: Text('派工记录', style: theme.textTheme.titleSmall)),
            for (final item in items)
              Card(
                key: ValueKey('dispatch-row-${item.id}'),
                margin: const EdgeInsets.fromLTRB(12, 3, 12, 3),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(child: Text(item.targetName, style: theme.textTheme.titleSmall)),
                          WorkSourceChip(source: item.source, cached: !work.host.ready && item.source == WorkSource.computer),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(item.text, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                      const SizedBox(height: 3),
                      Text(
                        [item.statusLabel, item.error ?? item.note ?? '', _formatTime(item.updatedAt)].where((v) => v.isNotEmpty).join(' · '),
                        style: theme.textTheme.labelSmall?.copyWith(color: item.status == WorkDispatchStatus.failed ? colors.danger : colors.textTertiary),
                      ),
                      if (item.waiting && work.host.ready)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: FilledButton(
                            key: ValueKey('dispatch-send-${item.id}'),
                            onPressed: work.isBusy('dispatch:${item.id}') ? null : () async {
                              final outcome = await work.sendWaiting(item);
                              if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
                            },
                            child: const Text('发送到电脑'),
                          ),
                        ),
                      if (item.waiting || item.status == WorkDispatchStatus.failed)
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: TextButton(
                            key: ValueKey('dispatch-remove-${item.id}'),
                            onPressed: () => work.removeDispatch(item.id),
                            child: const Text('移除'),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class WorkApprovalsSection extends StatelessWidget {
  const WorkApprovalsSection({super.key, required this.work, this.onOpenConversation, this.embedded = false});
  final PengbaoWorkController work;
  final void Function(WorkApproval approval)? onOpenConversation;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: work,
      builder: (context, _) {
        final items = work.pendingApprovals;
        if (items.isEmpty) return const SizedBox.shrink();
        final children = <Widget>[
          if (!embedded)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Text('待审批（${items.length}）', style: theme.textTheme.titleSmall),
            ),
          for (final item in items)
            Card(
              key: ValueKey('approval-row-${item.id}'),
              margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    InkWell(
                      onTap: () => showApprovalDetailSheet(
                        context,
                        work,
                        item,
                        onOpenConversation: onOpenConversation == null ? null : () => onOpenConversation!(item),
                      ),
                      child: Row(
                        children: [
                          Expanded(child: Text(item.title, style: theme.textTheme.titleSmall)),
                          WorkSourceChip(source: item.source, cached: item.source == WorkSource.computer && !work.host.ready),
                        ],
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(item.summary, style: theme.textTheme.bodySmall),
                    if (item.kind == WorkApprovalKind.bizTask || item.kind == WorkApprovalKind.cloudTask)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: TextButton(
                          key: ValueKey('approval-evidence-${item.id}'),
                          onPressed: () => showApprovalDetailSheet(
                            context,
                            work,
                            item,
                            onOpenConversation: onOpenConversation == null ? null : () => onOpenConversation!(item),
                          ),
                          child: const Text('查看证据并核对'),
                        ),
                      ),
                    const SizedBox(height: 6),
                    ApprovalActions(work: work, approval: item),
                  ],
                ),
              ),
            ),
        ];
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
      },
    );
  }
}

class WorkItemsSection extends StatelessWidget {
  const WorkItemsSection({super.key, required this.work});
  final PengbaoWorkController work;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return ListenableBuilder(
      listenable: work,
      builder: (context, _) {
        final items = work.works.works;
        if (items.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Row(
                children: [
                  Text('协作工作（${items.length}）', style: theme.textTheme.titleSmall),
                  const SizedBox(width: 6),
                  WorkSourceChip(source: WorkSource.computer, cached: work.worksFromCache),
                ],
              ),
            ),
            for (final item in items.take(20))
              Builder(
                builder: (context) {
                  final task = item.businessTask;
                  final statusLabel = task?.statusLabel ?? item.statusLabel;
                  final pendingApproval = task?.approval?.pending == true;
                  final subtitle = [
                    item.assigneeLabel,
                    if (task != null) '业务任务 · ${task.statusLabel}' else item.statusLabel,
                    if (pendingApproval) (task!.approval!.isExternal ? '数智审批待处理' : '待审批'),
                    item.summary ?? '',
                    if (task == null) item.error ?? '',
                  ].where((v) => v.isNotEmpty).join(' · ');
                  final attention = item.active || (task?.active ?? false) || pendingApproval;
                  return Card(
                    key: ValueKey('work-row-${item.id}'),
                    margin: const EdgeInsets.fromLTRB(12, 3, 12, 3),
                    child: ListTile(
                      dense: true,
                      title: Text(item.titleLabel, maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
                      trailing: Text(statusLabel, style: theme.textTheme.labelSmall?.copyWith(color: attention ? theme.colorScheme.primary : colors.textTertiary)),
                      onTap: () => showWorkDetailSheet(context, work, item),
                    ),
                  );
                },
              ),
          ],
        );
      },
    );
  }
}

class WorkNoticesSection extends StatelessWidget {
  const WorkNoticesSection({super.key, required this.work});
  final PengbaoWorkController work;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: work,
      builder: (context, _) {
        final items = work.notices;
        if (items.isEmpty || !work.noticesAvailable) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Row(
                children: [
                  Text('桌面通知', style: theme.textTheme.titleSmall),
                  const SizedBox(width: 6),
                  WorkSourceChip(source: WorkSource.computer, cached: !work.host.ready),
                ],
              ),
            ),
            for (final item in items.reversed.take(10))
              ListTile(
                key: ValueKey('notice-row-${item.seq}'),
                dense: true,
                leading: Icon(item.attention ? AppIcons.notificationsOn : AppIcons.notifications, size: 18),
                title: Text('${item.kindLabel} · ${item.titleLabel}', maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text([if (item.text.isNotEmpty) item.text, _formatTime(item.time)].where((v) => v.isNotEmpty).join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
          ],
        );
      },
    );
  }
}

class WorkSchedulesSection extends StatelessWidget {
  const WorkSchedulesSection({super.key, required this.work});
  final PengbaoWorkController work;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return ListenableBuilder(
      listenable: work,
      builder: (context, _) {
        final schedules = work.schedules;
        if (!work.schedulesAvailable || (!schedules.available && schedules.tasks.isEmpty)) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Row(
                children: [
                  Text('电脑定时任务', style: theme.textTheme.titleSmall),
                  const SizedBox(width: 6),
                  WorkSourceChip(source: WorkSource.computer, cached: !work.host.ready),
                ],
              ),
            ),
            if (schedules.tasks.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
                child: Text(
                  schedules.available ? '暂无定时任务' : '电脑端定时服务不可用${schedules.reason == null ? '' : '（${schedules.reason}）'}',
                  style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                ),
              ),
            for (final task in schedules.tasks.take(10))
              ListTile(
                key: ValueKey('schedule-row-${task.id}'),
                dense: true,
                leading: const Icon(AppIcons.history, size: 18),
                title: Text(task.title.isEmpty ? '定时任务' : task.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text('${task.stateLabel} · 下次 ${_formatTime(task.scheduledAt)}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
              ),
          ],
        );
      },
    );
  }
}

class RoomTodosSection extends StatelessWidget {
  const RoomTodosSection({super.key, required this.work});
  final PengbaoWorkController work;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: work,
      builder: (context, _) {
        final roomId = work.host.activeRoomId;
        if (roomId == null) return const SizedBox.shrink();
        final todos = work.roomTodos(roomId);
        if (todos.isEmpty) return const SizedBox.shrink();
        final canEdit = work.host.ready && !work.host.readOnly;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 4),
              child: Row(
                children: [
                  Text('群聊待办', style: theme.textTheme.titleSmall),
                  const SizedBox(width: 6),
                  const WorkSourceChip(source: WorkSource.computer),
                  const Spacer(),
                  if (canEdit && todos.any((item) => item.done))
                    TextButton(
                      key: const ValueKey('room-todos-clear'),
                      onPressed: () async {
                        final outcome = await work.clearDoneRoomTodos(roomId);
                        if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
                      },
                      child: const Text('清除已完成'),
                    ),
                ],
              ),
            ),
            for (final todo in todos)
              ListTile(
                key: ValueKey('room-todo-${todo.id}'),
                dense: true,
                leading: IconButton(
                  tooltip: todo.done ? '恢复待办' : '完成待办',
                  onPressed: canEdit
                      ? () async {
                          final outcome = await work.setRoomTodo(roomId, todo.id, done: !todo.done);
                          if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
                        }
                      : null,
                  icon: Icon(todo.done ? AppIcons.checkboxOn : AppIcons.checkboxOff, size: 19),
                ),
                title: Text(todo.text, style: todo.done ? TextStyle(decoration: TextDecoration.lineThrough, color: DshColors.of(context).textTertiary) : null),
                trailing: canEdit
                    ? IconButton(
                        tooltip: '移除待办',
                        onPressed: () async {
                          final outcome = await work.removeRoomTodo(roomId, todo.id);
                          if (context.mounted && outcome.message != null) showPengbaoBrief(context, outcome.message!);
                        },
                        icon: const Icon(AppIcons.close, size: 17),
                      )
                    : null,
              ),
          ],
        );
      },
    );
  }
}

class HostTasksSection extends StatelessWidget {
  const HostTasksSection({super.key, required this.work});
  final PengbaoWorkController work;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return ListenableBuilder(
      listenable: work,
      builder: (context, _) {
        final tasks = work.host.tasks;
        if (tasks.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Row(
                children: [
                  Text('桌面任务（${tasks.length}）', style: theme.textTheme.titleSmall),
                  const SizedBox(width: 6),
                  WorkSourceChip(source: WorkSource.computer, cached: !work.host.ready),
                ],
              ),
            ),
            for (final task in tasks)
              Card(
                key: ValueKey('task-row-${task.id}'),
                margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: ListTile(
                  dense: true,
                  title: Text(task.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    [
                      if (task.botName.isNotEmpty) task.botName,
                      task.statusLabel,
                      if (task.summary?.isNotEmpty == true) task.summary!,
                      if (task.error?.isNotEmpty == true) task.error!,
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: (task.running ? theme.colorScheme.primary : colors.textTertiary).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      task.statusLabel,
                      style: theme.textTheme.labelSmall?.copyWith(color: task.running ? theme.colorScheme.primary : colors.textTertiary),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class WorkTodosSection extends StatelessWidget {
  const WorkTodosSection({super.key, required this.work});
  final PengbaoWorkController work;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: work,
      builder: (context, _) {
        final items = work.todos;
        if (items.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 4), child: Text('待办（${items.length}）', style: theme.textTheme.titleSmall)),
            for (final item in items.take(12))
              ListTile(
                key: ValueKey('todo-row-${item.id}'),
                dense: true,
                leading: const Icon(AppIcons.todo, size: 18),
                title: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text('${item.source.label} · ${item.subtitle}', maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
          ],
        );
      },
    );
  }
}

class PengbaoWorkTasksPanel extends StatelessWidget {
  const PengbaoWorkTasksPanel({
    super.key,
    required this.work,
    required this.activeTitle,
    required this.onClose,
    this.onOpenConversation,
  });

  final PengbaoWorkController work;
  final String activeTitle;
  final VoidCallback onClose;
  final void Function(WorkApproval approval)? onOpenConversation;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return ListenableBuilder(
      listenable: work,
      builder: (context, _) {
        final host = work.host;
        final ready = host.ready;
        final hasDesktopData =
            work.approvals.isNotEmpty ||
            work.works.works.isNotEmpty ||
            host.tasks.isNotEmpty ||
            work.notices.isNotEmpty ||
            work.schedules.tasks.isNotEmpty ||
            work.dispatches.isNotEmpty ||
            work.todos.isNotEmpty;
        final explanation = ready
            ? '桌面 Host 当前没有进行中的任务。'
            : host.hasCachedData
            ? '桌面离线，暂无缓存任务；连接桌面 Host 后显示真实任务。'
            : '桌面离线且无缓存，连接桌面 Host 后显示真实任务。';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
              child: Row(
                children: [
                  Text('任务', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                  if (work.pendingCount > 0) ...[
                    const SizedBox(width: 8),
                    Container(
                      key: const ValueKey('tasks-pending-count'),
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(color: theme.colorScheme.primary.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(10)),
                      child: Text('待处理 ${work.pendingCount}', style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.primary)),
                    ),
                  ],
                  const Spacer(),
                  TextButton(onPressed: onClose, child: const Text('关闭')),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Text(
                '$activeTitle · ${ready ? '桌面 Host 在线' : '桌面离线'}',
                style: theme.textTheme.labelMedium?.copyWith(color: colors.textTertiary),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 16),
                children: [
                  if (!hasDesktopData && !work.cloudLoaded)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(28, 20, 28, 12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(AppIcons.todo, size: 38, color: colors.textTertiary),
                            const SizedBox(height: 12),
                            Text('暂无任务', style: theme.textTheme.titleMedium),
                            const SizedBox(height: 6),
                            Text(
                              explanation,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary, height: 1.5),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (work.problem != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                      child: Text(work.problem!, style: theme.textTheme.labelSmall?.copyWith(color: colors.danger)),
                    ),
                  WorkApprovalsSection(work: work, onOpenConversation: onOpenConversation),
                  WorkTodosSection(work: work),
                  WorkItemsSection(work: work),
                  RoomTodosSection(work: work),
                  WorkDispatchesSection(work: work),
                  HostTasksSection(work: work),
                  WorkSchedulesSection(work: work),
                  WorkNoticesSection(work: work),
                  CloudWorkSection(work: work),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Unified work/approval center opened from the chat card chip.
Future<void> showPengbaoWorkCenter(
  BuildContext context,
  PengbaoWorkController work, {
  void Function(WorkApproval approval)? onOpenConversation,
}) {
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.82,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetTitleBar('待办与审批'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 24),
                children: [
                  WorkApprovalsSection(work: work, onOpenConversation: onOpenConversation),
                  WorkTodosSection(work: work),
                  WorkItemsSection(work: work),
                  RoomTodosSection(work: work),
                  WorkDispatchesSection(work: work),
                  HostTasksSection(work: work),
                  WorkSchedulesSection(work: work),
                  WorkNoticesSection(work: work),
                  CloudWorkSection(work: work),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

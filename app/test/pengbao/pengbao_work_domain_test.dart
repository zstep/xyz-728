// Pure tests for the mobile work-team domain: work/task/approval parsing,
// refund evidence, scoped knowledge permissions, creation drafts, publish-safe
// package building and cloud task snapshot serialization.

import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:dsh_app/pengbao/pengbao_bot_package.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/pengbao/pengbao_work.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('work models', () {
    test('parses collaboration works, calls, waits and detail from the desktop contract', () {
      final works = WorkWorks.fromJson({
        'works': [
          {
            'id': 'w1',
            'ref': 'W1',
            'botId': 'b1',
            'botName': '经营分析',
            'kind': 'delegated',
            'status': 'running',
            'roomId': 'r1',
            'roomName': '经营群',
            'title': '核对退款异常',
            'summary': '等待数据快照',
            'createdAt': 1798800000000,
            'updatedAt': 1798800060000,
          },
          {
            'id': 'w2',
            'status': 'done',
            'title': '整理周报',
            'finishedAt': 1798700000000,
          },
        ],
        'calls': [
          {'id': 'c1', 'callerName': '主理鹏宝', 'calleeName': '经营分析', 'status': 'delivered', 'resultSummary': '已收到'},
        ],
        'waits': [
          {'id': 'wait1', 'workId': 'w1', 'kind': 'approval', 'status': 'open', 'targetWorkId': 'w2'},
        ],
      });
      expect(works.works, hasLength(2));
      expect(works.active.map((item) => item.id), ['w1']);
      expect(works.works.first.assigneeLabel, '经营群');
      expect(works.works.first.statusLabel, '进行中');
      expect(works.works.last.statusLabel, '已完成');
      expect(works.works.first.source, WorkSource.computer);
      expect(works.calls.single.summary, '主理鹏宝 → 经营分析 · delivered');
      expect(works.waits.single.kind, 'approval');

      final detail = WorkDetail.fromJson({
        'work': {'id': 'w1', 'status': 'needs_verification', 'title': '核对退款异常'},
        'calls': [
          {'id': 'c1', 'callerName': '主理鹏宝', 'calleeName': '经营分析', 'status': 'settled'},
        ],
        'waits': [],
        'inbox': [
          {'seq': 3, 'kind': 'report', 'status': 'sent', 'bodyPreview': '退款异常已汇总', 'createdAt': 1798800100000},
        ],
      });
      expect(detail.work.needsVerification, isTrue);
      expect(detail.work.statusLabel, '待验收');
      expect(detail.calls.single.summary, '主理鹏宝 → 经营分析 · settled');
      expect(detail.inbox.single.bodyPreview, '退款异常已汇总');
    });

    test('parses refund inspection evidence without inventing causes', () {
      final review = RefundInspectionReview.fromResult({
        'status': 'anomaly',
        'anomaly': true,
        'quiet': false,
        'thresholdPp': 2,
        'asOf': '2027-01-01T08:00:00Z',
        'stale': false,
        'message': '退款巡检异常（阈值 ±2pp）：发货前退款率 5%（上周同日 3%，+2pp）。',
        'stages': {
          'beforeShipment': {
            'label': '发货前',
            'currentRatePct': 5,
            'lastWeekRatePct': 3,
            'deltaPp': 2,
            'anomaly': true,
            'direction': 'up',
            'status': 'ok',
          },
          'afterShipment': {
            'label': '发货后',
            'currentRatePct': 3,
            'lastWeekRatePct': 3,
            'deltaPp': 0,
            'anomaly': false,
            'status': 'ok',
          },
        },
        'totals': {'paidOrders': 1000},
        'rows': 1,
        'dataDefinitions': [
          {'key': 'refund_rate_before_shipment', 'label': '发货前退款率', 'formula': 'beforeShipmentRefunds / paidOrders * 100', 'unit': '%'},
        ],
        'attribution': {'status': 'unknown', 'note': '数据口径未提供变动原因，不推测；请人工核查。'},
      });
      expect(review.statusLabel, '异常');
      expect(review.hasEvidence, isTrue);
      expect(review.thresholdLabel, '阈值 ±2pp · 对比上周同日');
      expect(review.snapshotLabel, contains('可信快照'));
      expect(review.stages['beforeShipment']!.rateLabel, '5%');
      expect(review.stages['beforeShipment']!.lastWeekLabel, '3%');
      expect(review.stages['beforeShipment']!.deltaLabel, '+2pp');
      expect(review.stages['beforeShipment']!.anomaly, isTrue);
      expect(review.attribution.provided, isFalse);
      expect(review.attributionLabel, contains('不推测'));
      expect(review.dataDefinitions.single.formula, contains('paidOrders'));

      final stale = RefundInspectionReview.fromResult({
        'status': 'stale',
        'stale': true,
        'asOf': '2026-12-30T08:00:00Z',
        'attribution': {
          'status': 'provided',
          'items': [
            {'stage': '发货前', 'text': '数据口径记录：支付回调延迟'},
          ],
        },
      });
      expect(stale.statusLabel, '数据已过期');
      expect(stale.snapshotLabel, contains('已过期'));
      expect(stale.attribution.provided, isTrue);
      expect(stale.attributionLabel, '发货前：数据口径记录：支付回调延迟');
    });

    test('parses biz-task runs, approvals, follow-up and cloud approvals', () {
      final status = WorkBizStatus.fromJson({
        'capabilities': {'localOnly': true, 'approvalRequiredForWrites': true, 'offlineBehavior': 'host-only'},
        'runs': [
          {
            'id': 'run1',
            'taskId': 'refund-inspection',
            'taskTitle': '退款巡检',
            'trigger': 'manual',
            'status': 'awaiting_approval',
            'attempt': 1,
            'result': {
              'status': 'anomaly',
              'stages': {
                'afterShipment': {'label': '发货后', 'currentRatePct': 4, 'lastWeekRatePct': 2, 'deltaPp': 2, 'anomaly': true},
              },
              'message': '发货后退款率上涨',
            },
            'action': {'type': 'webpage.update', 'status': 'pending_approval', 'pageId': 'page-ops', 'approvalId': 'apr1'},
            'approvalId': 'apr1',
            'followUp': {'scheduledFor': 1798886400000, 'done': false},
          },
        ],
        'approvals': [
          {
            'id': 'apr1',
            'taskId': 'refund-inspection',
            'taskTitle': '退款巡检',
            'runId': 'run1',
            'action': 'webpage.update',
            'pageId': 'page-ops',
            'status': 'pending',
            'proposed': {'title': '退款巡检结果', 'summary': '异常', 'asOf': '2027-01-01T08:00:00Z', 'thresholdPp': 2},
          },
        ],
      });
      expect(status.approvalRequiredForWrites, isTrue);
      expect(status.runs.single.refund!.stages['afterShipment']!.deltaLabel, '+2pp');
      expect(status.runs.single.followUpDue, isTrue);
      expect(status.runs.single.actionLabel, '等待审批后更新网页');
      final approval = status.approvals.single;
      expect(approval.refund, isNotNull);
      expect(approval.refund!.hasEvidence, isTrue);
      expect(approval.kind, WorkApprovalKind.bizTask);
      expect(approval.source, WorkSource.computer);
      expect(approval.pageId, 'page-ops');
      expect(approval.pending, isTrue);
      expect(status.pendingApprovals, hasLength(1));
      expect(status.activeRuns, hasLength(1));

      final cloud = WorkApproval.fromCloud({
        'id': 'ca1',
        'runId': 'cr1',
        'taskId': 'ct1',
        'taskName': '退款异常巡检',
        'actionType': 'update_webpage',
        'target': {'webpageId': 'page-9', 'title': '运营看板'},
        'payload': {'title': '巡检报告', 'summary': {'scanned': 12, 'anomalyCount': 2}},
        'status': 'pending',
        'canDecide': true,
      });
      expect(cloud.kind, WorkApprovalKind.cloudTask);
      expect(cloud.source, WorkSource.cloud);
      expect(cloud.title, '退款异常巡检');
      expect(cloud.pageId, 'page-9');
      expect(cloud.summary, '扫描 12 条 · 异常 2 条');
      expect(cloud.canDecide, isTrue);

      final permission = WorkApproval.fromDsBot(
        const DsBotApproval(id: 'a1', sessionId: 's1', botId: 'b1', tool: 'bash', reason: '运行测试命令', answerable: true),
        botName: '总管',
      );
      expect(permission.kind, WorkApprovalKind.permission);
      expect(permission.summary, '运行测试命令');
      expect(permission.canDecide, isTrue);
    });

    test('classifies stale, permission, offline and computer-only failures', () {
      final stale = workFailureOf(const DshRemoteException('bot/stale', 'This approval has already been decided'));
      expect(stale.status, 409);
      expect(stale.message, contains('已刷新'));
      final fenced = workFailureOf(const DshRemoteException('bot/refused', 'This action is available in the window on the computer'));
      expect(fenced.status, 403);
      expect(fenced.message, contains('电脑端'));
      expect(isUnavailableEndpoint(const DshRemoteException('bot/refused', 'available on the computer')), isTrue);
      expect(isUnavailableEndpoint(const DshRemoteException('METHOD_NOT_ALLOWED', 'old')), isTrue);
      expect(isUnavailableEndpoint(const DshRemoteException('bot/not-found', 'missing')), isTrue);
      expect(isUnavailableEndpoint(const DshRemoteException('bot/refused', 'You are not a member of that team')), isFalse);
      final lost = workFailureOf(const DshCarrierLostException('gone'));
      expect(lost.message, contains('重连'));
      final forbidden = workFailureOf(const DshHttpException(403, 'nope'));
      expect(forbidden.status, 403);
    });

    test('scoped knowledge honors owner, team membership and admin permissions', () {
      const identity = RuntimeIdentity(
        id: 'u1',
        name: '甲',
        teams: [(id: 't1', name: '一队')],
      );
      final view = ScopedKnowledgeView.fromJson({
        'identity': {'id': 'u1', 'name': '甲', 'teams': [{'id': 't1', 'name': '一队'}], 'isAdmin': false},
        'items': [
          {'id': 'k1', 'scope': 'personal', 'kind': 'note', 'title': '我的口径', 'ref': '内容', 'ownerId': 'u1'},
          {'id': 'k2', 'scope': 'personal', 'kind': 'note', 'title': '别人的', 'ref': '内容', 'ownerId': 'u2'},
          {'id': 'k3', 'scope': 'team', 'kind': 'url', 'title': '团队规范', 'ref': 'https://example.com/spec', 'teamId': 't1', 'ownerId': 'u2'},
          {'id': 'k4', 'scope': 'team', 'kind': 'url', 'title': '其他团队', 'ref': 'https://example.com/other', 'teamId': 't2', 'ownerId': 'u2'},
          {'id': 'k5', 'scope': 'bot', 'kind': 'file', 'title': '本机文件', 'ref': '/Users/me/a.pdf', 'botId': 'b1', 'ownerId': 'u1'},
        ],
      });
      expect(view.identity.id, 'u1');
      final personal = view.items.firstWhere((item) => item.id == 'k1');
      expect(personal.scope, KnowledgeScope.personal);
      expect(personal.canManage, isTrue);
      expect(personal.publishable, isFalse);
      final foreignPersonal = view.items.firstWhere((item) => item.id == 'k2');
      expect(foreignPersonal.canManage, isFalse);
      final team = view.items.firstWhere((item) => item.id == 'k3');
      expect(team.scope, KnowledgeScope.team);
      expect(team.canManage, isTrue);
      expect(team.publishable, isTrue);
      final otherTeam = view.items.firstWhere((item) => item.id == 'k4');
      expect(otherTeam.canManage, isFalse);
      final localFile = view.items.firstWhere((item) => item.id == 'k5');
      expect(localFile.localOnly, isTrue);
      expect(localFile.scope, KnowledgeScope.bot);
      expect(localFile.publishable, isFalse);
      expect(KnowledgeScope.bot.rule, contains('Bot'));
      expect(const RuntimeIdentity(id: 'u1', isAdmin: true).isAdmin, isTrue);

      final adminView = ScopedKnowledgeItem.fromJson(
        {'id': 'k9', 'scope': 'team', 'kind': 'url', 'title': '规范', 'ref': 'https://example.com', 'teamId': 't9', 'ownerId': 'u9'},
        identity: const RuntimeIdentity(id: 'admin', isAdmin: true),
      );
      expect(adminView.canManage, isTrue);
      expect(identity.teams.single.id, 't1');
    });
  });

  group('business task extension', () {
    test('parses optional businessTask on works and work detail', () {
      final item = WorkItem.fromJson({
        'id': 'w-biz',
        'ref': 'W9',
        'botId': 'fin',
        'botName': '经营分析',
        'kind': 'biztask',
        'status': 'running',
        'title': '退款巡检',
        'businessTask': {
          'taskId': 'refund-inspection',
          'runId': 'run-9',
          'status': 'awaiting_approval',
          'title': '退款巡检',
          'message': '退款巡检异常（阈值 ±2pp）',
          'evidence': {
            'status': 'anomaly',
            'asOf': '2027-01-01T08:00:00Z',
            'thresholdPp': 2,
            'stale': false,
            'stages': {
              'beforeShipment': {
                'label': '发货前',
                'currentRatePct': 6,
                'lastWeekRatePct': 3.5,
                'deltaPp': 2.5,
                'anomaly': true,
              },
            },
            'attribution': {'status': 'unknown', 'note': '数据口径未提供变动原因，不推测；请人工核查。'},
          },
          'followUp': {'scheduledFor': 1798886400000, 'done': false},
          'approval': {
            'id': 'biz-apr',
            'action': 'webpage.update',
            'pageId': 'page-ops',
            'status': 'pending',
            'requiresApproval': true,
            'proposed': {'summary': '发货前退款率上涨 2.5pp', 'thresholdPp': 2, 'asOf': '2027-01-01T08:00:00Z'},
          },
          'allowedActions': {'approve': true, 'reject': true, 'retry': false, 'cancel': true, 'cancel-work': {'allowed': false}},
          'ignoredSecret': 'sk-should-never-show',
        },
      });
      final task = item.businessTask!;
      expect(task.taskId, 'refund-inspection');
      expect(task.runId, 'run-9');
      expect(task.statusLabel, '待审批');
      expect(task.awaitingApproval, isTrue);
      expect(task.externalApproval, isFalse);
      expect(task.runtimeReview, isNotNull);
      expect(task.runtimeReview!.stages['beforeShipment']!.deltaLabel, '+2.5pp');
      expect(task.runtimeReview!.attributionLabel, contains('不推测'));
      expect(task.dataReview, isNull);
      expect(task.followUp!.done, isFalse);
      expect(task.followUp!.label, contains('待复查'));
      expect(task.approval!.pending, isTrue);
      expect(task.approval!.pageId, 'page-ops');
      expect(task.approval!.isExternal, isFalse);
      expect(task.approval!.summary, '发货前退款率上涨 2.5pp');
      expect(task.allowedActions.has('approve'), isTrue);
      expect(task.allowedActions.has('reject'), isTrue);
      expect(task.allowedActions.has('retry'), isFalse);
      expect(task.allowedActions.has('cancel'), isTrue);
      expect(task.evidenceNote, isNot(contains('sk-should-never-show')));
      expect(jsonEncode(item.toJson()), contains('"taskId":"refund-inspection"'));
      final round = WorkItem.fromJson(item.toJson());
      expect(round.businessTask!.runId, 'run-9');

      final detail = WorkDetail.fromJson({
        'work': {'id': 'w-biz', 'status': 'running', 'title': '退款巡检'},
        'businessTask': {
          'taskId': 'refund-inspection',
          'runId': 'run-9',
          'status': 'data_delayed',
          'evidence': {
            'status': 'data_delayed',
            'business_date': '2027-01-01',
            'compare_date': '2026-12-25',
            'calibres': {
              'pre_shipment': {
                'status': 'data_delayed',
                'previous': {'available': false},
              },
            },
            'findings': [
              {'code': 'data_delayed', 'basis': {'latest_business_date': '2026-12-30', 'lag_days': 2}},
            ],
            'source': {'project_slug': 'pengbao-data', 'latest_business_date': '2026-12-30', 'lag_days': 2},
          },
          'approval': {
            'service': 'pengbao-data',
            'interactiveOnly': true,
            'approvalId': 'appr-9',
            'draftId': 'draft-9',
            'status': 'pending',
            'url': 'https://evil.example/report-approvals',
          },
          'allowedActions': ['viewEvidence', {'action': 'approve', 'allowed': false}, {'action': 'retry', 'endpoint': 'resume-work'}],
        },
        'calls': <Object?>[],
        'waits': <Object?>[],
        'inbox': <Object?>[],
      });
      expect(detail.work.businessTask, isNotNull);
      expect(detail.businessTask!.status, 'data_delayed');
      expect(detail.businessTask!.dataReview, isNotNull);
      expect(detail.businessTask!.dataReview!.statusLabel, '数据延迟');
      expect(detail.businessTask!.dataReview!.findings.single.codeLabel, '数据延迟');
      expect(detail.businessTask!.approval!.isExternal, isTrue);
      expect(detail.businessTask!.allowedActions.has('approve'), isFalse);
      expect(detail.businessTask!.allowedActions.has('retry'), isTrue);
      expect(detail.businessTask!.allowedActions.endpointFor('retry'), 'resume-work');
      expect(detail.businessTask!.allowedActions.has('viewEvidence'), isTrue);
      final detailRound = WorkDetail.fromJson({
        'work': detail.work.toJson(),
        'businessTask': detail.businessTask!.toJson(),
      });
      expect(detailRound.businessTask!.approval!.approvalId, 'appr-9');

      // Old endpoints without the optional field keep working.
      final oldItem = WorkItem.fromJson({'id': 'w-old', 'status': 'running'});
      expect(oldItem.businessTask, isNull);
      final oldDetail = WorkDetail.fromJson({'work': {'id': 'w-old', 'status': 'done'}});
      expect(oldDetail.businessTask, isNull);
      expect(detail.businessTask!.evidenceNote, isNot(contains('evil')));
    });

    test('builds trusted data approval links and never follows payload hosts', () {
      final fixed = trustedReportApprovalUri(approvalId: 'appr-1', draftId: 'draft-1');
      expect(fixed.toString(), 'https://data.ecombus.net/report-approvals?approval_id=appr-1&draft_id=draft-1');
      final ignored = trustedReportApprovalUri(baseUrl: 'https://evil.example/report-approvals', approvalId: 'appr-1');
      expect(ignored.host, 'data.ecombus.net');
      expect(ignored.path, '/report-approvals');
      expect(ignored.queryParameters, {'approval_id': 'appr-1'});
      final accepted = trustedReportApprovalUri(baseUrl: 'https://data.ecombus.net/report-approvals?x=1', approvalId: 'a 2', draftId: 'd/3');
      expect(accepted.toString(), 'https://data.ecombus.net/report-approvals?approval_id=a+2&draft_id=d%2F3');
      final otherScheme = trustedReportApprovalUri(baseUrl: 'http://data.ecombus.net/report-approvals', approvalId: 'a');
      expect(otherScheme.scheme, 'https');
      final otherHost = trustedReportApprovalUri(baseUrl: 'https://data.ecombus.net.evil.example/report-approvals', approvalId: 'a');
      expect(otherHost.host, 'data.ecombus.net');
    });
  });

  group('creation drafts and local fallbacks', () {
    test('generates the same template roles for natural-language sentences', () {
      final refund = localBotDraft('叫做小数的 Bot，帮我每天巡检退款，比较上周同日的发货前后退款率');
      expect(refund.name, '小数');
      expect(refund.role, '售后巡检');
      expect(refund.steps, contains('确认退款快照已就绪'));
      expect(refund.skills, ['refund-inspection']);
      expect(refund.externalWrite, 'approval-required');
      expect(refund.generatedBy, 'local-template');
      expect(refund.instructions, contains('对外写入'));
      expect(refund.publishable().knowledge, isEmpty);

      expect(localBotDraft('帮我做经营分析').role, '经营分析');
      expect(localBotDraft('做数据分析').role, '数据分析');
      expect(localBotDraft('写项目汇报').role, '项目汇报');
      expect(localBotDraft('整理品牌知识').role, '品牌知识');
      expect(localBotDraft('帮我整理会议').role, '专业助手');
      expect(() => localBotDraft('   '), throwsA(isA<WorkFailure>()));
    });

    test('extracts only explicitly selected excerpts and never copies a session', () {
      final extracted = localExtractDraft([
        const ConversationExcerpt(id: 'm1', messageId: 'msg-1', role: 'user', text: '以后所有报告必须列出来源和口径，不要臆测'),
        const ConversationExcerpt(id: 'm2', messageId: 'msg-2', text: '输出风格要简洁，先给结论'),
      ], sessionId: 'sess-1');
      expect(extracted.copiedSession, isFalse);
      expect(extracted.draft.source, 'conversation');
      expect(extracted.draft.origin, {'sessionId': 'sess-1', 'copiesSession': false});
      expect(extracted.rules, ['以后所有报告必须列出来源和口径，不要臆测', '输出风格要简洁，先给结论']);
      expect(extracted.draft.rules, extracted.rules);
      expect(extracted.draft.instructions, contains('用户确认的规则'));
      expect(extracted.draft.instructions, isNot(contains('原始对话')));
      expect(extracted.notices.single, contains('未读取或复制原会话'));
      expect(() => localExtractDraft(const []), throwsA(isA<WorkFailure>()));
      final noRule = localExtractDraft([const ConversationExcerpt(text: '这里只是普通聊天内容，没有规则关键词')]);
      expect(noRule.rules, hasLength(1));
    });

    test('dry run is read-only and reports plan, checks and referenced materials', () {
      final draft = localBotDraft('帮我每天巡检退款').copyWith(
        knowledge: const [DraftKnowledge(scope: KnowledgeScope.team, kind: 'note', title: '退款口径')],
      );
      final run = localDryRunDraft(draft, sampleInput: '检查昨天的退款');
      expect(run.readOnly, isTrue);
      expect(run.created, isFalse);
      expect(run.persisted, isFalse);
      expect(run.sampleInput, '检查昨天的退款');
      expect(run.plan, hasLength(draft.steps.length));
      expect(run.plan.every((step) => step.simulated), isTrue);
      expect(run.preview, contains('售后巡检助手'));
      expect(run.knowledgeRefs.single, '团队 · 退款口径');
      expect(run.checks, hasLength(2));
      expect(run.notices.single, contains('只读试跑不会创建 Bot'));
      expect(() => localDryRunDraft(const BotDraft(name: 'x', role: 'y')), throwsA(isA<WorkFailure>()));
    });

    test('publishable drafts drop personal knowledge, local paths and secret lines', () {
      final draft = BotDraft(
        name: '退款助手',
        role: '售后巡检',
        sentence: '每天巡检退款',
        responsibilities: const ['巡检退款'],
        steps: const ['读取快照', '对比上周同日'],
        deliverables: const ['巡检结论'],
        permissionNotes: const ['对外写入需审批'],
        knowledge: const [
          DraftKnowledge(id: 'k1', scope: KnowledgeScope.personal, kind: 'url', title: '我的个人页', ref: 'https://example.com/private'),
          DraftKnowledge(id: 'k2', scope: KnowledgeScope.team, kind: 'note', title: '团队退款口径'),
          DraftKnowledge(id: 'k3', scope: KnowledgeScope.team, kind: 'file', title: '本机文件', ref: '/Users/me/secret.csv'),
        ],
        rules: const ['必须列出数据口径', 'api_key: sk-1234567890abcdefghij'],
        instructions: '你是退款助手。\n路径 /Users/me/private.key\npassword: supersecret123',
      );
      final safe = draft.publishable();
      expect(safe.knowledge.map((item) => item.title), ['团队退款口径']);
      expect(safe.instructions, isNot(contains('/Users/me')));
      expect(safe.instructions, isNot(contains('supersecret')));
      expect(safe.instructions, contains('团队退款口径'));
      expect(safe.instructions, isNot(contains('我的个人页')));
      expect(publishSafetyFinding(safe.toJson()), isNull);
      expect(publishSafetyFinding({'messages': []}), 'messages');
      expect(publishSafetyFinding({'note': 'Bearer abcdefghijklmnopqrstuvwxyz123456'}), 'note');
      expect(sanitizePublishableText('正常行\nBearer abcdefghijklmnopqrstuvwxyz123456\n本机 /Users/me/a'), '正常行');
    });

    test('builds a publish-safe pengbaobot package from a confirmed draft', () {
      final draft = localBotDraft('帮我每天巡检退款').copyWith(
        knowledge: const [
          DraftKnowledge(scope: KnowledgeScope.personal, kind: 'note', title: '我的私人口径'),
          DraftKnowledge(scope: KnowledgeScope.team, kind: 'note', title: '团队退款口径'),
        ],
      );
      final built = buildBotPackage(draft, version: '1.2.0', title: '退款助手', description: '每天巡检退款并等待审批更新网页');
      expect(RegExp(r'^[a-z][a-z0-9._-]{2,99}$').hasMatch(built.packageId), isTrue);
      expect(built.packageId, startsWith('pengbao.mobile.'));
      expect(built.version, '1.2.0');
      expect(built.sha256Hex, sha256.convert(built.bytes).toString());
      expect(built.manifest['schemaVersion'], 1);
      expect(built.manifest['role'], '售后巡检');
      expect(built.manifest['category'], 'finance');
      expect(built.manifest['identityPrompt'], isNot(contains('我的私人口径')));
      expect(built.manifest['identityPrompt'], contains('团队退款口径'));
      expect((built.manifest['materials'] as List).firstWhere((item) => item['kind'] == 'knowledge')['name'], '团队退款口径');
      expect(built.manifest.toString(), isNot(contains('/Users/')));
      expect(publishSafetyFinding(built.manifest), isNull);

      final tar = GZipDecoder().decodeBytes(built.bytes);
      final archive = TarDecoder().decodeBytes(tar);
      final names = archive.files.map((file) => file.name).toSet();
      expect(names, contains('package/bot.json'));
      expect(names, contains('package/skills/work-method/SKILL.md'));
      final skill = utf8.decode(archive.files.firstWhere((f) => f.name.endsWith('SKILL.md')).content as List<int>);
      expect(skill, startsWith('---\nname: work-method\ndescription:'));
      expect(skill, contains('对外写入'));
      final manifest = jsonDecode(utf8.decode(archive.files.firstWhere((f) => f.name == 'package/bot.json').content as List<int>)) as Map<String, dynamic>;
      expect(manifest['id'], built.packageId);
      expect(manifest['requiredPermissions'], isNotEmpty);

      expect(() => buildBotPackage(draft, version: 'v1'), throwsA(isA<WorkFailure>()));
      expect(() => buildBotPackage(draft, packageId: 'Bad Id'), throwsA(isA<WorkFailure>()));
      final unsafe = draft.copyWith(rules: const ['password: supersecret123']);
      final cleaned = buildBotPackage(unsafe);
      expect(jsonEncode(cleaned.manifest), isNot(contains('supersecret')));
      final other = buildBotPackage(draft.copyWith(name: 'Other Bot'));
      expect(other.packageId, isNot(built.packageId));
      expect(buildBotPackage(draft, packageId: 'pengbao.custom.tool').packageId, 'pengbao.custom.tool');
    });
  });

  group('cloud task and market models', () {
    test('serializes cloud work snapshot and reports missing sections honestly', () {
      final snapshot = CloudWorkSnapshot.fromJson({
        'installs': [
          {'id': 'i1', 'scope': 'team', 'teamId': 't1', 'name': '退款助手', 'title': '退款助手', 'maintainerName': '甲', 'source': {'version': '1.2.0'}, 'permissions': {'canRun': true}},
          {'id': 'i2', 'scope': 'personal', 'name': '我的副本', 'source': {'version': '1.0.0'}},
        ],
        'tasks': [
          {
            'id': 't1',
            'installId': 'i1',
            'name': '每日退款巡检',
            'scenario': 'refund_audit',
            'triggerType': 'schedule',
            'triggerConfig': {'rrule': 'FREQ=DAILY;BYHOUR=9;BYMINUTE=0'},
            'timezone': 'Asia/Shanghai',
            'status': 'active',
            'nextRunAt': '2027-01-02T01:00:00Z',
            'definition': {
              'approval': {'required': true},
              'action': {'type': 'update_webpage', 'webpageId': 'page-ops'},
              'highValueThreshold': 5000,
            },
            'permissions': {'canRun': true, 'canManage': true},
          },
        ],
        'runs': [
          {
            'id': 'r1',
            'taskId': 't1',
            'installId': 'i1',
            'status': 'waiting_approval',
            'triggerType': 'schedule',
            'output': {
              'scenario': 'refund_audit',
              'analysis': {
                'scanned': 42,
                'anomalyCount': 2,
                'totalRefundAmount': 1234.5,
                'severityCounts': {'high': 1, 'medium': 1, 'low': 0},
                'asOf': '2027-01-01T08:00:00Z',
                'snapshotSha256': 'abcdef0123456789',
                'threshold': 5000,
                'anomalies': [
                  {
                    'code': 'duplicate_refund',
                    'severity': 'high',
                    'message': '同一订单存在多笔成功退款',
                    'orderId': 'o-1',
                    'evidence': {'count': 2},
                  },
                ],
                'window': {'start': '2026-12-30T00:00:00Z', 'end': '2027-01-01T00:00:00Z'},
              },
              'report': {'title': '退款异常巡检报告', 'markdown': '# 退款异常巡检报告\n\n已扫描 42 条。'},
              'narrative': '发现 2 条异常',
            },
          },
        ],
        'approvals': [
          {
            'id': 'a1',
            'runId': 'r1',
            'taskId': 't1',
            'installId': 'i1',
            'taskName': '每日退款巡检',
            'status': 'pending',
            'actionType': 'update_webpage',
            'target': {'webpageId': 'page-ops', 'title': '运营看板'},
            'payload': {'summary': {'scanned': 42, 'anomalyCount': 2}, 'expectedRevision': 7},
            'canDecide': true,
          },
        ],
        'notifications': [
          {'id': 'n1', 'taskId': 't1', 'runId': 'r1', 'kind': 'approval_required', 'title': '等待审批', 'body': '运行需要审批', 'createdAt': '2027-01-01T08:05:00Z'},
        ],
        'unreadCount': 1,
        'unavailable': ['runs'],
        'problems': {'runs': '未提供'},
        'loadedAt': '2027-01-01T08:06:00Z',
      });
      expect(snapshot.installs, hasLength(2));
      expect(snapshot.installs.first.kindLabel, '团队共用');
      expect(snapshot.installs.first.teamShared, isTrue);
      expect(snapshot.installs.first.maintainerName, '甲');
      expect(snapshot.installs.first.sourceVersion, '1.2.0');
      expect(snapshot.installs.last.kindLabel, '个人副本');
      final task = snapshot.tasks.single;
      expect(task.triggerLabel, '云端定时');
      expect(task.nextRunLabel, contains('下次运行'));
      expect(task.policyLines, contains('审批后写入：page-ops'));
      expect(task.policyLines.any((line) => line.contains('高额退款阈值 5000')), isTrue);
      expect(task.policySummary, contains('退款异常巡检场景'));
      final run = snapshot.runs.single;
      expect(run.waitingApproval, isTrue);
      final audit = run.refundAudit!;
      expect(audit.scanned, 42);
      expect(audit.anomalyCount, 2);
      expect(audit.snapshotLabel, contains('快照校验 abcdef012345'));
      expect(audit.snapshotLabel, contains('数据时间'));
      expect(audit.snapshotLabel, contains('对比/统计时段'));
      expect(audit.severitySummary, '高 1 / 中 1 / 低 0');
      expect(audit.anomalies.single.evidenceLabel, 'count=2');
      final approval = snapshot.pendingApprovals.single;
      expect(approval.title, '每日退款巡检');
      expect(approval.webpageId, 'page-ops');
      expect(approval.summary, '扫描 42 条 · 异常 2 条');
      expect(approval.expectedVersionLabel, '预期版本 7');
      expect(snapshot.notifications.single.unread, isTrue);
      expect(snapshot.unreadCount, 1);
      expect(snapshot.serviceAvailable, isTrue);
      final round = CloudWorkSnapshot.fromJson(snapshot.toJson());
      expect(round.tasks.single.id, 't1');
      expect(round.runs.single.refundAudit!.anomalyCount, 2);
      expect(round.approvals.single.canDecide, isTrue);
      final missing = CloudWorkSnapshot.fromJson({
        'unavailable': ['installs', 'tasks'],
        'problems': {'installs': '加载失败'},
      });
      expect(missing.serviceAvailable, isFalse);
      expect(missing.hasAny, isFalse);
      expect(missing.limitation, contains('尚未提供云端 Bot 工作区'));
      expect(snapshot.copyWith(tasks: const []).tasks, isEmpty);
    });

    test('parses pengbao_data refund inspection evidence and external approvals', () {
      final output = {
        'scenario': 'refund_inspection',
        'sourceAdapter': 'pengbao_data',
        'contractVersion': '2027-01-01',
        'dataStatus': 'anomaly',
        'hasAnomalies': true,
        'dataRunId': 'dr1',
        'reportDraftId': 'draft-1',
        'generatedAt': '2027-01-02T02:00:00Z',
        'externalApproval': {
          'service': 'pengbao-data',
          'draftId': 'draft-1',
          'approvalId': 'appr-1',
          'status': 'pending',
          'applyStatus': 'none',
          'url': 'https://data.ecombus.net/report-approvals',
          'interactiveOnly': true,
        },
        'dataService': {
          'contract_version': '2027-01-01',
          'run_id': 'dr1',
          'status': 'anomaly',
          'business_date': '2027-01-01',
          'compare_date': '2026-12-25',
          'timezone': 'Asia/Shanghai',
          'has_anomalies': true,
          'calibres': {
            'pre_shipment': {
              'label': '发货前',
              'status': 'anomaly',
              'numerator': {'orders': 12, 'amount': 1200.0},
              'denominator': {'orders': 200, 'amount': 20000.0},
              'rates_percent': {'order_refund_rate': 6.0, 'amount_refund_rate': 6.0},
              'pp_change': {'order_refund_rate': 2.5, 'amount_refund_rate': 2.5},
              'previous': {
                'available': true,
                'rates_percent': {'order_refund_rate': 3.5, 'amount_refund_rate': 3.5},
              },
            },
            'post_shipment': {
              'label': '发货后',
              'status': 'normal',
              'rates_percent': {'order_refund_rate': 1.5, 'amount_refund_rate': 1.5},
              'pp_change': {'order_refund_rate': 0.0, 'amount_refund_rate': 0.0},
              'previous': {
                'available': true,
                'rates_percent': {'order_refund_rate': 1.5, 'amount_refund_rate': 1.5},
              },
            },
          },
          'anomalies': [
            {
              'code': 'refund_rate_spike',
              'level': 'anomaly',
              'calibre': 'pre_shipment',
              'metric': 'order_refund_rate',
              'current_rate_percent': 6.0,
              'previous_rate_percent': 3.5,
              'pp_change': 2.5,
              'threshold': {'kind': 'pp_change_abs', 'value': 2.0, 'unit': 'percentage_points'},
              'numerator': {'orders': 12},
              'denominator': {'orders': 200},
              'basis': {
                'metrics': {
                  'current_rate_percent': 6.0,
                  'previous_rate_percent': 3.5,
                  'pp_change': 2.5,
                  'threshold': {'kind': 'pp_change_abs', 'value': 2.0, 'unit': 'percentage_points'},
                  'numerator': {'orders': 12},
                  'denominator': {'orders': 200},
                },
                'source': {
                  'type': 'semantic_model',
                  'project_slug': 'pengbao-data',
                  'mdl_version': 12,
                  'business_date': '2027-01-01',
                  'compare_date': '2026-12-25',
                },
                'records': [
                  {'refund_id': 'RF1', 'order_id': 'TD1', 'shop_id': 'SP1', 'refund_amount': 100.0, 'status': 'FINISHED'},
                ],
                'records_available': true,
                'records_error': null,
              },
              'suggestions': ['核对当日退款单状态与审核时间'],
              'factors_to_verify': ['数据延迟与分区就绪时间', '时区与业务日边界'],
              'causality_note': '以上为待核实因素与核对建议，不构成因果结论。',
            },
          ],
          'findings': [],
          'source': {
            'type': 'semantic_model',
            'project_slug': 'pengbao-data',
            'mdl_version': 12,
            'updated_at': '2027-01-02T01:30:00Z',
            'availability': 'available',
            'latest_business_date': '2027-01-01',
            'lag_days': 0,
            'citation': {'label': '经营数据口径'},
          },
        },
      };
      final evidence = CloudDataRefundEvidence.fromOutput(output)!;
      expect(evidence.status, 'anomaly');
      expect(evidence.statusLabel, '异常');
      expect(evidence.hasAnomalies, isTrue);
      expect(evidence.businessDate, '2027-01-01');
      expect(evidence.compareDate, '2026-12-25');
      expect(evidence.snapshotLabel, contains('业务日 2027-01-01'));
      expect(evidence.snapshotLabel, contains('对比上周同日 2026-12-25'));
      expect(evidence.snapshotLabel, contains('滞后 0 天'));
      expect(evidence.sourceLabel, contains('项目 pengbao-data'));
      expect(evidence.sourceLabel, contains('MDL v12'));
      expect(evidence.sourceLabel, contains('依据 经营数据口径'));
      expect(evidence.calibres, hasLength(2));
      final before = evidence.calibres.first;
      expect(before.label, '发货前');
      expect(before.orderRateLabel, '6.00%');
      expect(before.previousOrderLabel, '3.50%');
      expect(before.orderDeltaLabel, '+2.50pp');
      expect(before.volumeLabel, '12 / 200 单（退款 / 分母）');
      expect(evidence.calibres.last.statusLabel, '正常');
      final anomaly = evidence.anomalies.single;
      expect(anomaly.codeLabel, '退款率上涨');
      expect(anomaly.calibreLabel, '发货前');
      expect(anomaly.metricLabel, '退款单量占比');
      expect(anomaly.rateSummary, contains('当前 6.00%'));
      expect(anomaly.rateSummary, contains('上周同日 3.50%'));
      expect(anomaly.rateSummary, contains('+2.50pp'));
      expect(anomaly.thresholdLabel, '阈值 2.0pp');
      expect(anomaly.sourceLabel, contains('项目 pengbao-data'));
      expect(anomaly.evidenceSummary, contains('原始记录证据 1 条'));
      expect(anomaly.evidenceSummary, contains('refund_id=RF1'));
      expect(anomaly.factorsToVerify, contains('时区与业务日边界'));
      expect(anomaly.causalityNote, contains('不构成因果结论'));
      expect(evidence.statusMessage, contains('发货前'));
      expect(evidence.reportDraftId, 'draft-1');

      final external = ExternalApproval.fromOutput(output)!;
      expect(external.approvalId, 'appr-1');
      expect(external.draftId, 'draft-1');
      expect(external.pending, isTrue);
      expect(external.interactiveOnly, isTrue);
      expect(external.statusLabel, '待审批');
      expect(external.applyStatusLabel, '未更新');
      expect(external.summary, contains('数智报告审批 appr-1'));
      expect(external.url, 'https://data.ecombus.net/report-approvals');
      final applied = external.copyWith(status: 'approved', applyStatus: 'applied', appliedVersion: 2);
      expect(applied.applied, isTrue);
      expect(applied.applyStatusLabel, '已更新网页 · 版本 2');

      final delayed = CloudDataRefundEvidence.fromOutput({
        'scenario': 'refund_inspection',
        'sourceAdapter': 'pengbao_data',
        'dataStatus': 'data_delayed',
        'dataService': {
          'status': 'data_delayed',
          'business_date': '2027-01-01',
          'compare_date': '2026-12-25',
          'source': {'latest_business_date': '2026-12-30', 'lag_days': 2},
          'calibres': {
            'pre_shipment': {
              'status': 'data_delayed',
              'previous': {'available': false},
            },
          },
          'findings': [
            {
              'code': 'data_delayed',
              'business_date': '2027-01-01',
              'basis': {
                'latest_business_date': '2026-12-30',
                'lag_days': 2,
                'source': {'project_slug': 'pengbao-data', 'mdl_version': 12},
              },
              'suggestions': ['等待数据管道完成目标业务日分区后再复检'],
              'factors_to_verify': ['数据延迟与分区就绪时间'],
              'causality_note': '不构成因果结论',
            },
          ],
        },
      })!;
      expect(delayed.attention, isTrue);
      expect(delayed.statusLabel, '数据延迟');
      expect(delayed.snapshotLabel, contains('数据源最新业务日 2026-12-30'));
      expect(delayed.statusMessage, contains('数据尚未就绪'));
      expect(delayed.calibres.single.statusLabel, '数据延迟');
      expect(delayed.calibres.single.previousOrderLabel, '—');
      expect(delayed.findings.single.codeLabel, '数据延迟');
      expect(delayed.findings.single.detail, contains('滞后 2 天'));
      expect(delayed.findings.single.suggestions.single, contains('等待数据管道'));
      expect(CloudDataRefundEvidence.fromOutput({'scenario': 'refund_audit', 'analysis': {'scanned': 1}}), isNull);
      expect(CloudDataRefundEvidence.fromOutput({'scenario': 'refund_inspection', 'dataService': <String, dynamic>{}}), isNull);
    });

    test('cloud refund output without analysis is not treated as refund evidence', () {
      expect(CloudRefundAudit.fromOutput({'scenario': 'prompt', 'analysis': {'scanned': 1}}), isNull);
      expect(CloudRefundAudit.fromOutput({'scenario': 'refund_audit'}), isNull);
      final run = CloudRun.fromJson({'id': 'r', 'taskId': 't', 'installId': 'i', 'status': 'succeeded', 'output': {'scenario': 'prompt', 'narrative': '完成'}});
      expect(run.refundAudit, isNull);
      expect(run.terminal, isTrue);
      expect(run.statusLabel, '已完成');
    });
  });
}

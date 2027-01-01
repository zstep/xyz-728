# 鹏宝工作团队 · 手机端接入记录与跨端缺口

手机端工作团队实现（派工、任务审批、成果与团队市场）位于 `app/lib/pengbao/pengbao_work*.dart`、
`pengbao_market_api.dart`、`pengbao_cloud_work_api.dart`、`pengbao_bot_package.dart` 与
`app/lib/ui/pengbao/pengbao_{work_sheets,dispatch_sheet,studio_sheet,market_sheet,knowledge_sheet}.dart`。
本文记录手机端**实际调用**的端点、字段与权限，以及对端契约尚未覆盖的缺口；跨仓权威文本：

- 运行时：`pengbao-bot/docs/pengbao-bot-runtime-contract.md`（commit `03f5c27bb`）
- 云端：`open-webui/docs/pengbao-bot-cloud-contract.md`（2027-01-01）
- 数智：`pengbao-data/docs/pengbao-bot-data-contract.md`（`2027-01-01`）
- 市场 V1：`open-webui/docs/integrations/PENGBAO_BOT_MARKET_CONTRACT.md`

## 1. 执行来源与边界

| 来源 | 标签 | 通道 | 手机可执行内容 |
|---|---|---|---|
| 手机 | 手机 | 主站 `/api/v1/chat/completions`、本机缓存 | 手机 Bot、云端会话、本机资料库 |
| 已连接电脑 | 已连接电脑 | 同账号中继 `dsBot/call` + `dsBot/feed`（+ `$events`） | 手机允许的 DS Bot RPC、协作工作与审批、离线缓存只读 |
| 云端 | 云端 | 主站 Bearer `/api/v1/bots/*`、`/api/desktop/bots/*` | 云端副本、受控任务、审批、通知、反馈、对话提炼 |
| 团队 | 团队 | 云端副本 `scope=team` | 团队共用实例（维护人身份执行） |

- **绝不调用**运行时 18 个 `COMPUTER_ONLY_ENDPOINTS`（`pengbao-bot-draft`/`dry-run`/`save`、
  `pengbao-conversation-extract`、`pengbao-knowledge-*`、`pengbao-official-template*`、
  `pengbao-biztask-*`），不放宽通用中继白名单；测试断言桌面调用集合不包含这些端点。
- 电脑离线时桌面目标只保存为「等待派工」，重连后由用户显式点击发送且使用同一 `requestId`，
  失败不自动重发，不切换到手机或云端执行；手机 Bot 与电脑 Bot 是独立来源，切换只由用户选择。
- 缓存按账号与设备隔离：`PengbaoChatCache` 的 `work`（协作工作、通知、派工、云端快照、反馈）与
  `botHost` 键包含账号；`clearAccount`/退出登录清除，云端快照离线刷新失败时保留上次快照并标记
  「离线缓存」。

## 2. 手机实际调用（只列对端契约存在的路径）

### 2.1 桌面 DS Bot（仅 `TEAM_ENDPOINTS` 与既有只读/状态接口）

| 端点 | 用途 | 备注 |
|---|---|---|
| `hello` / `state` / `chat` / `room-chat` / `send` / `stop-chat` / `stop-room-work` / `stop-member-work` | 既有对话与任务状态 | `send` 带 `requestId`；feed 回显的 `requestId` 标记派工「电脑已接收」 |
| `approval-answer` / `answer-question` / `dismiss-question` / `view-reply` / `dismiss-view` | 桌面审批与卡片 | 审批点击去重（在途集合）+ `bot/stale` 后刷新 state |
| `pengbao-works` / `pengbao-work-detail` | 协作工作、调用、等待与证据 | 读端点；缓存到 `work:works:<device>` / `work:detail:<device>:<id>` |
| `notices` | 桌面通知增量（`boot`/`seq`/`reset`） | 与 feed 通知并行，缓存最近 100 条 |
| `schedules` | 桌面定时任务只读视图 | 仅展示状态与下次时间，不创建/修改 |
| `room-todo` / `task-note` / `task-cancel` / `cancel-work` / `resume-work` / `abandon-work` | 群待办与协作/群任务操作 | 取消/重试类在过期（`bot/stale`）后刷新 |
| `create-bot` | 创建工作室「确认保存到电脑」回退路径 | 仅传确认后的名称、角色、清洗后的 instructions/brief，不传原始会话、凭据或本机路径 |
| `memory-view/add/edit/forget` | Bot/群聊记忆 | 保留既有权限：桌面在线且非只读才可编辑 |

### 2.1a `businessTask` 可选扩展（`pengbao-works` 列表项 / `pengbao-work-detail` 详情）

运行时 worker 约定在 `pengbao-works.works[]` 与 `pengbao-work-detail` 追加可选 `businessTask`（旧端字段缺失
时手机按原样展示，不影响协作工作/任务/审批）。手机解析字段（`pengbao_work.dart` `BusinessTask`）：

| 字段 | 手机用途 |
|---|---|
| `taskId` / `runId` / `status` / `title` / `message` / `error` | 列表项与详情显示「业务任务 · 状态」；状态复用运行时 label（`awaiting_approval`/`anomaly`/`stale`/`normal`/`done`/`failed`/`pending_data`/`cancelled` 等） |
| `evidence` | 仅识别结构并展示：运行时退款结构（`stages`/`thresholdPp`/`dataDefinitions`/`attribution`/`asOf`）或 `pengbao_data` 结构（`calibres`/`anomalies`/`findings`/`source`）；未识别结构只展示已知标量（`asOf`/`thresholdPp`/`attributionNote`），不倾倒未知键，避免泄漏未授权内容 |
| `followUp` | 详情与待办显示复查计划/完成状态（`scheduledFor`/`done`/`reviewStatus`） |
| `approval` | 本地审批：`{id, action, pageId, status, proposed, ...}`；外部报告审批：`service:"pengbao-data"`/`interactiveOnly:true`/`approvalId`/`draftId` |
| `allowedActions` | 兼容三种形态：字符串数组、`[{action, allowed, endpoint}]`、`{action: true/object}`；未知动作或不在白名单的 `endpoint` 一律不调用，只显示「需在电脑端处理（已连接电脑）」 |

- **本地审批 gating**：仅当 `allowedActions` 允许 `approve`/`reject` 且 `approval.id` 能在既有
  `state.work.approvals` 找到对应可应答审批时，才显示批准/拒绝并调用既有 `approval-answer`（由 Host 校验
  真实审批人、目标与时效；手机在途锁 + `bot/stale` 刷新防重复/过期）。找不到对应 state 审批时只显示
  「需由电脑端校验后确认（已连接电脑）」；不调用 `pengbao-biztask-approve` 等 computer-only 端点。
- **重试/取消**：仅当 `allowedActions` 允许且映射到手机已有的白名单动作端点（`cancel → cancel-work`、
  `retry/resume → resume-work`、`abandon → abandon-work`）且电脑在线非只读时才显示按钮；越权 endpoint
  不调用。未授权时明确显示来源「已连接电脑」与处理位置（电脑端业务任务运行时）。
- **外部报告审批**：只展示可信数智地址 `https://data.ecombus.net/report-approvals?approval_id=…&draft_id=…`
  （忽略 payload 中的其他 host；云端的 `externalApproval` 同理），由本人打开系统浏览器核对并更新同一受限
  网页；App 不调用数智 `/approve`、不代批、不后台更新；「刷新审批状态」重新调用既有只读
  `pengbao-work-detail` 回读结果，从外部页面返回应用时自动刷新一次详情。
- **待办**：`businessTask.approval` 待处理（本地或外部）与未完成 `followUp` 计入统一待办/数量；旧端无
  `businessTask` 时这些待办不出现。

### 2.2 云端工作空间与团队市场（`Authorization: Bearer` 账号令牌）

| 端点 | 用途 / 权限 |
|---|---|
| `GET /api/desktop/bots`（追加字段）、`GET /api/desktop/bots/audience`、`/manage`、`POST /publish`、`POST /{id}/withdraw` | 目录、发布范围、发布与撤回；发布包由 `pengbao_bot_package.dart` 本地构建并在上传前做敏感信息扫描（个人知识/本机路径/凭据不入包） |
| `GET /api/desktop/bots/templates`、`POST /templates/{id}/use`、`GET /api/v1/bots/templates`、`POST /templates/{id}/try` | 模板列表、个人/团队副本、真实模型只读试跑（不写网页/不发消息/不建任务） |
| `GET /api/desktop/bots/favorites`、`POST/DELETE /{id}/favorite`、`GET/POST /{id}/reviews`、`POST /{id}/use` | 收藏、评价（服务端校验已使用）、个人副本/团队共用实例（`scope/teamId/acceptPermissions`） |
| `GET /api/v1/bots/installs`、`/installs/{id}/update-check`、`POST /installs/{id}/upgrade` | 个人副本与团队共用实例、更新差异、重新授权后更新 |
| `GET /api/v1/bots/installs/{id}/tasks`、`GET /api/v1/bots/tasks/{id}/runs`、`GET /api/v1/bots/runs/{id}`、`POST /tasks/{id}/runs`（幂等键）、`POST /runs/{id}/cancel`、`POST /tasks/{id}/pause\|resume\|archive` | 云端定时/条件/事件任务、运行结果、触发与生命周期；`events` 端手机不调用 |
| `GET /api/v1/bots/approvals?status=all`、`POST /api/v1/bots/approvals/{id}/decision` | 云端任务审批（批准/拒绝/要求修改→`reject` + note）；遵守 `canDecide`，409 视为过期并刷新 |
| `GET /api/v1/bots/notifications`、`POST /api/v1/bots/notifications/read` | 通知列表与已读 |
| `POST /api/v1/bots/feedback` | 结果有用/没用反馈（结构化为 `resourceType=run\|install\|session`、`helpful`、`reasonCode`，无自由文本）；云端不可用或非云端资源时仅本机记录并明示 |
| `POST /api/v1/bots/distill` | 云端普通会话显式勾选片段提炼个人 Bot（`confirm=true`、`rules`、`messageIds`；仅传选中片段与映射成功的资料 ID） |
| `POST /api/v1/bots/runs/{id}/refresh-external-approval` | 只回读数智报告审批状态（不代批、不更新网页）；旧服务 404 时提示限制 |

所有新增云端端点首次遇到 404/405 时记为该能力不可用（进程内按账号会话缓存），界面显示服务端未提供，
不伪造成功；真实业务 `404`（如「Bot 不存在」）原样报错而不是当作能力缺失。

### 2.3 数智退款巡检与报告审批（经云端输出消费）

- 手机端创建工作室的「引用资料」仅作为草稿说明写入 `create-bot` instructions；界面明确提示不等同于
  在桌面端授予资料访问权限（也未调用 `pengbao-knowledge-save` 等 computer-only 端点）。模板与副本沿用云端
  已授权 `/api/desktop/bots/templates/*` 与 `/api/v1/bots/templates/*`。
- 云端任务使用 `pengbao_data` 适配器时，`run.output` 包含
  `{scenario:"refund_inspection", sourceAdapter:"pengbao_data", dataStatus, hasAnomalies, dataRunId,
  reportDraftId, externalApproval, dataService:<完整数智响应>}`（cloud contract §5.6）。
- 手机解析 `dataService`：业务日/对比上周同日/时区、来源最新业务日与滞后天数、`calibres`
  （发货前/发货后/全部退款的订单退款率、金额占比、上周同日值、百分点 `pp_change`、分子/分母）、
  `anomalies`（异常代码、口径、当前/上期/百分点、阈值、`basis.source/records`、核对建议、
  待核实因素与不构成因果结论说明）、`findings`（`data_delayed`/`missing_day`/
  `zero_denominator`/`comparison_*` 与数据质量依据）。`data_delayed` 明确不做结论。
- `externalApproval`（`interactiveOnly:true`）在手机端展示为待办与成果卡片：显示审批/草稿 ID、
  状态与已应用版本，**不在 App 内直接调用数智 approve/apply**（数智契约要求本人在数智页面交互审批）；
  「打开数智核对审批」用系统浏览器打开 `externalApproval.url` 并附加 `approval_id`/`draft_id`，
  「刷新审批状态」走云端回读端点。数智 `report-approvals` 页面需用户浏览器已有数智登录态。
- 本地快照 `refund_audit` 场景仍解析 `analysis` 与云端审批，审批通过后在云端更新同一受限网页并返回新版本。

## 3. 跨端缺口与最小权限请求

### 3.1 桌面运行时（`pengbao-bot`，18 端点当前全部 computer-only）

手机已按约束不调用这些端点，以下缺口由现有手机路径降级处理，若需打通应逐项最小放行（均沿用既有 owner/team
身份、只读窗口与 `bot/stale` 拒绝语义，不改通用中继）：

1. **本机业务任务状态（退款巡检结果、审批、后续复查）**
   - 场景：手机查看电脑运行时 `refund-inspection` 的 `run/result`（可信快照、百分点、原因依据）、
     `approvals`（绑定同一网页）、`followUp` 待办；以及 `failed/pending_data` 重试与未终态取消。
   - 建议最小操作：`pengbao-biztask-status`（只读，按当前身份过滤，请求 `{taskId?}`，响应同运行时契约 §4.3）。
     若同时放行决定，则仅允许 `pengbao-biztask-approve`（请求 `{approvalId, decision:approve|reject, reason?}`，
     响应 `{approval, run, written}`）与 `pengbao-biztask-retry` / `pengbao-biztask-cancel`（`{runId}`）。
   - 拒绝行为：非本人数据 `bot/not-found`；已决定/已终结 `bot/stale`；绑定 `webpageId` 与审批不一致时
     `action.status=blocked` 且不写网页；只读窗口 `bot/read-only`；重复点击由手机在途锁 + 服务端状态双保险；
     Bot 工具不得暴露批准端点。
   - 备选：桌面宿主把本地业务任务审批与证据镜像进既有 `state.work.approvals` / `pengbao-works`
     (`kind:"biztask"`)，手机复用 `approval-answer` / `pengbao-work-detail` 只读接口；需提供结构化
     `snapshot/stages/attribution/followUp` 字段避免只显示纯文本。
2. **创建工作室的本机知识作用域与试跑**
   - 当前手机：本地模板草稿 + 只读本机试跑；保存走 `create-bot`（仅标题级资料引用）或云端发布/提炼。
     缺口：不能读写桌面 `personal/bot/project/team` 本机知识库，也不能把已选本机资料按 ID 绑定到新 Bot。
   - 建议最小操作：只读 `pengbao-bot-draft` / `pengbao-bot-dry-run` / `pengbao-conversation-extract` /
     `pengbao-knowledge-list`，写 `pengbao-bot-save`（`confirm:true`，复用既有校验与知识引用不复制规则）与
     `pengbao-knowledge-save/delete`（仅本人/团队成员，沿用 `ownerId`/团队校验）。若维持 computer-only，
     则手机保持现有本地模板 + 标题级引用回退，需在契约中注明该限制。
3. **官方团队模板安装到本机**
   - 当前手机只能使用云端模板副本；如需在本机桌面 Bot 团队安装官方模板，需放行
     `pengbao-official-templates`（读）与 `pengbao-official-template-install`（幂等、只读窗口拒绝、重名 `bot/refused`）。

### 3.2 云端（`open-webui`）

- `docs/pengbao-bot-cloud-contract.md` §8.3 手机可调用端点清单未列出实现已提供的市场增量/模板/使用/
  更新检查/升级/对话提炼/`refresh-external-approval`；手机实际以账号 Bearer 调用这些路径（均按 §2/§3/§4
  权限），请一并确认或补充进 §8.3。
- `POST /api/v1/bots/runs/{run_id}/refresh-external-approval` 已在 `routers/bot_workspace.py` 实现但契约
  §8.3 未列出；建议补充手机只读回读语义（不批准/不应用）。
- `POST /api/v1/bots/distill` 的 `materials` 只接受 open-webui 的 `knowledgeIds/fileIds/webpageIds/folderIds`；
  手机资料库条目来自数智 `/api/v1/library/items`，除非条目 `metadata` 明确含对应映射键，否则不透传，界面提示未映射。
  需云端或数智补充资料条目到云端材料 ID 的稳定映射（或支持 `resource_refs`）。
- 云端快照当前按 `installs → 每副本 tasks → 每任务 runs` 多次请求（手机限制 20 副本/12 任务），
  无批量端点；任务很多时请提供批量摘要或按需分页。
- 云端 `externalApproval.url` 指向数智 `/report-approvals`，手机用系统浏览器打开时需用户已有数智登录态
  （不会把长期 Bearer 写入外部浏览器 URL）；如需应用内授权预览，数智页面需支持现有移动登录态交换。
- 运行时手机章节（`businessTask` 字段名、`allowedActions` 形态与端点映射）截至本次提交尚未落到
  `pengbao-bot` 公开分支（当前 `03f5c27bb` 契约无手机章节）；手机按任务消息给出的字段与兼容形态实现，
  并只对白名单内既有端点执行动作。若运行时候选字段/动作名不同，只需调整 `pengbao_work.dart`
  `BusinessTask/BusinessAllowedActions.fromJson` 与 `businessActionEndpoint`，不新增任意调用入口。

## 4. 验证

- `(cd app && flutter analyze)`
- `(cd app && flutter test test/pengbao/pengbao_work_domain_test.dart test/pengbao/pengbao_work_flow_test.dart test/pengbao/pengbao_work_ui_test.dart)`
- 既有关键回归：`test/pengbao/`（shell、bot_host、bots、cloud、desktop、library、v3_local、login、service、update）。
- 新增测试覆盖：仅电话允许 RPC 的桌面协作/通知/审批/群待办、重复点击与过期审批、离线等待派工与重连显式发送、
  云端能力探测 404、云端任务/审批/通知/反馈/提炼/外部审批回读、数智退款证据（延迟/百分点/依据/待核实因素）、
  创建草稿/资料权限/试跑/发布包安全、团队市场个人副本与团队共用/收藏/评价/更新、多账号缓存隔离。

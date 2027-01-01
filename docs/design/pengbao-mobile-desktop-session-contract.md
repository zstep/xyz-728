# 鹏宝手机端 · 电脑会话审批与模型切换中继契约

手机端在「同账号电脑」模式下经主站 `/api/v1/desktop/relay` 连接桌面端
`AccountRelay`，由 `MobileConversation` 把手机帧转发到桌面 DSH Host。本文记录电脑会话的权限审批与
模型选择现状、线协议契约、桌面侧所需改动清单，以及手机侧已落地的实现。
手机端 DS Bot / 工作团队审批（`dsBot/call` 的 `approval-answer`）是另一条通道，仍按
[工作团队手机接入与缺口](pengbao-mobile-workteam-contract.md) 执行。

## 1. 现状结论

- **手机端**（`app/lib/pengbao/pengbao_relay.dart`、`pengbao_computer.dart`）：
  - 中继放行 `session/list|create|prompt|cancel|page|projections|follow`、`models/catalog`、
    `session/selectModel`、`$events/result`、`session/attachment`、`workspaceFiles/stat|readBytes`、
    `dsBot/call|feed`，另允许 `$events` 与 `session/follow` 流（文件端点见 §6）。
  - `PengbaoComputer` 只把会话事件折算成消息文本与运行状态，不处理 `approval/request` /
    `HostRequestCancelledEvent`，也没有审批界面；`$events/result` 不在放行表内。
  - 会话页在电脑模式下隐藏模型胶囊（顶栏模型键只在非电脑模式显示，输入区底部模型键也只在非电脑模式显示），
    也从未读取桌面 `models/catalog`。
- **桌面端**（`pengbao-desktop/src/main/mobile/account-relay.ts`、`mobile-conversation.ts`，只读核对）：
  - `$events` 流只把首帧 `ready`（含 Host 的 `clientId`）转给手机，之后 Host 的 `emit` / `waterfall` /
    `cancel` 全部丢弃。因此 `approval/request` 审批瀑布到不了手机，手机也就无从展示或应答。
  - `session/follow` 的 `publicValue` 把 `approval/asked`、`approval/decided`、`tool/call` 等压成
    `mobile/omitted`；但 `assistant/message` 的内容（含 `tool-call` 参数）保留，
    `session/list` 与 `session/follow` 的 `projections.values.modelSelection` 也保留。
  - RPC 允许表里已有 `models/catalog`（无参数），但没有 `session/selectModel` 与 `$events/result`；
    `allowed()` 会拒绝这两个方法。桌面 LAN/DshRemote 隧道（`lan-mobile-bridge.ts` 与
    `harnessRemoteAllowlist`）已经放行它们，缺的是 AccountRelay 这条同账号中继。
  - `account-relay.ts` 的 `hello` / `pending` / `connected` / `data(seq)` / `disconnect` 封装无需新增帧类型。

因此：当前手机**看不到也处理不了**电脑会话的权限审批（审批只能在电脑上完成）；**能看到**电脑模型目录
（`models/catalog` 已放行）但界面没有暴露；**不能切换**模型（手机未调用且桌面未放行
`session/selectModel`）。

## 2. 中继契约

### 2.1 `$events` 流（桌面 → 手机）

手机 `DshClient` 在每次连接时打开 `$events`；桌面 `MobileConversation` 在 `ready` 之后按原
streamId 继续转发下列 item（`{"type":"item","streamId":"...","value":...}`），其它事件不转发：

1. `ready`（现有）：`{"type":"ready","clientId":"<Host 本代 clientId>","host":{}}`。
   桌面必须按手机链路记住这个 `clientId`，用于校验 `$events/result`。
2. 审批请求瀑布：
   ```json
   {
     "type": "waterfall",
     "event": "approval/request",
     "eventId": "<Host 事件 id>",
     "agentId": "<sessionId>",
     "request": {
       "toolName": "bash",
       "callId": "<可选，关联工具调用>",
       "reason": "<可选，审计文本>",
       "displayReason": {"zh": "...", "en": "..."}
     }
   }
   ```
   - `request` 只透传以上四个键（显式白名单），不得透传模型原始工具参数、本机路径或凭据字段。
   - 只转发顶层会话的审批（`agentId` 为普通会话 id；子代理/一次性子代理不转发）。
   - `eventId` 原样保留；重连后 Host 会重放未决瀑布，桌面按新 generation 的 `ready` 重新转发即可。
3. 审批取消：`{"type":"cancel","eventId":"<id>"}`。仅当该 `eventId` 曾转发给本条手机链路时转发，
   表示 Host 已由其它客户端应答或撤回；手机收到后移除卡片。
4. 会话生命周期（推荐一并转发，手机已处理）：`emit` 的 `api-session/added`（`args:[summary]`，
   沿用现有 `publicValue` 清洗）、`api-session/removed`（`args:[sessionId]`）、
   `api-session/status`（`args:[sessionId, running]`），用于手机自动刷新会话列表与运行状态。

`$events` 帧本身出现 `error`/`end` 时保持现有行为（断开手机链路）。

### 2.2 `$events/result`（手机 → 桌面 → Host）

手机请求帧：`method` 为 `$events/result`，`payload.args`：

```json
{
  "clientId": "<桌面 ready 帧给出的 clientId>",
  "eventId": "<审批 eventId>",
  "outcome": {"kind": "result", "value": "allowed-once"}
}
```

- `outcome.value` 只接受 `allowed-once` 或 `rejected`（手机界面只提供「允许一次」「拒绝」；
  `pass`/`next` 不在此契约内）。
- 桌面校验（失败直接返回 `{ok:false,error:{code:"METHOD_NOT_ALLOWED",message:...}}`，不请求 Host）：
  - `args` 只含 `clientId`、`eventId`、`outcome`；
  - `clientId` 等于本链路当前 `$events` generation 的 `clientId`；
  - `eventId` 属于本链路已转发且尚未应答/取消的审批（在途集合去重，防连点）；
  - `outcome` 形状与取值如上。
- 校验通过后按与 LAN 桥相同的信封 POST Host：`POST /api/$events/result`，
  body `{"type":"client-request","rpcId":"<uuid>","method":"$events/result","payload":{"args":<原 args>}}`，
  把 Host 的 `{ok, value}` 或 `{ok:false, error}` 原样作为 `server-response.result` 返回手机。
- 成功后清除待处理与在途标记；Host 随后下发的 `cancel` 按 2.1 转发给其它手机（若该 eventId 曾转发）。
- 手机侧：`DshClient.respondApproval` 用当前 mux generation 的 `clientId` 调用；成功即移除卡片，
  收到 `cancel` 也移除；失败保留卡片并显示错误，可重试或在电脑上处理。

### 2.3 模型目录、当前选择与切换

- **目录（已有）**：`method: "models/catalog"`，无参数；返回
  `{default, routableProviders, groups:[{id,name,models:[{id,name,description,reasoning:{efforts:[{id,name,description}],defaultEffort,minimum}}]}], failures}`，
  手机用 `ModelCatalog` 解析；桌面现有 `allowed()` 与 `publicValue` 已满足。旧 Host 缺目录时手机显示
  「电脑端暂不支持读取模型列表」/「无法读取电脑端模型列表」。
- **当前选择（已有）**：`session/list` 行的 `projections.values.modelSelection` 与
  `session/follow` snapshot 的 `projections.values.modelSelection`（`lastUsed`/`next`），手机取
  `next ?? lastUsed ?? catalog.default`。可选改进：让 `publicValue` 放行持久事件 `model/selection`
  （手机已处理 `ModelSelectedEvent`），这样电脑端改模型时手机无需等重连快照即可更新。
- **切换（需新增放行）**：`method: "session/selectModel"`，`payload.args`：
  ```json
  {
    "request": {
      "sessionId": "<sessionId>",
      "provider": "<provider id>",
      "model": "<model id>",
      "reasoningEffort": "<可选，模型支持时携带>"
    }
  }
  ```
  - 桌面校验：`args` 只含 `request`；`request` 键只允许 `sessionId`、`provider`、`model`、
    `reasoningEffort`；`sessionId` 为安全标识（字母数字及 `._:-`，1–160）；`provider`/`model`/
    `reasoningEffort` 为非空去空白且无控制字符的字符串（≤200）；只接受手机可见的顶层会话，
    Host 自身仍做账号归属校验。
  - 校验通过后 POST `/api/session/selectModel`（同一 `client-request` 信封，`payload.args` 原样），
    返回 Host 的 `{selected:{provider,model,reasoningEffort?}, defaultSave?}`；Host 报错原样返回。
  - 手机侧：`client.setModelResult` 发送；成功后以 `selected` 更新模型胶囊。若电脑会话尚未创建
    （新会话），手机先记住所选模型，在 `session/create` 后、首次 `session/prompt` 前调用
    `session/selectModel`。桌面拒绝（`METHOD_NOT_ALLOWED`）时手机保留当前选择并提示
    「电脑端暂不支持切换模型」。
- **审批卡命令展示**：DSH `approval/request` 按设计不携带工具参数；手机按 `callId` 从已转发的
  `assistant/message` 的 `tool-call` 片段（`id`/`name`/`arguments`）取到完整命令、`description`、
  `justification`，并结合 `displayReason` 展示。可选改进：`publicValue` 放行经过清洗的持久
  `tool/call` 记录，使审批窗口不在当前 follow 窗口内时仍能显示命令。

## 3. 桌面侧所需改动清单（pengbao-desktop，另一个工作区实施）

1. `src/main/mobile/mobile-conversation.ts`
   - 记录每条链路的 `eventClientId` 与已转发的审批 `eventId` 集合；`receiveMux` 的 `eventsId`
     分支在转发 `ready` 后，按 2.1 转发清洗后的 `approval/request` 瀑布、匹配的 `cancel`
     （以及会话生命周期 `emit`）。
   - `allowed()` 增加 `session/selectModel` 与 `$events/result` 的严格校验（2.2 / 2.3）；
     `call()` 中 `session/selectModel` 走通用 Host 转发并保留 `publicValue` 包装；
     `$events/result` 增加独立分支（clientId / 待处理 eventId / 在途去重 / outcome 白名单），
     转发 `/api/$events/result` 后清理记录。
   - 链路 `close()` 时清空待处理审批、已转发集合与在途标记；审批请求的 `request` 使用显式白名单字段。
2. `src/main/mobile/account-relay.ts`：无需协议改动（`data` 帧内的 `payload` 直接透传）。
3. 桌面测试：覆盖审批瀑布转发、`cancel` 过滤、允许/拒绝回传、伪造 `clientId`/`eventId`/非法
   `outcome` 拒绝、重复应答拒绝；`session/selectModel` 参数校验与转发；`models/catalog` 回归；
   以及不接受 `always` 的 DS Bot `approval-answer` 守卫保持不变。
4. 桌面 UI/其它模块不改：审批卡仍由电脑端照常处理，手机只是同账号的另一个应答端。

## 4. 手机侧实现（本仓）

- `app/lib/pengbao/pengbao_relay.dart`：中继放行表追加 `session/selectModel`、`$events/result`。
- `app/lib/pengbao/pengbao_computer.dart`：读取并缓存桌面 `models/catalog`、跟踪当前选择、切换模型
  （含新会话待应用模型）、跟踪待处理审批与在途决定、按 `callId` 记录工具调用用于审批卡命令。
- `app/lib/ui/pengbao/pengbao_session_approval.dart`：审批卡（工具名、说明、完整命令、完整
  `displayReason`、「拒绝」/「允许一次」、提交中与失败状态）。
- `app/lib/ui/pengbao/pengbao_desktop_model_sheet.dart`：电脑模型选择弹层（渠道、模型卡、思考深度、
  加载/重试/错误）。
- `app/lib/ui/pengbao/pengbao_session_tab.dart`：电脑模式就绪时显示模型胶囊与底部模型键、在输入区上方
  展示审批卡、模型键打开电脑模型弹层。
- 测试：`app/test/pengbao/pengbao_desktop_session_test.dart` 覆盖中继放行、模型目录/切换/新会话选择、
  审批允许/拒绝/取消/拒绝处理与界面卡片，并回归既有 `test/pengbao/`。

## 5. 兼容性与验证

- 桌面未更新时：`models/catalog` 已放行，手机仍能展示当前模型与目录；切换收到
  `METHOD_NOT_ALLOWED` 时提示「电脑端暂不支持切换模型」并保留原选择；审批瀑布不会到达手机，
  手机保持原有会话能力。
- 桌面更新后旧手机：新增的 `$events` item 与 RPC 不被旧手机调用/消费，`DshMux` 忽略未知事件，
  不影响原有 `session/*` 与 `dsBot/*`。
- 验证：
  - `(cd app && flutter analyze)`
  - `(cd app && flutter test test/pengbao/)`
  - `python3 tooling/check_docs_hygiene.py`

## 6. 电脑附件与工作区文件中继（桌面 prod `7237d0b`）

- 放行（手机 `pengbao_relay.dart` 与桌面 `allowed()` 一致）：`session/attachment`、
  `workspaceFiles/stat`、`workspaceFiles/readBytes`。
- `session/attachment`：请求
  `{"request":{"sessionId":"…","attachment":{…}|"attachmentId":"…"}}`，返回
  `{"attachment":{…},"data":"<base64>"}`；桌面整包上限 640 KiB，超出返回
  `workspace-file/too-large`，手机提示「文件过大，无法在手机内打开，请在电脑上查看」。
- `workspaceFiles/stat`：请求 `{"workspaceFileScopeId":"…","path":"…"}`，返回
  `{"absolutePath","version","bytes"}`。
- `workspaceFiles/readBytes`：请求
  `{"workspaceFileScopeId":"…","path":"…","options":{"range":{"offset":0,"length":1048576}}}`，
  返回 `{"data":"<base64>","offset","eof","version","bytes"}`；桌面单窗截到 640 KiB，手机以
  1 MiB 窗循环并按已返回字节数推进 `offset`，直到 `eof`；整文件上限 64 MiB。
- `$events` 的 `ready` 帧带 `host.home`，手机用它推导
  `<home>/attachments/v1/files/<digest[0:2]>/<digest>/<name>` 读取 `FilePart` 附件。
- 手机侧（`pengbao_file_preview.dart`）：附件卡片、工作区文件链接与内联 Markdown 图片都经上述端点取字节；
  离线、不可见、超限、`workspace-file/not-allowed` 与旧桌面 `METHOD_NOT_ALLOWED` 给出明确提示、重试与可复制路径。
- 验证：`app/test/pengbao/pengbao_desktop_session_test.dart` 的回环测试覆盖端点放行、640 KiB 续读、
  `host.home`、`session/attachment` 完整引用回退、内联 Markdown 图片与 too-large 文案。

# 交叉审查与修改循环（设计稿）

状态：第 1 阶段与第 3 阶段已实现，第 2 阶段部分实现（见文末“实现记录”）。目标场景是文字工作：多个 agent 写作，彼此审查，按审查意见修改，在有界的额度内得到更好的稿件。代码任务同样可用。

## 现状与缺口

- 计划允许 `review` 角色和只读审查项，但审查者的最终回复只作为一条消息保存（`EngineAttempts` 中 `attempt.summary`），引擎不读取其中的结论。
- 自动修改只在两处发生：配置的检查命令失败时 `EngineVerification.repair`，以及用户补充消息时 `EngineRecovery.addFollowUpIfNeeded`。审查意见不会产生修改项。
- 文字任务通常没有可执行检查，完成条件落到人工验收“对照任务目标检查交付结果”。
- 每个 worker 都按完整工作单重新阅读仓库，审查轮次没有增量输入，也没有按角色区分强弱模型的预设。

## 目标与非目标

目标：

1. 审查结论结构化，由引擎解析并驱动下一步。
2. 审查与修改交替进行，轮数、无进展和预算都有上限，结果可回看。
3. 有两个以上连接时，审查者与作者使用不同连接，形成真正的交叉检查。
4. 审查和修改只读取本轮差异与未结问题，减少重复阅读的 token。

非目标：不替代最终人工验收；不判断“文笔好坏”的绝对分数；不在本阶段引入多数投票或多审查者合议。

## 循环

```
作者项 ──整合──▶ 审查门 review-1 ──pass──▶ 现有验证流程（含人工验收）
                    │
                  revise
                    ▼
               修改项 revise-1 ──整合──▶ review-2 ──…──▶ 达到上限 → 需要你
```

1. **插入审查门。** 在 `EngineScheduling` 的“全部工作项已整合”分支，紧挨 `addFollowUpIfNeeded` 之前调用新的 `addReviewRoundIfNeeded`。条件：任务的审查策略已启用，且当前集成快照还没有对应的审查记录。审查门由引擎确定性地加入，不依赖规划者是否记得安排审查。
2. **审查项。** `review-N`，角色 `review`，`writeScope` 为空，按现有逻辑以只读模式启动。依赖全部现有项。
3. **解析结论。** 审查项整合时（只读项没有差异，整合只是确认），从 `attempt.summary` 末尾取最后一个 JSON 对象，按下文格式解析。
4. **分支。**
   - `pass`，或只剩 `should`/`nit` 级问题：写入一条通过的审查验证，进入现有验证流程。未结的 `should` 问题显示在成果页。
   - `revise` 且含 `must` 问题：加入 `revise-N` 与 `review-(N+1)`，计划版本加一，与 `addFollowUpIfNeeded` 的做法一致。
   - `blocked`（审查者缺信息、需求矛盾）：`attention(code: "review_blocked")`，把审查者的问题交给用户。
5. **修改项。** `revise-N` 的角色和连接沿用被审查内容的原作者，`writeScope` 取问题涉及路径与原写入范围的交集。输入只包含本轮 `must` 问题与可选的 `should` 问题。
6. **复审。** `review-(N+1)` 只看上一轮审查快照到当前快照的差异，加上一轮的问题清单。要求逐条判定是否已解决，不得重复提出已标记为 `nit` 的问题。

## 审查结论格式

审查工作单要求最终回复以一个 JSON 对象结尾：

```json
{
  "verdict": "pass | revise | blocked",
  "summary": "一句话结论",
  "issues": [
    {
      "id": "R1-3",
      "severity": "must | should | nit",
      "path": "chapters/02.md",
      "anchor": "原文中可定位的短句",
      "problem": "具体问题",
      "suggestion": "修改方向，不必给出全文",
      "resolves": "R1-1"
    }
  ]
}
```

- `anchor` 用于在 `ResultDocuments` 的文字视图里定位到段落；找不到时退回按文件显示。
- `resolves` 只在复审时使用，表示该问题承接上一轮的哪一条。
- 解析失败按 `invalid_plan` 的方式处理：带上错误说明重试一次，仍失败则 `attention(code: "review_protocol")`。不把无法解析的回复当作通过。

## 停止条件

| 条件 | 结果 |
| --- | --- |
| `pass` 或无 `must` 问题 | 进入验证 |
| 审查轮数达到 `maxReviewRounds`（默认 2，上限 4） | `review_budget`，列出未结问题，需要你 |
| 本轮 `must` 问题指纹与上一轮相同（`path + anchor + problem` 归一化后哈希） | `review_no_progress`，需要你 |
| 时限、尝试次数、支出上限 | 沿用现有 `time_budget`、`attempt_budget`、`cost_threshold` |

审查轮次与 `repairCount` 分开计数，命令检查失败的修复不消耗审查轮数。

## 交叉与路由

- 审查者连接：`roles["review"]`。若与作者连接相同且另有可用连接，优先选不同连接；只有一个连接时允许自审，并在成果页注明“同一连接自审”。
- 新增预设“写作·省额度”：起草与修改走用户指定的较便宜连接或模型（`models["writer"]`），审查走较强连接（`models["review"]`）。哪家便宜取决于用户自己的订阅与 key，预设只提供结构，不内置判断。
- 只有一个连接时跳过规划回合，直接用 `PlanRules.single` 加审查门，省一次规划调用。

## 省额度的具体措施

1. **审查只读差异。** 工作单里给出本轮 patch 路径（`markIntegrated` 已为每个集成快照导出 patch）与改动文件列表，`readScope` 收窄到改动文件。首轮审查读完整改动，复审只读增量 patch。
2. **修改只拿问题清单。** 不重复完整需求叙述，只附需求版本号、验收条目和问题。
3. **`nit` 不触发轮次。** 只有 `must` 问题开启新一轮。
4. **按轮显示用量。** 成果页按“起草 / 审查 1 / 修改 1 / 审查 2”汇总 `inputTokens`、`outputTokens` 与已知费用。订阅连接的余额仍为未知，界面照实显示。

要向用户说清楚：与“单个 agent 一次写完”相比，审查循环一定多花调用；能省的是相对于“用户手动反复转发意见、每次让 agent 重读全文”的做法。

## 数据与兼容

- `HubTask` 新增 `reviews: [HubReview]?`（可选，旧记录可解码）。`HubReview` 含 `id`、`round`、`itemID`、`attemptID`、`snapshot`、`baseSnapshot`、`verdict`、`issues`、`fingerprint`、`reviewerProvider`、`authorProviders`。
- 每轮同时写一条 `HubVerification`，名称 `Review · 第 N 轮`，`actor = "review"`，`required = true`，状态为 `passed` 或 `failed`。这样完成判定、成果页和诊断导出都能直接沿用。失败的审查验证不进入 `repair`，由审查循环自己处理。
- `HubConfiguration` 新增 `maxReviewRounds: Int?` 与 `reviewPolicy: String?`（`off | final | each`，首版只做 `off` 和 `final`）。注意 `HubConfiguration.init(from:)` 会拒绝未知字段：新版写入的配置无法被 0.1.0 读取。需要在发行说明中写明，或把这两项放在任务级字段而非共享配置中。
- `WorkMode` 目前只存在于 UI 层的 UserDefaults。审查工作单要按文字/代码选择不同措辞，需要把工作模式移入项目配置，让 `HubKit` 可读。
- 不需要改 SQLite schema 版本：任务以 JSON 存储，新字段为可选。

## 工作单措辞（文字模式）

现有 `brief` 和规划提示是代码语境（接口、写入范围、测试）。文字模式另备一套：

- 作者：目标读者、篇幅、语气、必须保留的事实与引用、禁止改动的段落。
- 审查者：按验收条目逐项检查；区分事实错误、结构问题、表达问题；每条问题给出锚点；不重写全文。
- 修改者：逐条处理 `must` 问题，在最终回复中按问题 ID 说明处理方式，不做清单之外的大改。

## 界面

- 任务详情的进度区按轮显示审查结论与问题数（`WorkspaceProgress`）。
- 成果页文字视图把问题挂在对应段落旁，可按状态（已解决 / 未结 / 用户驳回）筛选（`ResultDocuments`）。
- 用户可以驳回某条问题；驳回写入共享决策（`HubEngine.addDecision`），后续轮次的审查者会在工作单中看到。
- 设置 → 项目：审查轮数（0–4）、是否要求审查者与作者不同连接。

## 测试

- `PlanRulesTests`：审查结论解析，包括多段 JSON、截断、未知 severity。
- `EngineLifecycleTests` 加受控 CLI 夹具：
  - `revise → pass`：两轮后进入验证，计划多出 `revise-1`、`review-2`。
  - 相同 `must` 问题连续两轮：`review_no_progress`。
  - 达到轮数上限：`review_budget`，工作树与问题清单保留。
  - 解析失败两次：`review_protocol`。
  - 暂停、取消、需求修订发生在审查轮中：旧代次的审查结论不得生效。
- `HubSmoke --fixture review`：写作示例仓库，作者与审查者为不同替身 CLI。
- 真实接入：Codex 写、Antigravity 审（以及反过来）各跑一次，记录每轮 token。

## 分阶段

1. **引擎循环**：审查门、结论解析、修改项、停止条件、审查验证记录及测试。完成后即可手动配置使用。
2. **省额度输入**：差异/增量 patch 输入、问题清单输入、写作预设、单连接跳过规划。
3. **界面与文字措辞**：工作模式下沉到 `HubKit`、文字工作单、段落级问题展示、驳回问题。

## 待定问题

- 规划者自己安排的 `review` 项与引擎插入的审查门是否合并？倾向：有审查门时，规划提示不再安排最终审查项，只允许中间的只读审查。
- 多作者并行时，修改项按问题路径拆给各自作者，还是交给一个修改者统一处理？倾向按路径拆，路径重叠时串行。
- 是否允许 `pass` 但带 `should` 问题时自动再修一轮？倾向不自动，交给用户在成果页一键发起。

## 实现记录

已实现：

- 引擎：`EngineReview.swift`（审查门、裁决、修改项、停止条件、驳回/恢复意见），结论解析与工作单在 `Review.swift`。
- 审查门在“全部工作项已整合”分支、`addFollowUpIfNeeded` 之前调用。`revise` 时只加入 `revise-N`；它整合后快照变化，审查门自然加入 `review-(N+1)`。修改没有产生改动时判为 `review_no_progress`。
- 停在 `review_budget`、`review_no_progress`、`review_blocked` 后，用户选择继续即进入现有验证流程（该轮记为 `escalated`，不再重复提醒）。
- 解析失败：带错误说明重审一次，不占用 `maxRetries`；再失败为 `review_protocol`。
- 通过的审查记为 `Review · Round N` 验证并计入完成判定；未通过的审查验证留在旧快照上，不进入 `repair`。审查通过后，命令检查失败引起的修复不再触发新一轮审查。
- 交叉：`roles["review"]`，其次 `lead`；与作者连接相同且另有连接时换用其他连接；自审时在进度与成果页注明。
- 复审工作单给出 `git diff <上轮快照> <当前快照>`，首轮给出完整补丁路径和改动文件；修改工作单只含问题清单、需求版本和验收条目。
- 界面：进度时间线显示每轮结论与问题数；成果页新增“审查”分区（按阶段的 token 用量、每轮卡片、问题状态、驳回/恢复）；文字视图在页边显示批注，并高亮锚点原文。
- 测试：`EngineLifecycleTests` 四个审查循环用例，`PlanRulesTests` 三个解析用例，`HubSmoke --fixture review`（Codex 写、Antigravity 审）。

与设计稿的差异：

- 设置没有放进 `HubConfiguration`（其严格解码会让旧版本读不了配置）。项目级为 `HubProject.reviewRounds / crossReview / workMode`，任务创建时复制到 `HubTask.reviewRounds / crossReview`。默认关闭。
- 驳回意见直接写入 `task.decisions` 并标记该问题，不经过 `HubEngine.addDecision`：后者会升需求版本并重新规划，代价过大。
- 工作模式已从界面偏好移到 `HubProject.workMode`；旧偏好在项目首次保存前仍被读取。

未做：

- “写作·省额度”预设（`models["writer"]`）。
- 审查者 `readScope` 收窄到改动文件（目前仍为 `.`，靠工作单里的 diff 命令引导）。
- 真实接入的双向交叉审查记录。
- `HubSmoke` 中暂停、取消、需求修订发生在审查轮中的专门用例（代次校验沿用现有逻辑，未单独覆盖）。

## 实测结果（2026-11-28，见 `docs/evaluation/review-loop-quota.md`）

由 Codex 用真实 CLI 跑了 30 次启动（Codex 写，Antigravity 审）。结论：**默认流程的额度节省尚未得到验证，并发现一个阻断问题。**

- **阻断：Antigravity 审查在真实环境中从未成功。** 只读适配器拒绝 `command(*)`，而复审工作单要求运行 `git diff`，补丁又放在工作树之外；被拒的工具调用被解析成 `permission` 失败，整轮审查失败。四个双连接试点全部停在首审。
- **修改阶段的收窄在长稿上有效：** 同一个错误，长稿修改加复审 B 比全文转发 C 少 42,655 token（−26.53%），全部来自修改阶段（−34.07%）；短稿修改反而多 26,622（+32.32%），因为 B 的修改者分三次读文件，多了工具往返。
- **复审收窄没有生效：** diff 被拒后审查者读了全文，长稿复审 B 比 C 多 2,887。
- **规划调用很贵：** 双连接时规划花 53k–59k token，占短稿 B 总量的约 37%。
- **质量增益为 0 项：** 预置错误在起草阶段就都被改对，实验有天花板，没能测出审查的价值。
- token 主要来自缓存输入的重复发送，工具往返次数是最大的驱动因素。

下一步按优先级：
1. ~~Hub 自己生成增量差异并内嵌进审查工作单~~（已完成）：首轮内嵌“基线 → 当前快照”的完整差异，复审内嵌“上轮快照 → 当前快照”，超过 48,000 字符时截断并列出文件；工作单明确禁止运行命令。只读审查中有工具被拒、但 CLI 正常结束且结论可解析时，采用结论并记 `review.tool_denied` 事件。
2. ~~单作者写作任务跳过规划调用~~（已完成）：开启审查门且项目为文字模式（或自动模式下仓库全是文稿）时，直接用单项计划，由负责人撰写、另一连接审查。
3. 修改工作单内嵌问题所在段落，减少读文件往返。
4. 重测：换一个起草阶段会漏掉错误的种子，关键单元重复 3 次。

# 九项协作功能验收（2026-11-30）

需求见 [开发说明](../claude-workflow-development-prompt.txt)。起点 `0d90e76`，实现提交 `c12ca3f`、`78c2cb9`、`7a3c535`、`63724b9`、`223ce7a`、`9eabfe6` 及本文所在提交。原始记录在 [workflow-acceptance-data/](workflow-acceptance-data/)。

**结论**：九项都已实现。P0 两项和 P1-5、P2 三项有真实客户端运行记录。P1-6 实测**没有**省下输入 token。真实验收中暴露并修复了 5 个问题，见文末。仍需你配合的事项也列在文末。

## 环境与证据链

- 桌面端：开发版签名副本，单独的数据目录和 bundle ID（`org.agenthub.desktop.acceptance`），与日常数据隔离。CLI 为 codex-cli 0.170.0、agy 1.5.20，两家都用订阅登录。
- 示例项目：临时 Git 仓库。`server/app.py` 的 `/api/message` 初始返回 501，`web/index.html` 只有占位文字。后端步骤检查用 [`server/check.py`](workflow-acceptance-data/seed-check.py)，整体检查用 [`tests/e2e.py`](workflow-acceptance-data/seed-e2e.py)。
- 外部入口：`AgentHubMCP`（stdio MCP 服务器）转发到桌面端的本机套接字。
- 三个真实任务（字段见 [tasks.json](workflow-acceptance-data/tasks.json)）：

| 任务 | 发起对话 | 关键尝试与提交 | 终态 |
|---|---|---|---|
| `FAE720C5…` | Codex 对话 `01a22b46…` | 后端 `FF01E2EB`→`d873987`，前端 `527DB4ED`，联调 `55C1D9C2`，终审 `A5AB0917`；交付 `5797a6c` | 检查和独立终审都通过，等待 4 项人工验收 |
| `6F34801C…` | 同一 Codex 对话（第一次派单） | 后端 `9A6C2784` 步骤检查失败，`BAC2E320`→`0f14a21` 通过；联调 `5BCA7353`；交付 `5a6d93c` | 终稿待确认，整体检查受阻（预设早于回环修复） |
| `524D06D0…` | Antigravity 对话 `3fde7e9f…` | 规划 `3E4D45E8`，后端 `5F3C7AE6` | 我重启 Hub 时中断，`resume_required` |

标注说明：**真实**指真实 CLI 和订阅调用。**离线**指 XCTest 加 shell 替身，不调用模型。**未验证**指本次没有实际观察到。

## 九行验收表

| # | 项目 | 状态 | 实际操作或命令 | 观察结果 | 证据 |
|---|---|---|---|---|---|
| 1 | 从已有对话派单并取回结果 | **完成（真实，Codex 与 Antigravity）** | Codex：先用 `codex exec` 开对话，再 `codex exec resume 01a22b46… "用 Web Fullstack 预设做这个任务…"`，用 `-c mcp_servers.agenthub.*` 为单次运行挂载入口。Antigravity：`agy mcp add agenthub …` 后，`agy -r 3fde7e9f… --settings '{"permissions":{"allow":["mcp(agenthub/…)"]}}' -p "…"`。离线：`DispatchTests` 共 6 项 | Codex 对话调用派单 1 次、等待 18 次。它拿回了任务 ID、分支、提交 `5797a6c`、改动文件、检查与终审结论，以及具体阻塞原因（4 项人工验收）。第一次派单的阻塞原因“前端读取 `SKILL.md` 被拒”也原样带回。Antigravity 对话在对话内列出预设、派出 `524D06D0`，带回了 `resume_required` 原因和续做提示。重复请求只建一个任务：离线验证（Socket 与 MCP 两条路径各一次）。真实对话没有重复投递。3 个任务都出现在 Hub，来源字段分别记为 `codex-mcp-client` 和 `antigravity` + 对话 ID | [conversations/](workflow-acceptance-data/conversations/)，`codex-4.jsonl`，`agy-4.json` |
| 2 | 终审绑定实际交付版本 | **完成（真实 + 离线）**；人工确认在真实环境中**未验证** | 离线：`testFinalReviewWithRoundsLeftReviewsTheLastCommit`（首审期间追加修改、上限 2 轮）、`…OutOfRoundsWaitsForConfirmationOnTheNewSnapshot`（上限 1 轮）、`testCheckRepairAfterAPassingFinalReviewIsReviewedAgain`、`testUnchangedDeliveryAfterAPassingFinalReviewCompletesDirectly`、`testIndependentFinalReviewerDiffersFromTheFinalChangesAuthor` | 离线：上限 2 轮时第二轮审到最终提交；上限 1 轮时停在 `final_review_unconfirmed`（终稿待确认），保留旧审查提交，人工确认记在新快照上才完成；检查修复改变内容后会重审；内容未变时直接完成。真实：`FAE720C5` 由 Astra 在终稿 `5797a6c` 上审查通过，作者都是 Sol 或 Hydrogen。`6F34801C` 因预设没有与作者分离的审查者，停在“终稿确认：当前交付 5a6d93c… 没有审查记录。没有与终稿作者分离的审查者” | `tasks.json` 中的 `reviews`、`verifications` |
| 3 | 保存和执行完整工作流预设 | **完成（真实执行 + 离线）**；改动同名预设、旧模板建任务、桌面派单在真实环境中**未验证** | 内置 Web Fullstack v1：Planner Sol/medium，后端与联调 Sol，前端 Hydrogen-High，终审 Astra/high（独立，2 轮），步骤检查、整体检查、回环检查。设置页“工作流预设”分组。离线：`testPresetVersionsAndStartedTasksKeepTheirVersion`、`testPresetRunsPlanner…` | 3 个真实任务都冻结了 `Web Fullstack v1`，都先跑 Planner，计划步骤 ID、角色和范围与预设一致。Hub 重启 3 次后，任务仍显示所用版本。离线：内容相同时保存不升版本，内容变化升到 v2，已开始的任务仍是 v1。设置页截图中预设与“应用模板”并存 | [settings-presets.png](../images/workflow/settings-presets.png) |
| 4 | 派发前预览任务包 | **完成（真实入口 + 离线）**；桌面预览面板**未截图** | `agenthub_preview_task`（真实桌面端、脚本客户端）。离线：`testPreviewStartsNothingAndDispatchRunsWhatItShowed` | 真实：预览返回目标、Planner、3 个步骤（执行者/模型/强度/依赖/范围/步骤检查）、整体检查、终审规则、“运行时决定”两项和 digest，没有创建任务，仓库无改动（用路径指定的项目会被登记）。离线：预览后任务数为 0；改写入范围后差异列表为 `写结果 写入范围：. → result.txt`；用旧 digest 派单被拒；派单后逐字段比较静态配置一致 | `DispatchTests` |
| 5 | 每一步的验收条件 | **完成（真实 + 离线）** | 真实：`6F34801C` 后端步骤检查 `python3 server/check.py`。离线：`testPresetRunsPlannerParallelStepsAndHoldsIntegrationUntilTheBackendCheckPasses`（后端先返回 wrong）。最终用浏览器打开交付页面 | 真实：后端在 `2d52887` 上检查失败（退出码 1，记录命令与输出），收到 NACK“退回：步骤…验收未通过”。后端在自己的工作树上继续，新提交 `0f14a21` 通过，联调才启动。前端成果保留，没有重做。`FAE720C5` 后端在 `d873987` 上一次通过。最终在 `5797a6c` 上：`GET /api/message` 返回 200、`application/json`、`{"message": "ready"}`；页面只请求 `/api/message`，`#message` 显示 ready | `tasks.json`，[flow-blocked-frontend.png](../images/workflow/flow-blocked-frontend.png) |
| 6 | 交接只发本轮指令 | **已实现；节省未验证（实测反而更多）** | 离线：`testEachWorkOrderCarriesOnlyItsStepsFollowUpsAndUpstreamReferences`、`testFullHandoffStaysAvailableForComparison`。真实 A/B：用 `workorders` 诊断接口重建 `FAE720C5` 联调步骤的新旧工作单，在同一输入快照 `5797a6c` 的两份副本上各跑一次 Codex Sol/medium | 离线：两个角色各自只收到发给自己的补充（带编号和接收对象），能看到任务 ID、需求版本和上游提交引用，补充消息全部处理。真实（各 1 次）：工作单 2,228 vs 4,335 字节（−48.6%）。总输入 325,747 vs 228,539（**+42.5%**），未缓存输入 24,947 vs 27,707（−10.0%），输出 2,888 vs 1,841，执行命令 13 vs 9，读文件类命令 4 vs 5。两份结果的 `check.py` 和 `e2e.py` 都通过。按标准不记为“已验证节省” | [handoff-ab/](workflow-acceptance-data/handoff-ab/) |
| 7 | 二维工作流泳道 | **完成（真实界面 + 离线）**；后端阻塞截图来自前端阻塞场景 | 任务页“流程”标签。离线：`testLanesShowParallelBranchesTheBlockedStepAndTheJoin` | 真实截图：Planner/Hub、Antigravity、Codex、验收四列，规划分出前端和后端，汇合到联调，再到整体验收。前端为“阻塞”，联调为“等待上游”。重试后状态更新，Hub 重启后与记录一致。离线：后端失败时显示阻塞，联调等待，并行分支同一行 | [flow-blocked-frontend.png](../images/workflow/flow-blocked-frontend.png) |
| 8 | 跨 agent 派发回执 | **完成（真实 + 离线）** | 真实任务的回执表。离线：`testReceiptsTracePendingAckDoneRetriesAndAfterRestart`、`testRefusalIsANackWithTheRealReasonAndNoAck` | 真实链路：`codex-mcp-client → Hub` SYN，Hub ACK“已创建任务 6F34…”，`Hub → 负责人·Codex` SYN，CLI 开始会话时 ACK，DONE，`Planner → 前端·Antigravity` SYN/ACK，NACK 原因“read_file 需要权限…SKILL.md”。重试的 SYN 写明“接替尝试 9A6C2784”。`6F34801C` 共 SYN 8、ACK 8、DONE 5、NACK 3，重启 3 次后仍在。离线：确认前保持“待确认”；鉴权失败只有 SYN+NACK，原因为身份验证；释放后重新打开库仍能读到 | `tasks.json` 中的 `receipts`，截图同上 |
| 9 | 跨任务 Token 统计 | **完成（真实界面 + 离线）** | 菜单“导航 → 跨任务用量”（⇧⌘U）。离线：`testUsageOverviewMatchesItsRowsAndIgnoresRepeats` | 离线：Codex 100/20，Gemini 60/10 与重试 40/5，另有 1 次用量未知 → 已知 200 入、35 出，未知 1 次单列。模型小计、任务小计、排行与明细一致；同一终态事件解码两次仍是 100。真实：窗口按任务列出已知 722,598 入、7,292 出、11 次尝试、4 次用量未知，可展开到尝试并跳回任务 | [usage-overview.png](../images/workflow/usage-overview.png) |

## 真实运行暴露并已修复的问题

1. **Antigravity 读取用户自己的全局技能被拒**：前端步骤读 `~/.agents/skills/…/SKILL.md` 时被无头模式拒绝。修复为只读放行已存在的用户技能目录。
2. **加入读规则后，工作区读取也被拒**：一旦列出 `read_file` 规则，Antigravity 要求所有读取都有匹配规则。修复为同时列出工作区的两种路径写法。
3. **检查沙盒完全禁止联网**：自己启动本地服务器的 Web 检查因此失败。修复为预设显式开启后只放行 localhost。默认仍禁止联网，因为放行回环也能访问本机代理等服务。
4. **阻塞原因可能为空**：现在至少返回阻塞类型。
5. **预设审查者的推理强度没有生效**：现在会使用预设中的设置。

## 已知限制

- **Codex**：非交互运行时，MCP 工具调用需要审批，默认会被拒。需为 agenthub 设置 `default_tools_approval_mode="approve"`（本次只对单次运行设置），或在交互界面中批准。
- **Antigravity**：`--settings` 不接受 `mcpServers`，只能用 `agy mcp add` 注册（已按你的选择保留，目前指向自动探测正常的 Hub）。工具权限需要 `permissions.allow` 中的 `mcp(agenthub/<tool>)` 规则；本次只在单次会话中加入。`--mode auto` 对这个账号不可用。
- **DeepSeek Harness**：没有作为发起端测试，本机没有保存 API key。
- **其他 MCP 客户端**：未逐一实测。入口是标准 stdio MCP（`initialize`、`tools/list`、`tools/call`），离线测试按 MCP 协议驱动通过。
- 一次 `wait` 调用碰上 Hub 重启，返回“没有返回结果（超时或连接已关闭）”。下一次调用恢复正常。

## 需要你配合的验收项

1. 在 Hub 中逐项确认 `FAE720C5` 的 4 项人工验收。我实测的结果是：接口返回 200、JSON 为 `{"message":"ready"}`，页面显示 ready。确认后任务会在快照 `5797a6c` 上完成，Codex 对话再调用一次等待工具即可拿到最终结果。
2. `6F34801C` 和 `524D06D0` 用的是修复前的预设，可以直接取消；也可以续做 `524D06D0`，观察 Antigravity 对话拿回最终结果。
3. 在“设置 → 团队与预算 → 工作流预设”中修改一次同名预设（例如某一步的写入范围），重启后从桌面和外部对话各派一单，核对两边版本一致；再用一份旧团队模板建任务。
4. 在新建任务表单中点“预览任务包”，修改写入范围后点“按修改重新预览”，确认差异列表和正式派发结果。

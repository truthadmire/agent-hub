# 工作交接：交叉审查、省额度与自动方案

> **用途**：上下文被压缩、或新开会话时，先读这份文件，再动手。
> **维护**：每完成一步（提交、开跑、拿到报告、用户做出决定），就更新“当前状态”和“下一步”两节。只写事实；推测要标成推测。
> 最后更新：2026-12-08（界面整理、内存优化、论文额度实测、按任务占比选作者，见第 18–21 节）

## 1. 用户要什么

- **最终目标**：Agent Hub 自动识别工作场景，自己决定谁写、谁审、用哪个模型、审几轮，并说明理由。最好的情况是 **Codex 和 Antigravity 两份订阅额度都更省，同时交付质量更好**。
- **证据要求**：凡是声称“省额度”，都要有真实运行的量化证据（token、按官方费率加权的成本、质量分），不能靠推理。
- **UI 要求**：用户的 “Clarity” 设计系统（蓝色只用于可点击元素、表面分层、胶囊按钮、不用左边框卡片、静态卡片无阴影）。用户明确嫌之前的 UI 丑。
- **语言**：和用户用中文交流。
- **评测编排用 Sol**：`gpt-6.2-sol`，reasoning medium。

## 2. 硬性约束

- 在分支 `review-loop-clarity` 上工作。**不要推送**。提交只在完成一个明确步骤时做，提交信息末尾加 Co-Authored-By 行。
- 不使用付费 API key。不修改 `~/.codex`、Antigravity 或系统的配置与凭据。
- 实验数据放在 `$TMPDIR` 下新建的目录，不碰用户真实的 Agent Hub 数据目录。
- **真实 CLI 启动只能从我自己的 shell 发起**：
  - Codex 在 `codex exec` 沙箱里时，Antigravity 的 `--sandbox` 嵌套 `sandbox-exec` 会失败（`sandbox_apply: Operation not permitted`）；
  - 所以 Codex 只负责写脚本、做干跑、分析数据，不启动真实 CLI。
- Codex 只能以 `workspace-write` 运行。`danger-full-access` 会被权限分类器拒绝。
- 前台 `sleep` 会被拦截。要等待时，用后台的 until 循环或 Monitor。
- 桌面 UI 测试需要 ABC 输入法；中文拼音输入法会改写键入的文字。

## 3. 怎么调用 Codex

在仓库根目录运行：

```sh
S=/private/tmp/claude-502/-Users-jasonchen-Movies-Agent-co-op/c187801a-6ee1-44f5-a8ae-b6fe56f8d9da/scratchpad   # 会话草稿目录，重启后可能被清空
nohup codex exec -m gpt-6.2-sol -c model_reasoning_effort='"medium"' -C "$PWD" -s workspace-write --add-dir "$TMPDIR" - < docs/evaluation/<任务>.md > $S/codex-<名字>.log 2>&1 &
```

每轮固定三步：

1. 我写 `docs/evaluation/stageN-prepare-prompt.md`，Codex 准备脚本并做干跑；
2. 我审查脚本，然后在沙箱外运行 `scripts/eval/stageN-run.sh`；
3. 我写 `stageN-report-prompt.md`，Codex 分析数据，写出 `stageN-*.md`。

我读完报告后再决定下一步。

## 4. 提交记录（都在 `review-loop-clarity` 上；截至 `4ca4cda` 已推送）

| 提交 | 内容 |
|---|---|
| `b4516ac` | 引擎交叉审查循环（`EngineReview.swift`、`Review.swift`） |
| `eb3b9ea` | 按 Clarity 重做桌面 UI |
| `e2612cb` | 只读审查可用：差异内嵌进工作单，容忍被拒的工具调用；写作审查跳过规划 |
| `a8da293` | 写作·省额度搭配；按大小选择差异或全文 |
| `40b9642` | `reviewerRevises`：审查者直接改定 |
| `403bff7` | 审查工作单内嵌任务点名的来源文件（`.md`/`.txt`，最多 8 个，24k 字符） |
| `0ae5472` → `283d745` | Antigravity 可信目录同时登记两种路径写法。第一次修复无效，`283d745` 改用 `realpath` 后生效 |
| `2494c5e` | Codex 中途重连（“Reconnecting N/M”，N < M）只记诊断，不判失败 |
| `5c478aa` | economy-pair、第 1、2 阶段的评测数据和报告 |
| `fffd03a` | **代码任务先跑命令检查和修复，通过后才审查**；代码审查工作单附检查结果，允许审查者打开差异之外的文件 |
| `ffa44ef` | 检查点和 status 忽略解释器缓存（`__pycache__`、`*.pyc` 等），避免作者运行 Python 后被判越界写入 |
| `02f6aff` | 检查失败后的修复跳过 `review` 角色的工作项，交回最近的作者（审查者改定后，修复由便宜作者做） |

## 5. 关键设计（已实现）

- **审查门的位置**：
  - 文字任务：所有工作项整合后、补充消息之前进入审查门；
  - 代码任务（有命令检查时）：先由验证器跑检查，检查失败则安排 `repair-N`，检查通过后由验证器安排审查。实现在 `reviewFollowsChecks` 和 `reviewWaitsForChecks`。
- **审查与修改的工作项**：
  - 审查项 `review-N` 只读，`writeScope` 为空；
  - 结论取审查回复里最后一个 JSON 对象；
  - 修改项 `revise-N` 交回原作者。开启 `reviewerRevises` 时，由审查者用自己的连接和模型改定，改定后不再复审。
- **停止码**：
  - `review_budget`：轮数用完；
  - `review_no_progress`：必改问题的指纹与上一轮相同；
  - `review_blocked`：审查者需要补充信息；
  - `review_protocol`：回复无法解析，先重试一次。
  - 通过的审查记为验证项 “Review · Round N”。
- **设置存放位置**：设置放在 `HubProject` 和 `HubTask` 上（`reviewRounds`、`crossReview`、`reviewerRevises`、`workMode`），**不放在 `HubConfiguration`**，因为它的严格解码会让旧版本读不了。
- **规划规则**：
  - 只有一个连接时，单作者，不规划；
  - 写作任务开了审查时，跳过规划；
  - **代码任务在两个连接下会触发规划者**，一次规划约花 5.3 万到 5.9 万 token。
- **Antigravity 适配器**：
  - 写作和修改：`--sandbox --mode accept-edits`，`toolPermission` 设为 `proceed-in-sandbox`；
  - 只读审查：`plan` 模式，拒绝表加上 `command(*)` 和 `write_file(*)`，仍可用 `read_file`。

## 6. 实测结论

报告都在 `docs/evaluation/`。成本口径：Codex 按 OpenAI 额外 credits 费率，Antigravity 按 Google API 美元单价，两家分开列；套餐内的实际扣减未知。

**模型档位与费率**（每百万 token：未缓存输入 / 缓存输入 / 输出）：

| 连接 | 档位 | 模型 | 费率 |
|---|---|---|---|
| Codex | 便宜 | `gpt-6-luna` | 2.5 / 0.25 / 12.5 credits |
| Codex | 中档（默认） | `gpt-6.2-sol` | 50 / 2.5 / 250 credits |
| Codex | 强档 | `gpt-6.2-astra` | 200 / 10 / 1000 credits |
| Antigravity | 便宜 | `gemini-4-hydrogen-high` | 1.5 / 0.075 / 7.5 美元 |
| Antigravity | 中档 | `gemini-4-neon-high` | 3 / 0.15 / 15 美元 |
| Antigravity | 旗舰 | `gemini-4-carbon-medium` | 2 / 0.1 / 10 美元；12 月 1 日起 4 / 0.2 / 20 |

**长稿写作**：3,768 字，34 处预置错误，26 个对照字段。

- **单写**：
  - Astra 34/34，用 9.1 万 token，约 5.02 credits；
  - Sol 34/34，用 17.9 万 token，约 2.32 credits；
  - Luna 约 32/34，用 34.3 万 token，约 0.24 credits。它 token 用得多，质量较差；
  - Hydrogen、Neon、Carbon 都是 34/34，每篇约 0.39、0.85、0.77 美元。
- **economy-pair**（Luna 写、Astra 审，审查没有拿到来源）：83/102，找回 0/18，5.12 credits。这一组是反例。
- **第 2 阶段**（`stage2-combos.md`，40 次启动，审查附上了来源）：
  - 起草稿已经正确时，审查是纯开销：C3（Hydrogen 写、Carbon 审）没有找回任何一处，成本多 65%。
  - Luna 的有错初稿：
    - C2（Carbon 审、Luna 改、Carbon 复审）找回 21/21，没有改坏，每篇约 0.34 credits 加 0.45 美元；
    - C1（Astra 改定）同样 21/21，但要 8.9 credits。
  - 强审查会在满分稿上挑格式问题（例如引号），作为必改项就会触发整篇修改。这类格式问题应该交给程序检查。
- **自动方案 v1 草案**，来自第 2 阶段，代码任务待验证：
  1. 一个便宜但够好的作者单写，Sol 或 Hydrogen；
  2. 先做不花模型额度的确定性检查；
  3. 检查通过就不审查；
  4. 发现问题时，升级为跨家强模型审查，加便宜模型修改；
  5. 数据不足的场景，保守默认：单作者、不审查。

## 7. 当前状态：第 3 阶段（代码任务）

用户选择了“先测代码任务”，测完再实现自动方案。

- **准备任务**：`docs/evaluation/stage3-prepare-prompt.md`，未提交。
  - 第一次准备时，Codex 报告阻断：K3 改定后的修复会落到 Astra。已由 `02f6aff` 修复；
  - 第二次准备合并了原任务和 `stage3-resume-prompt.md`，已完成。种子 8 个模块、1,037 行；校准结果：种子 0/14、对照 30/30，参考解 14/14、对照 30/30；替身干跑 14 篇、30 次启动，退出码 0。
  - 用户已开启 bypass permission，并允许自由调用 Astra；要求全部跑完再汇报。报告阶段改由 Astra 分析。
  - 第一批（`agenthub-quota.stage3.83wxua7n`）因合盖休眠作废：S1 完成（14/14，30/30，1.94 credits），S2 和 L1 被中断，H1 和 H2 在唤醒时报 agy 认证超时（0 token）。导出已移到 `$S/stage3-interrupted-data`。
  - **正式运行（第二批）**：`caffeinate -dimsu ./scripts/eval/stage3-run.sh`，2026-11-29 13:10 左右在后台启动，日志在 `$S/stage3-run.log`。实验目录在日志开头（`$TMPDIR/agenthub-quota.stage3.*`）。中断后可用 `--units` 重跑，并用 `stage3-report.py <实验目录>` 重新导出。
- **测试题**：一个只用 Python 标准库的小型库，主题建议是排班计薪，1,000 到 1,500 行。
  - `ISSUE.md` 有 12 条报告加 2 个功能需求，共 14 处缺陷，行为以 `docs/SPEC.md` 为准；
  - 可见测试只覆盖其中 5 条；
  - 隐藏计分器在 `scripts/eval/code-scorer/`，不放进实验仓库；
  - 参考解在 `scripts/eval/code-seed-solution.patch`。
- **单元**：总启动上限 52 次，顺序为 K0 → K1 → K2 → K3 → K4。

| 单元 | 内容 | 上限 |
|---|---|---:|
| K0 | 单写：Sol ×2、Hydrogen ×2、Luna ×2、Astra ×1 | 18 |
| K1 | 在 K0 的 Luna 终稿上：Carbon 审，Luna 改 | 10 |
| K2 | 在 K0 的 Hydrogen 终稿上：Astra 审，Hydrogen 改 | 10 |
| K3 | 在 K0 的 Luna 终稿上：Astra 直接改定 | 6 |
| K4 | 两个连接，触发规划者拆分：Sol 负责 lead，另一个角色给 Hydrogen | 6 |

- **预期交付物**：
  - `scripts/eval/stage3-run.sh`，支持 `--units`、`--launch-limit`、`--dry-run`；
  - `scripts/eval/stage3-report.py`；
  - `scripts/eval/stage3-plan.json`；
  - `docs/evaluation/stage3-plan.md`。

## 8. 下一步

1. Codex 完成后：
   - 读 `stage3-plan.md`；
   - 审查种子、计分器的校准结果（种子 0/14，参考解满分），以及配对和账本逻辑；
   - 自己跑一遍干跑和 `test_stage2.py` / stage3 的测试；
   - 确认隐藏计分器不在实验仓库里。
2. 在沙箱外运行 `./scripts/eval/stage3-run.sh`，用后台方式等它结束，日志写到 `$S/stage3-run.log`。
3. 写 `stage3-report-prompt.md`，让 Codex 导出数据并写 `docs/evaluation/stage3-code.md`：质量表、两家分列的成本表、审查找回和误报、规划拆分是否划算，以及对自动方案规则的修正。
4. 读报告，把结论告诉用户，提交数据和报告。然后问用户是否开始实现自动方案 v1：
   - `HubTask.strategy` 及理由；
   - 一个纯函数做决策，配表驱动测试；
   - 新建任务时显示“自动方案”一行；
   - 按连接统计额度压力；
   - 档位映射。

## 9. 已知的坑

- Hydrogen 曾把工作树路径里的 UUID 抄错，读到工作区外的文件后被拒。不要把这类错误当成权限配置问题。
- `resolvingSymlinksInPath` 会去掉 `/private` 前缀，要用 `realpath`。
- 构建 `.app` 前要先删掉旧包（`rebuild.sh`），否则会报 “Bundle already exists”。
- 桌面 UI 测试的 `Capture` 按 “Title – subtitle” 匹配窗口标题。
- `swift test` 全量要两分钟以上，用后台方式运行。

## 10. 相关文件

- 设计：`docs/architecture/review-loop.md`、`docs/architecture/auto-strategy.md`
- 评测：`docs/evaluation/`。每阶段有对应的 `*-prompt.md`、报告和 `*-data/`。
- 驱动：`scripts/eval/`（`stage2_run.py`、`stage2_report.py`、`QuotaEngine.swift`、`quota_capture.py`）


## 第 3 阶段进展（2026-11-29 14:00 后）

- **批次 A**（`agenthub-quota.stage3.3_gw7vog`，导出在 `docs/evaluation/stage3-data/`）：20 次启动，退出码 2。
  - K0：Sol ×2、Luna L1、Astra 都是 14/14，Luna L2 13/14，Hydrogen H2 14/14。
  - H1 失败：Hydrogen 把绝对路径抄错（漏了 `T/agenthub-quota…` 一段），写入被拒。
  - K1：Carbon 审查两轮后停在 `review_budget`。L2 从 13 升到 14，L1 保持 14。
  - K2-H2：修改时 Hydrogen 运行了 python，生成 `.pyc`，被判 `write_scope`。已由 `ffa44ef` 修复。
  - K3：Astra 改定，L2 从 13 升到 14，每篇约 10 credits。
  - K4：规划出的只读 contract 项被测试脚本拒绝（“unexpected Codex sandbox”）。脚本已修。
  - 多数作者改了 `tests/test_ledger.py`，计分器标为 `visible_test_changed`。要在报告里区分“新增测试”和“改弱测试”。
- **批次 B**（`--runs K0-H1,K0-H2,K2-H1,K2-H2,K4-S1`，导出在 `docs/evaluation/stage3b-data/`）：12 次启动。Hydrogen 两篇都是 14/14；K2 两篇 14 → 14，没有增益，Astra 审查每篇约 4.9 到 11 credits；K4 拆成 5 项，0 冲突，14/14，但用了 6.61 credits 加 1.10 美元，约为 Sol 单写的 2 倍，最后停在 `manual_acceptance`。
- **报告已完成**：`docs/evaluation/stage3-code.md`（由 Astra 分析），末尾有“自动方案规则 v1（文字＋代码）”决策表。
- **结论**：
  - 代码任务上，好的单作者（Sol、Hydrogen、Astra）一次就满分；
  - 审查只在漏项稿（Luna L2 的 06:00 夜班边界）上找回 1 项。K1 找回的同时引入了一处双 BOM 回归；K3 找回且完整，但每篇约 10 credits；
  - 16 条审查意见只有 2 条命中，14 条是测试缺口或计分外的问题；
  - 规划拆分不划算；
  - 原测试 0 次被删除或改弱，`visible_test_changed` 是误报（新增导入或类也会触发）。
- **下一步**：问用户是否开始实现自动方案 v1，以 stage3-code.md 末尾的决策表为准。


## 11. 自动方案 v1（2026-11-29，用户选择“开始实现”）

- 代码：`Sources/HubKit/Strategy.swift`（档位映射 `ModelTiers`、用量 `StrategyRules.usage`、纯函数 `StrategyRules.decide`、`RepositoryFacts`、`StrategyRules.signals/apply`）。`HubTask.strategy` 为可选字段。
- 引擎：`EngineScheduling.advance` 在 `strategy.skipsPlanning` 时跳过规划；`dispatch` 在作者回退到别的连接时不沿用为原连接挑的模型；`PlanRules.single` 在 `boundaryTests` 时要求补边界测试。`plansSingleAuthor` 改用 `HubWorkMode.detect`。
- 界面：`BoardNewTask` 的“自动方案 / 手动方案”一行和“为什么这样安排”；`ResultView` 的方案胶囊（悬停看理由与实际 token）。`HubController.createTask(reviewRounds: nil)` 表示自动方案。
- 测试：`StrategyRulesTests`（17 行决策表＋档位、用量、旧数据解码），`EngineLifecycleTests.testAutomaticPlanSkipsPlanningWithTwoConnectionsAndUsesChosenModel`。
- 设计稿 `docs/architecture/auto-strategy.md` 已加“v1 实现”一节，列出未实现项（检查修复用尽后的自动升级复核、额度阈值与轮换）。

## 12. 实测、额度与上下文显示、升级（2026-11-29，用户：“跑一次实测，记录额度消耗。接下来做各模型上下文显示和额度显示。然后按照你的计划继续”）

- **实测**：`docs/evaluation/auto-v1-realrun.md`。开发版隔离数据目录（`$TMPDIR/agenthub-ui.strategy.SW4Q`），自动方案选 Sol 单写：1 次调用、约 3.57 credits、14/14、30/30、0 违规；Codex 7 天额度 75% → 75%（不到 1 个百分点）。
- **额度来源**：Codex 会话日志的 `token_count` 事件（`rate_limits`、`model_context_window`、`last_token_usage`），只读，`Sources/HubProviders/ProviderQuota.swift`。当时以为 Antigravity CLI 没有额度信息（只查了 `agy models`、日志、事件），**这是错的**，见第 14 节。它的 `step_update.usage` 可算上下文（input＋cache_read）。
- **新字段**：`HubAttempt.context`、`HubAttempt.quota`；`HubStrategy.escalationProvider/Model`；`StrategySignals.quota`。
- **引擎修正**：已收到的审查结论即使检查未过也会处理（`reviewWaitsForChecks`）；审查者改定时，最后一轮的 revise 也允许改定（之前会直接报 `review_budget`）。
- **界面**：侧栏底部 Codex 剩余额度；连接设置“账号额度”；协作页上下文用量条；执行记录里的上下文、token、额度。

## 13. 升级路径真实运行（2026-11-29，用户：“继续”）

- **脚本**：`scripts/eval/auto_escalation_run.py`（`--dry-run` 用 `escalation_fixture.py` 替身）。从第 3 阶段 A 批 K0-L2 的 Luna 稿开始，加内联验收命令（`escalation_acceptance.py`，06:00 边界），自动修复 0 次。`QuotaEngine.swift` 新增可选的 `maxRepairs`、`autoPlan`。
- **结果**：`docs/evaluation/auto-v1-escalation.md`。Astra 审查＋改定 2 次调用，约 8.67 credits，13 → 14/14、30/30，Codex 7 天额度 76% → 76%。
- **引擎修正**：审查指令附上失败检查的命令和输出末尾（`ReviewRules.reviewerPrompt(failures:)`）。额度重置时间固定用中文格式（之前随进程区域设置，测试框架里显示成英文）。
- **隐私**：会话日志含账号 ID，导出只保留 `token_count` 事件（`token-counts.json`）。
- **未做**：两家都有余量时的作者轮换（仍缺 Antigravity 额度数据）。

## 14. Antigravity 额度接入与作者轮换（2026-11-29，用户：“为什么拿不到antigravity额度数据？”→“接进去”）

- **之前的误判**：只查了 `agy models`、本机日志和事件流。`agy changelog` 写明 1.1.11 起 `agy -p "/usage"`（还有 `/quota`、`/credits`）在非交互模式下直接返回，不启动模型、不耗额度、不留会话。实测返回 `num_turns 0`、token 全 0。
- **数据形状**：`command.data.groups[].buckets[]`，`id` 形如 `gemini-weekly`、`gemini-5h`、`3p-weekly`、`3p-5h`；`remaining_fraction` 是小数；`reset_time` 为 UTC，没用过的组报 1970。当日读数：Gemini 7 天剩 78.64%（12 月 3 日 15:15 UTC 重置），Claude/GPT 组未使用。
- **代码**：`AntigravityUsage`（`ProviderQuota.swift`，解析＋在临时目录运行）；`QuotaWindow.group`；`ProviderQuota.scoped(toModel:)` 只留作者模型所在的组。`HubController.refreshQuotas` 每 5 分钟读一次，连接检测后也读；`EngineAttempts` 在每次 Antigravity 尝试结束时记一份（可算单次消耗）。界面：侧栏底部、“已连接”上方单独一行显示两家剩余（同一行放不下会折行），设置里按组列出，百分比非整数时保留一位小数。
- **轮换规则**（`StrategyRules.decide`）：两家都读到额度、都没到 90%、作者没有指定连接或模型时，比“到重置前平均每天可用的额度”（剩余 ÷ 距重置天数，取最紧窗口；快重置的窗口算作宽裕，因为剩下的本来就会作废）。另一家多 25% 以上才换（`rotationMargin`）。当日读数：Codex 剩 22%、2.7 天（每天约 8%），Gemini 剩 79%、4.0 天（每天约 20%）→ 作者用 Antigravity Hydrogen High，升级仍是 Astra。
- **测试**：`StrategyRulesTests` 新增 3 个：真实 `/usage` 样本解析与分组、假 `agy` 进程读取、轮换表（今天的读数、快重置、相近不换、用户设模型/指定连接不换、Gemini 满、只有 Claude 组满）。
- **核对**：开发版（隔离数据目录）底栏显示“Codex 剩 22%　Antigravity 剩 79%”；设置里显示“Gemini 模型：7 天额度已用 21.4%，12月3日 23:15 重置；5 小时额度已用 0%…；Claude 和 GPT 模型：未使用”。新建任务面板里的轮换理由没有在界面上核对，只有单元测试。
- **未做**：轮换后的真实运行（Hydrogen 单写一次，记录 Gemini 额度前后的小数变化）。已在第 15 节完成。


## 15. 轮换后的真实运行（2026-11-30，用户：“跑一次实测”）

- 报告 [auto-v1-rotation.md](evaluation/auto-v1-rotation.md)，脚本 `scripts/eval/rotation_run.py`，`QuotaEngine` 新增 rotation 模式（`--decide` 只算方案）。
- 方案：Codex 7 天已用 91%（压力规则，不是轮换），作者 Hydrogen High，升级 Carbon High。
- 2 次运行都在作者一轮停下：Hydrogen 把工作区绝对路径漏抄 `T/agenthub-quota.rotation.<随机>` 两段，被拒后 agy 结束整轮，引擎记 `permission`。Hydrogen 代码累计 6 次启动 3 次因此未交付。
- 额度：第 2 次（90,327 token，153 秒）Gemini 7 天 0.9745 点、5 小时 1.8982 点；第 1 次（15,873 token）0.0271 / 0.1085 点。完整任务外推约 1.5 / 3 点。
- 框架注入替身 CLI 路径会让 `HubEngine` 进入替身模式，单次任务后的额度读取不会执行。
- 用户选“改引擎”：`b187c14` 解析器记录被拒路径（`deniedPaths`）；`HubEngine.mistypedWorkspacePaths` 认出“工作区外但含本工作树 UUID 的路径”，记 `path_mistyped`，保留检查点，带上 realpath 工作区路径让作者续写，每项最多 2 次、不占重试。3 个新测试；两次真实失败的原始输出重放都判为抄错路径。
- 第 3 次真实运行（修复后）：Hydrogen 没抄错，一次完成 14/14，144,752 token、296 秒；Gemini 7 天 1.3151 点、5 小时 3.2602 点（任务后读数因网络失败晚 8 分钟补读；两个窗口都是滚动的，读数会回升）。续写路径还没在真实 CLI 上触发过。
- 用户选“改成 Medium”：`ModelTiers.measuredVariants`，各系列先选实测变体（Hydrogen High、Neon High、Carbon Medium），再按 high、medium、low。测试用真实 `agy models` 列表核对。
- 应用内真实运行（用户：“继续”）：Codex 7 天额度提前重置为 0%，所以面板按轮换规则选 Hydrogen High，升级 Astra。面板理由已核对（Codex 每天约 14%，Antigravity 每天约 22%）。运行 14/14，289 秒，141,492 token。应用记录的单次额度和 shell 读数一致：Gemini 7 天 0.45 点、5 小时 1.80 点。和第 3 次（1.32 / 3.26 点）相差较大，因为窗口是滚动的。
- 侧栏卡片不刷新（用户：“修卡片”）：用替身 Codex 复现后确认，原因是 `LazyVStack` 里每个分组各有一个 `ForEach`，任务换组时沿用了旧卡片视图。`BoardTaskList` 改为一个扁平的 `ForEach`，标题和卡片同列，任务换组只是移动位置。开发版复验：运行中显示“进行中 · 开发”，完成后立即显示“已完成”。

## 16. 真实流程验收：学术写作与软件工程（2026-11-30，用户：“采用真实的学术写作流程和软件工程流程进行验收……减少额度使用的情况下，交付更好的结果”）

- 报告 [real-acceptance.md](evaluation/real-acceptance.md)，种子与隐藏评分器在 `scripts/eval/acceptance-real/`（`academic-seed` + `academic_score.py` 19 项；`code-seed` + `code_score.py` 17 项）。
- 方法：从 HEAD `45eaffd` 构建隔离应用（bundle `org.agenthub.desktop.acceptance2`，数据目录在 `$TMPDIR/agenthub-accept.*`，必须是 0700），通过 `AgentHubMCP` 派单，不用预设；基线为直接 `codex exec`（用户默认 Astra max）；对照为直接 `agy` Hydrogen。
- 结果：Hub 自动方案两次都选 Hydrogen High 单写（轮换），学术 19/19 ×2，代码 17/17 ×2，每次 1 次启动、约 4 分钟、9–10 万输入 token；基线学术 18/19（凭记忆加了 3 篇材料外文献）、代码 17/17，分别用了 106 和 56 credits，耗时 20 和 17 分钟。直接 agy 两项都失败（headless 下命令权限被自动拒绝）。
- 发现的问题：自动方案任务的预览不显示实际方案；LaTeX 仓库被判为 code；`tools/check_paper.py` 未被识别为检查；数据目录 755 时派单入口不启动（这四项已修，用户：“Fix them here”，见报告“修复与复验”）；方案理由的额度读数略旧（用户：“修这个”，已修：决定方案前等待首次连接检测，并刷新超过 60 秒的额度读数）。
- Codex 百分比读数受账号上其他会话干扰，以 token 为准。

## 17. 接入 WorkBuddy（2026-12-01，用户：“研究一下其他类似app是怎么接入workbuddy的”→“先整合能力，我还没实装测试”）

- WorkBuddy 没有自己的 CLI 或公开 API；桌面端在后台跑 CodeBuddy Code CLI（`codebuddy --serve`，本地 ACP）。参照 OpenAgents（openagents-org/openagents#654，headless `-p --output-format stream-json`，对真实 2.142.0 验证）和 Codync（leepokai/Codync#215，用 app 内置 CLI + `CODEBUDDY_FORCE_LITE_WB_BUNDLE=1`）。
- 新增 `ProviderID.workbuddy`（`Sources/HubProviders/WorkBuddy.swift`）：先找 `/Applications`、`~/Applications` 下 `WorkBuddy.app` / `WorkBuddy AI.app` 里的 `Contents/Resources/app.asar.unpacked/cli/bin/codebuddy`（用桌面端账号，加 lite bundle 环境变量），再找 PATH 上的 `codebuddy`（npm `@tencent-ai/codebuddy-code`）。
- 启动：提示词走 stdin；写作步骤 `-y`（bypassPermissions，无沙箱，`scopeEnforcement = .unsupported`），只读步骤 `--permission-mode plan`；`--resume <session>`；`--disallowedTools` 禁 AskUserQuestion、微信/企业微信/推送、Cron。
- 解析：结果帧决定成败（失败时退出码仍是 0）；`errors_info[].category` 映射 auth/quota/network/model_service；“model [x] service info not found”记为 incompatible；无帧时读 stderr。
- 登录：CLI 无状态命令。内置 CLI 视为用桌面端账号（未登录要到第一次运行才报错）；独立 CLI 看 `~/Library/Application Support/CodeBuddyExtension/Data/Public/auth/` 是否有文件。
- 不读额度（CLI 不报告 credits），不在 `StrategyRules.autoProviders` 里：只在用户把作者或其他角色指定为 WorkBuddy 时使用。
- **未实测**：本机没有 WorkBuddy 和 codebuddy。待用户安装后验证：检测（`--version`/`--help` 输出、Node 是否可用）、内置 CLI 的 `-p` 是否需要桌面端在运行、一次真实短请求和一次真实任务。

## 18. 界面整理（2026-12-08，用户：“optimize the UI of this app, you could choose the approach other than swift UI. such as electron”）

- 决定：继续用原生 SwiftUI，不用 Electron（会多出 Chromium 和 Node 进程，与降内存的目标相反）。提交 `389a037`。
- 改动：任务卡片压缩成两行加快捷操作；任务页头一行；连续运行记录折叠成一行，可展开；输入框平时一行，聚焦后展开；胶囊按钮 `HubButtonStyle`（`.hub` / `.hubPrimary`）；新建任务的优先级和方案改用 `HubSegments`（原来的优先级选择器显示空白）；设置侧栏用主窗口的底色。
- `ClarityControls` 只加在内容上，不包 `BoardRoot`，否则工具栏按钮也会变成胶囊。
- 验证：`swift test` 通过；截图看过浅色、深色、窄窗口、新建任务和设置；用辅助功能接口操作过草稿、展开记录、切换任务和历史归档。**`scripts/ui-smoke.sh` 没跑成**：`Timed out while enabling automation mode`（macOS 没有放行自动化模式），当时输入法也是拼音。

## 19. 内存优化（用户：“After that, use codex cli 6.2 Astra Max to optimize the RAM usage of the app”）

- 由 `codex exec -m gpt-6.2-astra`、`max` 完成，我审查并复测，提交 `146bfd5`。
- 做法：看板只持有只读摘要 `HubTaskSummary`（`TaskList.swift`），选中的任务才加载完整记录（`HubController.selectedTask`）；恢复和调度先用 SQL 筛出执行中的任务；SQLite 页缓存上限 1 MiB。数据库结构不变。界面要完整任务时用 `hub.selectedTask`，不要从 `hub.tasks` 里找。
- 实测（release 包，`phys_footprint`，窗口出现后 9 秒，交替 5 轮的中位数，稳定值 / 峰值，MB）：

| 场景 | 优化前（`389a037`） | 优化后 |
|---|---:|---:|
| 408 个任务，不打开任务 | 89 / 109 | 51 / 52 |
| 408 个任务，打开约 6,000 条事件的任务 | 115 / 130 | 72 / 75 |
| 7 个任务，不打开任务 | 47 / 49 | 46 / 49 |
| 7 个任务，打开审查任务的协作页 | 62 / 67 | 63 / 67 |
| 7 个任务，打开审查任务的成果页 | 60 / 75 | 59 / 74 |

- 任务少时没有变化，剩下的基本是 SwiftUI 窗口本身。没有测长时间运行。

## 20. 真实论文写作的额度实测（用户：“通过实际的学术写作task来验证是不是节省额度”）

- 报告 [academic-paper.md](evaluation/academic-paper.md)，任务和脚本在 `scripts/eval/academic-paper/`。
- 结论：旧自动方案选 Hydrogen，比 Astra max 省，但比直接用 Sol medium 占的周额度更多（估算），匿名评审平均分也更低。硬性检查各组都是 18/18。
- 换算：最近约 94 credits 等于 Codex 周额度 1 个百分点（Pro Lite，20 次读数变化，80–103）；整个周期的平均是 178，差异原因没查清。第 16 节说的“基线约 4–5 个百分点”受其他会话干扰，不要再引用。
- 经 Antigravity 用 Claude Opus 5.5 做两轮评审，占掉那一组约 27 个百分点的周额度。以后评审先说明费用。

## 21. 按任务占周额度的比例选作者（用户：“改自动方案，按任务占各家周额度的比例选作者”）

- `StrategyRules.taskPoints` / `taskLoad`：比较任务约占一天可用周额度的多少，选更小的一家，25% 以内不换。没有实测占比（其他 Codex 套餐、非实测档位、没有 7 天读数）时退回第 14 节的规则。90% 压力、用户指定连接或模型的规则不变。
- 真实派单一次：选 Sol，18/18，113 秒，3.88 credits。理由文字已核对。
- 局限：占比是写死的实测常数，Gemini 的读数波动大（文字 0.2–0.5，代码 0.5–1.3），每类任务只有几次样本；大任务的占比会更高，但两家大致同比放大（推测）。

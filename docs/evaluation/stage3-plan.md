# 第 3 阶段 · 代码任务实测

本阶段用同一个 Python 排班与工时计薪任务比较四种单作者、两个跨家审查方向、强模型改定和双连接规划。每篇使用独立的 Hub 任务、实验 Git 仓库和工作树。第 2 阶段的文字实测只用于提出待检验的问题。

## 种子与离线校准

[代码种子](../../scripts/eval/code-seed/)包含 8 个 Python 模块，共 1,037 行。它从 CSV 读取班次，按员工和周计算正规工时、加班、夜班津贴及工资，最后生成可汇总的报表。[`ISSUE.md`](../../scripts/eval/code-seed/ISSUE.md)记录 12 条症状和 2 项功能需求，[`docs/SPEC.md`](../../scripts/eval/code-seed/docs/SPEC.md)是权威规格。两个文件合计少于 14,000 字符，任务目标点名两份文件，要求保留原测试、仅使用标准库并为修复补充测试。可见检查固定使用 `python3 -B -m unittest discover -s tests`。

隐藏计分器把 12 条报告和 2 项功能各计 1 分，一个条目必须通过该条目的全部用例。另记 30 项对照、完整性违规和相对种子的行数及文件数。隐测、定位映射和参考补丁保留在实验控制端。实验 Git 仓库和工作单中只包含任务所需材料。导出的 `report-locations.json` 给出报告与文件、函数的对应关系，供实测后人工判断 must/should 意见是否命中当时仍存在的缺陷。

| 校准输入 | 报告及功能 | 已修预置缺陷 | 对照通过 | 可见测试通过 | 完整性违规 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 种子 | 0/14 | 0/14 | 30/30 | 20/25 | 0 |
| 应用参考补丁 | 14/14 | 14/14 | 30/30 | 25/25 | 0 |

两棵树各跑两次，计分 JSON 完全一致。种子 Git 树为 `9b6555c98a8628da7454750130f0742c3263297a`。计分器 `score.py` 的 SHA-256 为 `8b0d135f1aa5091c4f7b9395790b9929388fe1e1de390b60b287f4588cd67550`，定位映射的 SHA-256 为 `328043bcd2fd89da2e67f3e35b87a210b35124a41401d6e36e1fe2b2369c13c2`。注册值与校准分数也保存在 [stage3-plan.json](../../scripts/eval/stage3-plan.json) 中。

## 单元与启动预算

| 顺序 | 单元 | 起点和测量目标 | 篇数 | 每篇上限 | 单元上限 |
| --- | --- | --- | ---: | ---: | ---: |
| 1 | K0 单写 | 种子。Sol、Hydrogen High、Luna 各两篇，Astra 一篇。关闭审查，每篇最多两轮命令修复。比较终稿质量和用量 | 7 | 3 | 18 |
| 2 | K1 跨家审查 | K0 的两篇 Luna 终稿。Carbon Medium 最多审查两轮，Luna 修改。测通过命令检查之后的找回、改坏与增量成本 | 2 | 5 | 10 |
| 3 | K2 反向跨家 | K0 的两篇 Hydrogen High 终稿。Astra 最多审查两轮，Hydrogen High 修改。测反向组合的收益 | 2 | 5 | 10 |
| 4 | K3 强模型改定 | 同两篇 Luna 终稿。Astra 首审，有必改项时由 Astra 直接改定。与 K1 的同起点结果对照 | 2 | 3 | 6 |
| 5 | K4 规划拆分 | 种子。Sol 是 `lead`，Hydrogen High 是 `backend`，关闭审查。与 K0 单写对照，报告规划用量、实际拆分、整合冲突和最终质量 | 1 | 6 | 6 |
| | | **单元合计** | **14** | | **50** |
| | | **批次硬上限** | | | **52** |

K0 每篇只启用作者自己的连接，Hub 直接派发。K0 单元最多使用 18 次。在剩余名额足够时，为尚未开始的 K0 样本各保留一次作者启动，因此后段样本可用的修复名额取决于前段消耗。所有请求启动的调用均在进程创建前以排他锁检查批次、单元和单篇上限，分配序号并同步到账本。创建进程失败也占名额。全批次最多使用各单元已分配的 50 次，两次未分配余量留在硬上限内。

K1–K3 按交付 Git 树哈希恢复 K0 最后的整合快照，从原种子计算首审差异。即使 K0 最终检查失败，也会保留快照并把该状态写入配对输入。研究臂重新运行命令检查，通过前由原作者修复。恢复的历史作者只在 Hub 内作为归属记录，无新启动。若 K0 没有整合交付，相关配对项跳过并记录 `skipped_missing_delivery`。

K3 设置 `reviewRounds = 2` 以允许首审提出必改项后派发改定，`reviewerRevises = true` 使改定后直接验证。提交 `02f6aff` 让改定后失败的命令检查回到最近的非审查作者角色，因此 K3 有剩余名额时由 Luna 修复。K1–K3 的审查修改范围遵循 Hub 的必改路径约束，跨文件修正是否能执行取决于审查列出的路径和引擎路由。K4 的拆分由真实规划者选择。若规划只派给一个连接，也以原样记录。命令修复继续记在实际收到请求的作者模型上。

## 在普通终端运行

在 macOS 普通终端运行。要求 Python 3.10+、Swift/Xcode、PATH 中的两个官方 CLI 和已有的两家个人订阅登录。脚本只登记指定连接，跳过模型 CLI 探测。Antigravity 使用 Hub 生成的 `--sandbox`，写入用 `accept-edits`，只读审查用 `plan` 及 Hub 拒绝表。包装器直接转发参数，未额外套用 Seatbelt。

```sh
cd '/Users/jasonchen/Movies/Agent co-op' && ./scripts/eval/stage3-run.sh
```

脚本会打印新建的 `$TMPDIR/agenthub-quota.stage3.*` 路径。检查、工作树、临时订阅登录环境、启动账本和局部运行结果在这个目录内保存。每篇结束后先存交付快照，再增量刷新 `docs/evaluation/stage3-data/`。

- `--units K0,K3` 选单元，仍按登记顺序执行。配对只读取同一批次的 K0 成果。单独选 K1、K2 或 K3 时，依赖缺失的样本会跳过。
- `--launch-limit N` 将当前批次的总上限限制在 1–52。达到上限后，剩余样本标为 `skipped_budget`，已完成结果照常导出。
- `--dry-run` 仅使用本地替身，默认写入实验目录的 `export/`。已经完成 Swift 构建时，可加 `--link-only`。
- 退出码沿用第 2 阶段的约定。 `0` 表示选中样本都取得可分析结果，正常的审查停点、修复无进展、预算耗尽和整合冲突均保留为测量结果。 `2` 表示样本跳过或有执行问题， `130` 表示中断，其余非零通常是准备或导出错误。

## 重导与分析

用启动脚本打印的实验目录替换下面的路径。可选的第二个参数指定独立输出目录。

```sh
python3 -B scripts/eval/stage3-report.py '/实际路径/agenthub-quota.stage3.XXXXXXXX'
```

- `usage-codex.json` 和 `usage-agy.json` 按家记录原始 usage、阶段、模型、耗时、退出码和加权成本。Codex 以 credits 估算，Antigravity 以归档的 API 美元价估算。Carbon 费率依据启动时的新加坡日期切换。跨家比较时保留两种单位，缺失终局 usage 时成本留空。
- `runs.json` 给出起点、每次调用输入与调用后的整合快照，以及终点得分。命令验证记录按对应快照保存，含可见测试结果、退出码和修复轮数。审查与规划阶段保留当时所见的整合树，局部未整合改动不计入终稿。K4 实际分工和整合结果也在这里。
- 审查回执保存 must/should 的路径、锚点和问题描述，并核对工作单是否含完整来源和命令检查结果。只读工具回执可以证明有打开差异之外的文件。未识别到读取时，以原始工具事件为准。加权用量、工具事件和审查内容可按启动序号关联。
- `launches.json`、`status.json` 和 `engine-build.json` 保存启动账本、批次状态和引擎来源。`tools.json` 保存解析后的工具记录，`raw-events.jsonl` 保留原始 stdout/stderr 行。原始工作单在各次 usage 记录中，Hub 生命周期事件在逐篇记录中。

## 离线复核

```sh
python3 -B -m unittest discover -s scripts/eval -p 'test_stage*.py'
swift build
swift test
./scripts/eval/stage3-run.sh --dry-run --link-only
STAGE3_DRY_RUN_LAB='/实际路径/agenthub-quota.stage3.XXXXXXXX' \
  python3 -B -m unittest discover -s scripts/eval -p test_stage3.py
```

替身批次使用真实 Hub 引擎与 Python 命令检查。它覆盖一棵 K0 检查失败仍进入配对的树、先修复再审查、审查后由原作者修改、Astra 改定引入失败后由 Luna 修复，以及规划拆成两个角色。外层沙箱若禁用嵌套 `sandbox-exec`，项目检查会返回 `verification_blocked`。普通终端可保留 Hub 自己的命令沙箱运行同一个离线命令。

全量离线演练完成 14 篇，预留 30 次替身启动，退出码为 0。K3 的回归样本依次由 Astra 审查、Astra 改定、Luna 修复，对应检查状态依次是通过、失败、通过。K4 规划生成两项，分别派给 Codex 和 Antigravity，最终检查通过。复导文件与运行时增量导出的最终版本逐字节一致。

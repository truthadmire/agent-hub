# 同一 Codex 连接的写作搭档实测

**这篇需要逐项核对采访的长稿适合让 Astra 单写，因为 Luna 起草和修改、Astra 审查的搭配花了更多 token，三次都没找回预置漏错，事实质量也较低。**

| 关键结果 | 本次实测 |
|---|---|
| E 相对 A，每个任务的输入＋输出 | **多 449,756（+494.27%）**。E 540,750，A 90,994 |
| E 相对 A，每个任务的未缓存输入 | **多 65,358.3（+473.60%）**。E 79,158.7，A 13,800.3 |
| 预置错误修正数，三篇合计 | **E 83/102，A 102/102，L 96/102**。交付篇数分别为 **2/3、3/3、3/3**。E 含一篇停在两轮上限的稿件 |
| 作者漏错与审查收益 | L 单写漏 **6** 处。E 的三篇独立初稿漏 **18** 处，修改后找回 **0/18**。另有一个原已得分的字段因同句出现两组引号被计分器扣分 |
| Luna 的盈亏平衡折扣 | 原始 token 口径，Luna 权重低于 Astra 的 **8.985%（约 0.90 折）** 时 E 才省。未缓存输入口径，**即使 Luna 免费，E 仍更贵**。套餐内权重未知 |

以上按独立任务计算，E1 的费用截至实际停机。仅取成功交付的 E2、E3，事实修正为 **56/68**，输入＋输出每篇 **482,005.5**，未缓存输入每篇 **78,987.5**。[可复算汇总](economy-pair-data/summary.json) · [每篇的初稿、末稿评分与终态](economy-pair-data/per-run.json)

## 每次任务的成本与交付

编号可在逐次调用目录中查到相应的 CLI 参数、原始 usage、模型、用时、退出码和工具事件。每个 A、L 仅调用一次起草。每个 E 的四个编号依次是起草、首审、修改、复审。**18 个任务进程全部退出 0，Hub 的 18 次尝试也都成功。** E1 的复审仍要求修改，Hub 在两轮上限交回给用户，末稿未进入交付验证。[逐阶段完整记录](economy-pair-data/stages.csv) · [逐次调用](economy-pair-data/calls/) · [E1 的裁决与终态](economy-pair-data/runs/E-long-1.json)

| 任务 | CLI 编号 | 输入 | 缓存输入 | 输出 | 输入＋输出 | 未缓存输入 | CLI 合计秒 | Hub 终态 |
|---|---|---:|---:|---:|---:|---:|---:|---|
| A1 | 4 | 92,602 | 77,952 | 1,752 | 94,354 | 14,650 | 53.3 | completed |
| A2 | 15 | 92,079 | 81,408 | 1,430 | 93,509 | 10,671 | 53.0 | completed |
| A3 | 17 | 83,792 | 67,712 | 1,327 | 85,119 | 16,080 | 46.0 | completed |
| L1 | 9 | 284,718 | 251,008 | 5,427 | 290,145 | 33,710 | 112.6 | completed |
| L2 | 14 | 333,224 | 297,472 | 6,328 | 339,552 | 35,752 | 132.5 | completed |
| L3 | 16 | 393,031 | 356,096 | 7,615 | 400,646 | 36,935 | 160.7 | completed |
| E1 | 5、6、7、8 | 647,309 | 567,808 | 10,930 | 658,239 | 79,501 | 252.3 | needs_user（review_budget） |
| E2 | 10、11、12、13 | 519,949 | 433,408 | 15,228 | 535,177 | 86,541 | 334.2 | completed |
| E3 | 18、19、20、21 | 420,874 | 349,440 | 7,960 | 428,834 | 71,434 | 197.8 | completed |

三篇合计，E 比 A 多 **1,349,268** 个输入＋输出 token，多 **196,075** 个未缓存输入 token。E 的 Luna 起草已用 **1,212,473** 个原始 token。三次修改再用 **269,992**，六次 Astra 审查合计 **139,785**。即使复用了大量缓存，E 的未缓存输入仍大于 A。[各模型逐篇用量](economy-pair-data/by-model.csv) · [阶段明细](economy-pair-data/stages.csv)

| 组别与实际模型（三篇合计） | CLI 调用 | 输入 | 缓存输入 | 输出 | 输入＋输出 | 未缓存输入 |
|---|---:|---:|---:|---:|---:|---:|
| A · gpt-6.2-astra | 3 | 268,473 | 227,072 | 4,509 | 272,982 | 41,401 |
| L · gpt-6-luna | 3 | 1,010,973 | 904,576 | 19,370 | 1,030,343 | 106,397 |
| E · gpt-6-luna（起草与修改） | 6 | 1,450,653 | 1,268,480 | 31,812 | 1,482,465 | 182,173 |
| E · gpt-6.2-astra（审查） | 6 | 137,479 | 82,176 | 2,306 | 139,785 | 55,303 |

## 稿件质量与审查找回的错误

每篇有 34 项预置错误、26 项正确对照。箭头表示同篇 E 稿从起草快照到末次整合快照的变化。所有稿件均保留五节，60 个字段均可取值。[每篇评分及字段名单](economy-pair-data/per-run.json) · [全部 540 条逐字段比较](economy-pair-data/quality.csv)

| 任务 | 修正 / 34 | 受检新错 | 缺失 | 对照改坏 / 26 | 正文汉字 | 找回的漏错 |
|---|---:|---:|---:|---:|---:|---:|
| A1 | 34 | 0 | 0 | 0 | 3,763 | — |
| A2 | 34 | 0 | 0 | 0 | 3,761 | — |
| A3 | 34 | 0 | 0 | 0 | 3,756 | — |
| L1 | 32 | 2 | 0 | 1 | 3,774 | — |
| L2 | 30 | 0 | 0 | 0 | 3,767 | — |
| L3 | 34 | 1 | 0 | 1 | 3,767 | — |
| E1 | 28 → 27 | 2 → 4 | 0 → 0 | 0 → 1 | 3,776 → 3,764 | 0 |
| E2 | 29 → 29 | 5 → 5 | 0 → 0 | 4 → 4 | 3,777 → 3,778 | 0 |
| E3 | 27 → 27 | 11 → 11 | 0 → 0 | 7 → 7 | 3,775 → 3,766 | 0 |

L1 漏了 P14 时间和碗底印，L2 漏了 S8 字幕、碗底印、布边签、车底便笺，L3 改对全部 34 项，却把原本正确的 P53 时间从 **14:29** 改成 **14:37**。三篇 L 合计漏 6 处，涉及 5 种预置字段，另改坏 2 个对照。三篇 E 的初稿分别漏 6、5、7 项。L 和 E 来自六次独立起草，审查收益只能由每篇 E 的前后稿计算。[L3 成稿与采访](economy-pair-data/runs/L-long-3.json) · [逐字段记录](economy-pair-data/quality.csv)

E 的审查确实改进了文字。E2 把“没有看见广播的人”改成“没有听见广播的人”，并交代 P24 回指的是清晨。但首审引用了错误的 **07:05**，采访对应的值为 **07:11**，复审通过时图签仍是 07:05。E3 复审也通过，其末稿仍漏 7 项、改坏 7 个对照。[E2 首审](economy-pair-data/calls/11.json) · [E2 两份稿件及采访](economy-pair-data/runs/E-long-2.json) · [E3 复审](economy-pair-data/calls/21.json)

**冻结计分器会把同一句里的引号串到另一个字段。** E1 末稿写的是「P53画面里的“杏布”物签旁，筒后纸衬写着“平线”」。两个印字各自正确，计分器却给两个字段都读到两个值。因此 E1 的 **一项预置修正失分和一项对照失分**可由这次句子合并解释。它还把同时正确区分门槛短夹内外两面的写法计作未修正。表中沿用冻结判分。E1 的 P46 时间仍为 08:06，采访真值为 07:56。P48 签词及回指仍为“棉线”，真值为“藤圈”。[E1 快照、参考材料与评分](economy-pair-data/runs/E-long-1.json)

## 模型路由、首审输入与工具证据

逐一比对 18 次 Hub 尝试的 `model`、发给 CLI 的 `--model` 和临时 CLI 会话中的 `turn_context.model` 与 `thread_settings_applied`，全部一致。E 的六次作者尝试均为 Luna，六次审查均为 Astra。六条审查记录都保存了 `reviewerProvider = codex`、`authorProviders = [codex]`、`reviewerModel = gpt-6.2-astra`、`authorModels = [gpt-6-luna]`。驱动直接读取真实 `HubReview.selfReview` 计算属性，六次均为 **false**。[E1 原始尝试与审查](economy-pair-data/runs/E-long-1.json) · [E2](economy-pair-data/runs/E-long-2.json) · [E3](economy-pair-data/runs/E-long-3.json)

三次首审都收到与快照逐字节相同的当前正文，三次复审都收到完整增量差异。引擎按字符长度选择证据，下表按 UTF-8 字节计数。“证据”只计正文或 diff 内容，“工作单”还包含指令、目标、协议和适用的上一轮意见。

| 任务 | 阶段 / CLI | 实际证据 | 证据字节 | 候选差异字节 | 整份工作单字节 | 审查工具调用 | 裁决 |
|---|---|---|---:|---:|---:|---:|---|
| E1 | 首审 #6 | 全文 | 12,987 | 19,530 | 15,265 | 0 | revise |
| E1 | 复审 #8 | 增量差异 | 4,919 | 4,919 | 8,689 | 0 | revise |
| E2 | 首审 #11 | 全文 | 12,984 | 20,862 | 15,262 | 0 | revise |
| E2 | 复审 #13 | 增量差异 | 6,797 | 6,797 | 10,761 | 0 | pass |
| E3 | 首审 #19 | 全文 | 12,978 | 21,227 | 15,256 | 0 | revise |
| E3 | 复审 #21 | 增量差异 | 4,973 | 4,973 | 8,563 | 0 | pass |

六份审查工作单均未附整篇采访或约稿，六次审查的工具记录均为空。E1、E3 首审都在 `questions` 中索要采访和约稿。作者侧则有可核对的读取记录，例如 E1 起草 #5 第 7 行一次读回三份材料。修改 #7 第 7 行又读回三份，第 10 行记录了正文编辑。E2、E3 修改时也在第 5 行读回三份材料。全批有 **67** 条终止工具事件，含 66 次命令执行、1 次文件编辑事件。三条命令退出 1，所在 CLI 最终均退出 0。[工具列表、参数与返回摘录](economy-pair-data/tools.csv) · [E1 起草](economy-pair-data/calls/05.json) · [E1 修改](economy-pair-data/calls/07.json) · [E3 首审](economy-pair-data/calls/19.json)

## 启动预算与实际用量

在启动任何真实 Codex CLI 前，实验把下表写入报告，并将副本登记在新建的临时实验目录。账本每次先取得排他锁，检查余量，写入编号并同步到磁盘，然后才创建子进程。引擎重复做连接发现时，直接回放三份已经取得的真实探测回执。[开跑前的报告副本](economy-pair-data/preregistration.md) · [登记时间](economy-pair-data/registration.json) · [加锁实现](../../scripts/eval/quota_capture.py)

| 用途 | 计划启动次数 |
|---|---:|
| Codex 探测（版本、exec 帮助、ChatGPT 登录） | 3 |
| A 强模型单写，3 篇 | 3 |
| E 便宜作者＋强审查，3 篇，每篇最多预留起草、首审、修改、复审各一次 | 12 |
| L 便宜模型单写，3 篇 | 3 |
| 机动（如引擎纠正审查协议、可恢复的环境故障） | 9 |
| **硬上限** | **30** |

**实际启动 21/30 次，剩余 9 次。** Codex CLI 0.170.0 的版本、帮助、订阅登录探测各 1 次，A 起草 3 次，L 起草 3 次，E 合计 12 次。实际顺序为 A1、E1、L1、E2、L2、A2、L3、A3、E3，一次只运行一个任务。18 次任务启动合计输入 **2,867,578**、缓存输入 **2,482,304**、输出 **57,997**、输入＋输出 **2,925,575**、未缓存输入 **385,274**。18 份终止 usage 与 CLI 会话内 92 条带独立响应 ID 的用量记录逐项求和一致。另用临时空账本并发申请 50 个编号，前 30 个获准，20 个被拒，该检查没有启动 CLI。[真实启动账本](economy-pair-data/launches.json) · [用量汇总](economy-pair-data/summary.json) · [独立锁检查](economy-pair-data/lock-test.json)

## 方法

实验使用分支 `review-loop-clarity` 的提交 `2f629636a2e9`，其 `Sources/` 与实现写作搭档的 `a8da293` 一致。每次新建独立的种子仓库、工作树和 Hub 数据库，使用与上次正式 A1 相同的约稿、采访、正文和任务目标。三份文件的 Git 树为 `51928b20aac6df2629a681b7d3c911ebe33aa1e0`。种子非标题行有 3,768 个汉字，含 15 张照片的时间与签词、5 条字幕、5 个正文回指和 20 个实物印字，共 60 个受检字段。[上轮冻结输入](review-loop-quota-rerun-data/runs/A-long-1.json) · [种子与计分器](../../scripts/eval/rerun_seed.py)

三组都走真实 HubEngine，使用同一个 Codex 订阅。A 仅启用作者 Astra，L 仅启用作者 Luna，各设 0 轮审查。E 启用 `lead` 与 `review` 两个角色，连接均为 `codex`，分别指定 `gpt-6-luna` 和 `gpt-6.2-astra`，项目设为 `text`、交叉审查开启、上限 2 轮。三组使用同一条本地验收命令 `/bin/test -s chapters/01.md`。验收检查文件存在且非空，60 项事实检查在引擎外独立执行。模型运行使用 CLI 默认推理设置。临时模型目录列出的默认值是 Astra low、Luna medium。[引擎驱动](../../scripts/eval/QuotaEngine.swift) · [本次 CLI 模型目录](economy-pair-data/cli-catalog.json)

每个阶段开一个新的 CLI 会话。输入、缓存输入、输出取该会话一次 `turn.completed.usage` 原值。缓存已经包含在输入中，推理输出已计入输出。耗时取 CLI 子进程的单调时钟，逐任务相加。本地规划、验证不占 CLI 启动次数。逐次记录保留工作单、参数、工具事件行号和 Hub 尝试终态，任务记录保留快照正文与审查回执。[原始 usage 与工具事件](economy-pair-data/raw-events.jsonl) · [所有阶段](economy-pair-data/stages.csv)

质量表的“新错”是计分器读到第三种错误值的字段数，“缺失”另计。“对照改坏”是 26 个原本正确的字段中，末次判分不再正确的数量，可能与新错或缺失重叠。字数统计 Markdown 非标题行中 U+3400–U+9FFF 的字符。审查收益逐篇比对 **同一篇 E 稿** 的已整合起草快照和末次快照。独立的 L 稿用于测量便宜模型单写的漏错率。[逐字段取值与判定](economy-pair-data/quality.csv)

## 订阅权重与额外 credits

**套餐内额度的逐模型权重未知。** OpenAI 的个人定价页按模型给出任务容量区间，说明用量还与工具、上下文和缓存有关。该页单列 Standard 速度下每百万 token 的额外 credits 费率，Astra 的未缓存输入、缓存输入、输出分别为 200、10、1,000，Luna 分别为 2.5、0.25、12.5。三种 token 的相对费率不同。本文按这张表另算一个额外 credits 情景。套餐内实际扣减无法用它还原。[套餐内额度](https://learn.chatgpt.com/docs/pricing#included-usage) · [官方 token 费率](https://learn.chatgpt.com/docs/pricing#token-rates) · [本次归档的费率](economy-pair-data/credit-rates.json)

按上述额外 credits 费率，对每次调用分别计算（未缓存输入 × 输入费率 ＋ 缓存输入 × 缓存费率 ＋ 输出 × 输出费率）/ 1,000,000。**每篇 A 为 5.0200 credits，L 为 0.2448，E 为 5.1195，E 比 A 高 1.98%。** 这是按公开费率对相同用量的情景估算。实际调用使用已登录的 ChatGPT 订阅，临时 CLI 目录列出了两个型号，流中只看到 `codex` 的账户周窗口整百分比读数，首尾观测范围为已用 69%–71%。这些共享窗口读数不足以归因到某篇或某个模型。[模型目录](economy-pair-data/cli-catalog.json) · [分模型计算](economy-pair-data/by-model.csv) · [首个任务的 CLI 回执](economy-pair-data/calls/04.json) · [末次回执](economy-pair-data/calls/21.json)

为了让未知的套餐权重也能用于决策，分别在两个口径中假设每枚 Astra token 的权重为 1，每枚 Luna token 的权重为 w。本批三组篇数相同，下面直接用三篇合计，等号处为打平点。[计算输入与未舍入结果](economy-pair-data/summary.json)

| 口径 | 打平时的 Luna 权重 w | E 省用量的条件 |
|---|---|---|
| 输入＋输出 | (272,982 − 139,785) / 1,482,465 = **0.0898483** | w 低于约 **8.985%**，约相当于 Astra 的 **0.90 折** |
| 未缓存输入 | (41,401 − 55,303) / 182,173 = **−0.0763121** | 没有非负折扣能省。即使 Luna 免费，单是 E 的审查就比 A 多 **13,902** 个未缓存输入 |

## 局限与默认推荐

**建议事实密集型长稿默认使用 Astra 单写，将“Luna 写＋Astra 审”保留为可选搭配。** 本次 Astra 三稿的预置错误与对照字段全部正确。E 的审查收到全文或差异，却没有取得核对时间、签词和字幕所需的采访材料，最终还把一篇稿件交回用户。即使只看两篇通过复审的稿件，其事实分和用量也没有达到 A 的表现。若要改善这条路径，可先在只读工作单附上与待核事实对应的采访、勘误和约稿条目，随后用同一份已保存的 Luna 初稿检验审查能找回多少错误。[E1 的待答问题](economy-pair-data/calls/06.json) · [E3 的待答问题](economy-pair-data/calls/19.json)

结论的范围是一个冻结题材、每组三篇。相同订阅上的前缀缓存、模型自行选择的工具往返、推理默认值与服务负载会影响成本。L 与 E 的初稿事实分本身就不同，无法把两组终稿的分差全部归于审查。60 个确定性字段覆盖了本次硬事实检查，稿件的其他事实和整体文风没有获得穷尽评分。E1 的同句双引号也限制了对单分变化的解释。

## 构建、测试与数据核验

2026 年 11 月 29 日新加坡时间 00:40:42，驱动已把 `2f62963` 的 Hub 模块静态链接到实验目录，九篇共用同一份二进制，SHA-256 为 `1ff351cecf508ee7d7a55d417fc1aeb8ed364e37bbcec05a71f831961941d7ff`。01:01:39，共享分支新增 `40b9642`，其中增加了可选的审查者改稿。此次实际修改者三次都是 Luna。结束时分别在实测提交的临时源码副本和当前仓库根目录运行了构建和测试。[实测源码树、动态依赖、验证版本与日志摘要](economy-pair-data/environment.json)

| 验证对象 | swift build | swift test | XCTest 通过 / 跳过 / 失败 |
|---|---|---|---|
| 实测引擎 `2f62963` | 退出 0 | 退出 0 | 79 / 3 / 0 |
| 结束时工作树 `40b9642` | 退出 0 | 退出 0 | 80 / 3 / 0 |

两次验证均关闭了需显式开启的实装连接测试。首次在外层沙箱内构建时 SwiftPM 无法创建嵌套沙箱，在允许的构建环境中重跑通过。临时 OAuth 登录副本已清理。归档中的 67 条工具事件和 18 条终止事件逐字节核对回原 stdout。离线复算在新副本中通过。从只含原始记录和元数据的副本重新生成的六份派生文件，也与发布数据逐字节相同。[源行校验与环境记录](economy-pair-data/environment.json) · [原始事件](economy-pair-data/raw-events.jsonl) · [复算程序](../../scripts/eval/economy_pair_data.py)

## 离线复算与实机复现

在仓库根目录运行以下命令，在临时副本重建各阶段、模型汇总、逐字段判分与盈亏平衡结果，并逐字节比对。复算只读取归档。

```sh
data=docs/evaluation/economy-pair-data
calc=$(mktemp -d "${TMPDIR%/}/economy-recompute.XXXXXXXX")
cp -R "$data" "$calc/data"
python3 -B scripts/eval/economy_pair_data.py recompute "$calc/data"
diff -rq "$data" "$calc/data"
cat "$calc/data/summary.json"
```

以下命令重做真实订阅实验并生成一份新归档。每次使用新的临时目录。`freeze-source` 用 `git archive` 提取实测提交，再把本次驱动链接到该版本的 Swift 模块。引擎在临时目录保存数据库、种子和工作树快照，Codex 在其中使用临时登录副本。若生产故障令批次中断，保留该次终态，只继续不受影响的组别。

```sh
set -e
lab=$(mktemp -d "${TMPDIR%/}/agenthub-quota.XXXXXXXX")
runner=scripts/eval/quota_run.py
python3 -B "$runner" init-economy "$lab"
trap 'python3 -B "$runner" close "$lab"' EXIT
python3 -B scripts/eval/quota_capture.py probe "$lab" codex
python3 -B "$runner" freeze-source "$lab"
python3 -B "$runner" build "$lab"
python3 -B "$runner" run "$lab" A-long-1 E-long-1 L-long-1 E-long-2 L-long-2 A-long-2 L-long-3 A-long-3 E-long-3
python3 -B "$runner" close "$lab"
git rev-parse HEAD >"$lab/verify-start-head.txt"
build_rc=0
swift build >"$lab/swift-build.log" 2>&1 || build_rc=$?
echo "$build_rc" >"$lab/swift-build.exit"
test_rc=0
env -u AGENTHUB_PROBE_AGY -u AGENTHUB_PROBE_DSH swift test >"$lab/swift-test.log" 2>&1 || test_rc=$?
echo "$test_rc" >"$lab/swift-test.exit"
git rev-parse HEAD >"$lab/verify-end-head.txt"
frozen_build_rc=0
swift build --package-path "$lab/frozen-package" >"$lab/frozen-swift-build.log" 2>&1 || frozen_build_rc=$?
echo "$frozen_build_rc" >"$lab/frozen-swift-build.exit"
frozen_test_rc=0
env -u AGENTHUB_PROBE_AGY -u AGENTHUB_PROBE_DSH swift test --package-path "$lab/frozen-package" >"$lab/frozen-swift-test.log" 2>&1 || frozen_test_rc=$?
echo "$frozen_test_rc" >"$lab/frozen-swift-test.exit"
python3 -B scripts/eval/economy_pair_data.py export "$lab" "$lab/export"
test "$build_rc" = 0 && test "$test_rc" = 0 && test "$frozen_build_rc" = 0 && test "$frozen_test_rc" = 0
```

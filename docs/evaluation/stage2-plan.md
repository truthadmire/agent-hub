# 第 2 阶段 · 作者复筛与审查改定

所有单元共用加强版长稿种子 `51928b20aac6df2629a681b7d3c911ebe33aa1e0` 和第 1 阶段的冻结计分器。每次使用独立的 Hub 任务、临时 Git 仓库、工作树和 CLI 调用。新稿由真实引擎直派单作者，跳过模型规划。首审及复审使用引擎生成的只读工作单，任务目标明确点名 `brief.md` 和 `notes/interview.md`。导出逐次检查两个来源的完整正文及其标题是否出现在实际发送的审查工作单里。

## 单元与预算

| 顺序 | 单元 | 起点、路由与测量目标 | 每篇上限 | 单元上限 |
| --- | --- | --- | ---: | ---: |
| 1 | S1b | Hydrogen High、Neon High、Carbon Medium 各从种子独立起草两篇。测权限恢复、交付质量及单写用量 | 1 | 6 |
| 2 | C1 | Luna 的 L1、L2、E3 初稿。Astra 首审，需要修改时由 Astra 改定，随后进入验收。测同家直接改定的找回与改坏 | 2 | 6 |
| 3 | C2 | 同三篇 Luna 初稿。Carbon Medium 首审，若有必改项由 Luna 修改一次并由 Carbon 复审。测跨家审查和两家用量 | 3 | 9 |
| 4 | C3 | Hydrogen High 从种子新起草三篇。Carbon Medium 审查，Hydrogen 修改，最多两个审查轮次。测 Antigravity 内部分工 | 4 | 12 |
| 5 | C4 | Hydrogen High 从种子新起草三篇。Astra 审查并在需要时改定。测跨家改定的质量及两份订阅参与量 | 3 | 9 |
| 6 | C5 | Sol 的 S1、S2 满分稿。Astra 审查，若有必改项由 Sol 修改并由 Astra 复审。测额外用量、误报与改坏 | 3 | 6 |
| | | **单元合计** | | **48** |
| | | **未分配余量** | | **2** |
| | | **实验硬上限** | | **50** |

完整模型 ID、样本与树哈希在 [stage2-plan.json](../../scripts/eval/stage2-plan.json)。C1、C4 将引擎的轮次设置为 2 以允许首审后改定，`reviewerRevises = true` 使改定后直接验收。C2、C3、C5 按真实门的两轮语义运行，第二次审查仍有必改项时停在 `review_budget`。若引擎重试审查协议，重试消耗该篇预留名额。

C1、C2 使用经济组归档的 `draft_article`，包括 E3 起草完成时的快照。C5 使用第 1 阶段归档的 `final_article`。配对沿用历史稿件复建：验证原种子、归档来源、正文改动路径、历史快照 ID 和预登记的起始 Git 树。工作树在首审前装入并复核配对树，保留原始种子作首审的差异基线。历史起草没有第 2 阶段用量。

启动前将预算和费率复制到新建的 `$TMPDIR/agenthub-quota.stage2.*`。每次在排他锁内检查总量、单元和单篇名额，写入编号并同步账本后才请求创建 CLI 子进程。失败的启动请求也占名额。脚本直接登记实验连接，跳过 CLI 探测。S1b 的 6 篇均尝试运行。若其中发现 Antigravity 权限阻断，C3、C4 跳过，C1、C2、C5 仍照常尝试。

## 在沙箱外运行

在本机普通终端中确认 `codex` 与 `agy` 在 `PATH` 中，并且已有 ChatGPT 和 Antigravity 个人订阅登录。运行这一条：

```sh
cd '/Users/jasonchen/Movies/Agent co-op' && ./scripts/eval/stage2-run.sh
```

脚本会打印实验目录。Hub 数据库、工作树和临时 CLI 登录环境均在该目录下。Codex 沿用隔离的 ChatGPT 订阅设置，Antigravity 沿用个人账号通道。Antigravity 作者及修订使用 `accept-edits`，审查使用 `plan`。实验包装器为 Antigravity 进程施加一层 Seatbelt 以保护原用户目录，并去掉 CLI 的嵌套 `--sandbox`。审查进程额外禁止写入实验稿件所在单篇目录。真实环境中的登录和工具授权由 S1b 实际检验。

每篇及每个单元结束时向 `docs/evaluation/stage2-data/` 增量刷新。退出码 `0` 表示全部计划样本均取得可分析的引擎终态。有效审查因未解决必改项、无进展或要求补料而交回用户，也记录为审查路径的结果。退出码 `2` 表示有跳过或因执行问题未完成的样本，`130` 表示中断，其他非零码表示准备或导出报错。各篇状态和实际 Hub 终态可在导出结果中查看。

## 导出和读数

用脚本打印的目录替换下面的路径。终止后可直接重导，也可在末尾加一个输出路径保存独立副本。

```sh
python3 -B scripts/eval/stage2-report.py '/实际路径/agenthub-quota.stage2.XXXXXXXX'
```

- `status.json` 与 `launches.json` 记录批次状态、跳过及启动预留。
- `usage-codex.json` 与 `usage-agy.json` 分列每次真实调用、模型、原始 usage、完整工作单、来源内嵌结果和费用估算。Codex 未缓存输入取输入减缓存。Antigravity 依第 1 阶段口径将输入和缓存读取分别计入，保留 CLI 原始合计。缺失终局 usage 时成本留空。按归档费率计算，Carbon 依据启动日的新加坡日期应用 12 月 1 日起的费率。Codex 额外 credits 与 Antigravity API 美元估算各自呈现。订阅实际扣减未知。
- `runs.json` 记录每篇的起始分、首审前分、终止快照分、审查回执和逐字段变化。「找回」为起点不正确而终点正确。「新错」为终点出现计分器判定的第三种错值，且相对起点新出现或变成了另一错值。「改坏」为起点正确而终点未保持正确，含缺失，可与新错重叠。另列表中 26 个原始对照字段的改坏数。新起草审查组同时给出从首审前初稿到终点的变化。受阻的终止快照仍可评分，交付状态单独保留。
- `tools.json` 与 `raw-events.jsonl` 保留每个调用的工具记录及原流行号、终局和 usage 事件。费率、引擎构建回执和注册信息随结果保存。

## 离线验证

```sh
python3 -B -m unittest discover -s scripts/eval -p test_stage2.py
./scripts/eval/stage2-run.sh --dry-run
./scripts/eval/stage2-run.sh --dry-run --fixture permission
```

两次演练都由真实 Hub 引擎驱动仓库内的替身，结果默认放在各自实验目录的 `export/`。成功情形应退出 `0`，权限情形应退出 `2`，且 C3、C4 没有调用。已完成 `swift build` 时可给演练命令加 `--link-only`。

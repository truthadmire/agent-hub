# 给 Codex 的任务：第 1 阶段，筛选作者模型

你在 Agent Hub 仓库根目录工作，分支 `review-loop-clarity`。先读：

- `docs/evaluation/economy-pair.md`（刚完成的一轮）
- `docs/evaluation/review-loop-quota-rerun.md`
- `docs/architecture/auto-strategy.md`

复用 `scripts/eval/` 里的实验驱动、加强版长稿种子（3,768 字、34 处预置错误、26 个对照字段）和计分器，不要再改难度或计分规则。

## 目的

找出谁适合当作者：同一篇长稿，各模型**单独一次写完**（`reviewRounds = 0`，单作者、跳过规划），能改对多少、改坏多少、花多少 token。结果用来决定第 2 阶段测哪些“作者＋审查”组合。

## 被测模型

| 连接 | 模型 ID | 档位 |
|---|---|---|
| Codex | `gpt-6.2-sol` | 中档，日常默认 |
| Antigravity | `gemini-4-hydrogen-high` | 便宜档，默认思考级别 high |
| Antigravity | `gemini-4-neon-high` | 中档，默认 high |
| Antigravity | `gemini-4-carbon-medium` | 旗舰，默认 medium |

- 每个模型各跑 **2 次**。
- `gpt-6.2-astra` 和 `gpt-6-luna` 的单写数据直接取自 `economy-pair` 的 A 组和 L 组，不再重跑。在报告里注明数据来源，以及两轮之间的环境差异。
- 用 `agy models` 和 `codex` 的模型目录核实上述 ID 存在。某个 ID 不存在时，改用同族、默认思考级别的 ID，并在报告里写明。
- 每个模型只走它自己的连接，另一家连接在该组里禁用。

## 记录

逐次记录：

- 模型 ID、输入、缓存输入、输出 token、耗时、退出码、Hub 终态；
- 工具调用列表，即读了哪些文件、读了几次；
- 质量：34 处修正数、26 个对照字段被改坏的数量、最终字数、是否保留五节结构。

两家的 token 分开统计，不能直接相加比较。

除原始 token 外，再算一个**按官方费率加权的成本**，作为额度消耗的近似：

- Codex：沿用 `economy-pair` 报告里归档的 OpenAI 额外 credits 费率（`economy-pair-data/credit-rates.json`），未缓存输入、缓存输入、输出分别计价。
- Antigravity：查 Google 官方公布的各模型 API 单价（Hydrogen、Neon、Carbon），连同来源链接和查询日期一起归档。只认官方页面；查不到就写“未知”，不要用第三方博客的数字。

套餐内的实际扣减仍然未知，报告里要注明加权成本只是情景估算。

## 预算与约束（必须遵守）

- 真实 CLI 启动**不超过 16 次**：8 次任务，其余用于探测和必要的重试。开跑前登记预算，用加锁账本硬性封顶。
- 只用已登录的订阅；不使用付费 API key，不修改 `~/.codex`、Antigravity 或系统的配置与凭据。
- 实验数据放在 `$TMPDIR` 下新建的目录，不写入用户真实的 Agent Hub 数据目录。
- 不要 `git commit`、`git push`、切换分支或改写历史，不要删除仓库里已有的文件，不要修改 `Sources/` 下的生产代码。
- 遇到阻断问题时，记录证据后停止相关组别。
- 结束前运行 `swift build` 和 `swift test`，在报告里写结果。

## 交付物

1. **`docs/evaluation/stage1-authors.md`**（中文）：
   - 开头一句话结论：哪个模型的“质量÷token”最好，哪些模型不适合当作者。
   - 六个模型的对照表：每次及平均的修正数、改坏数、token 两种口径、耗时。
   - 各模型漏掉了哪些错误。这一项最重要：它决定了审查在第 2 阶段能找回什么。
   - **第 2 阶段建议**：给出 4 种“作者＋审查（＋改定者）”组合，各附依据。至少包含：
     - 一种跨家组合；
     - 一种“便宜起草、强模型改定”的形态，即审查者直接修改，不交回作者；
     - 一种 Antigravity 内部组合。
2. **原始数据** `docs/evaluation/stage1-authors-data/`：逐次 JSON 或 CSV，并在报告里写出复算命令。

数字必须能从原始数据重新算出来；推测要明确标成推测。

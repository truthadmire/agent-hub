# 给 Codex 的任务：准备第 2 阶段（只准备，不启动任何真实 CLI）

你在 Agent Hub 仓库根目录工作，分支 `review-loop-clarity`。先读：

- `docs/evaluation/stage1-authors.md`
- `docs/evaluation/economy-pair.md`
- `docs/architecture/auto-strategy.md`
- 最近四个提交：
  - `40b9642`：`reviewerRevises`，审查者直接改定；
  - `403bff7`：审查工作单内嵌任务点名的来源文件；
  - `0ae5472`：Antigravity 信任路径同时列出 `/var` 和 `/private/var` 两种写法。

## 重要背景

第 1 阶段 Antigravity 作者受阻，不是模型问题，而是实验环境问题：

- 你运行在 macOS 沙箱里。Antigravity 的 `--sandbox` 会再调用 `sandbox-exec`，嵌套沙箱失败（`sandbox_apply: Operation not permitted`），命令退回非沙箱执行后被拒。
- 此外，trusted 路径与 `/private/var` 解析结果不一致，导致写文件被拒；`0ae5472` 已修复这一项。
- 我已在沙箱外实测：Antigravity 的 `accept-edits` 模式能正常运行命令并写文件。

所以：**本任务只写代码和脚本，不要启动 codex 或 agy 进程**，探测也不要做。真实启动由我在沙箱外执行你准备的脚本。

## 第 2 阶段要跑的单元

所有组都使用同一份加强版长稿种子与冻结计分器。审查工作单会自动内嵌 `brief.md` 和 `notes/interview.md`；你的任务目标里要点名这两个文件，确保来源被内嵌，并在数据里记录工作单是否真的含有它们。

| 编号 | 形态 | 作者 | 审查 | 改定/修改 | 起点 | 次数 |
|---|---|---|---|---|---|---|
| S1b | Antigravity 作者复筛 | `gemini-4-hydrogen-high`、`gemini-4-neon-high`、`gemini-4-carbon-medium` | 无 | — | 新起草 | 各 2 |
| C1 | 便宜起草、强模型改定（同家） | 已保存的 Luna 初稿 | `gpt-6.2-astra` | Astra 直接改定（`reviewerRevises = true`） | 配对：L1、L2、E3 的初稿 | 3 |
| C2 | 跨家审查 | 同上 Luna 初稿 | `gemini-4-carbon-medium` | Luna 修改，最多 2 轮 | 配对：同上 | 3 |
| C3 | Antigravity 内部 | `gemini-4-hydrogen-high` | `gemini-4-carbon-medium` | Hydrogen 修改，最多 2 轮 | 新起草 | 3 |
| C4 | 跨家改定，两份额度都参与 | `gemini-4-hydrogen-high` | `gpt-6.2-astra` | Astra 直接改定 | 新起草 | 3 |
| C5 | 强审查对满分稿的开销与误伤 | 已保存的 Sol 满分稿 S1、S2 | `gpt-6.2-astra` | Sol 修改 | 配对 | 2 |

- 配对单元从已保存稿件的精确树开始（复用你已有的 `paired` 机制），校验起始树哈希。
- 新起草单元走真实引擎：单作者、跳过规划、真实审查门。
- 跨家组合要把作者和审查分配到两家连接；同家组合只启用一家。

## 你要交付的东西

1. **更新 `scripts/eval/` 的驱动**，支持上表的模型分配、`reviewerRevises`、配对起点和跨家路由。
   - 账本加锁封顶：**总真实启动不超过 50 次**。开跑前，把每个单元的启动上限写进 `scripts/eval/stage2-plan.json`。
   - 实验目录放在 `$TMPDIR` 下新建，不写入用户真实的 Agent Hub 数据目录。
2. **`scripts/eval/stage2-run.sh`**：一条命令按上表顺序跑完全部单元。要求：
   - 先跑 S1b；如果 S1b 里 Antigravity 仍有权限阻断，就停止所有依赖 Antigravity 写作的单元（C3、C4），继续其余单元；
   - 每个单元结束后增量导出数据，中途停下也能分析；
   - 退出码表示是否完整跑完。
3. **`scripts/eval/stage2-report.py`**（或扩展现有导出脚本）：从实验目录导出 `docs/evaluation/stage2-data/`，内容包括：
   - 逐次 usage，两家分列；
   - 按官方费率加权的成本，沿用 `stage1-authors-data/rates.json`；
   - 每篇起点分与终点分、找回数、新错和改坏数；
   - 工作单是否内嵌来源；
   - 工具事件。
4. 用 Python 的单元测试或干跑模式（替身 CLI）验证脚本逻辑，不调用真实 CLI。`swift build` 和 `swift test` 必须通过。
5. 在 **`docs/evaluation/stage2-plan.md`** 写清楚：
   - 每个单元测什么；
   - 预算分配；
   - 我需要运行的确切命令；
   - 跑完后如何生成报告。

## 约束

- 不要启动任何真实的 codex 或 agy 进程。
- 不要 `git commit`、`git push`、切换分支或改写历史，不要删除已有文件，不要修改 `Sources/` 下的生产代码。
- 不使用付费 API key，不修改 `~/.codex`、Antigravity 或系统的配置与凭据。

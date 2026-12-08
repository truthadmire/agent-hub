# 给 Codex 的任务：分析第 2 阶段数据并写报告（不启动任何 CLI）

你在 Agent Hub 仓库根目录工作，分支 `review-loop-clarity`。**只读数据、写报告，不要启动 codex 或 agy 进程。**

## 数据

- `docs/evaluation/stage2-data/`：主批次。S1b、C1、C2、C5 跑过；C3、C4 被误判跳过。
- `docs/evaluation/stage2b-data/`：补测批次，只跑 C3、C4。这一批的引擎含 `283d745`（`realpath` 信任路径）和重连修复。
- 计划与口径：`docs/evaluation/stage2-plan.md`、`scripts/eval/stage2-plan.json`。
- 历史对照：
  - `docs/evaluation/stage1-authors.md`：各模型单写；
  - `docs/evaluation/economy-pair.md`：Luna 写＋Astra 审，审查没有拿到来源。

需要的话，用 `scripts/eval/stage2-report.py` 重新导出，或自己写小脚本复算。脚本放在 `scripts/eval/`。

## 已知事实（报告里要如实写）

- 主批次的 S1b-2 不是权限配置问题：Hydrogen 把工作树路径里的 UUID 抄错（把 `4e84` 写成 `478c`），读取一个不存在、且在工作区之外的文件，被拒绝后结束。脚本把它当作“权限阻断”，因而跳过了 C3、C4，所以后来单独补测。
- 主批次的 C5 两篇，修改阶段都因 chatgpt.com 超时失败（“Reconnecting... 2/5”）。当时 Agent Hub 在第一次重连时就把整次执行判为失败，之后已修复。C5 的审查阶段数据完整，修改阶段缺失。
- 第 1 阶段 Antigravity 作者受阻，是 Codex 沙箱嵌套造成的。第 2 阶段改在沙箱外运行，用的是 Agent Hub 的原样参数。

## 要回答的问题

1. **各组合的质量**：
   - 起点分 → 终点分（34 处修正、26 个对照字段改坏、新错）；
   - 审查找回了多少处，误报了多少处（例如对满分稿提必改）；
   - 审查工作单是否确实内嵌了 `brief.md` 和 `notes/interview.md`。
2. **各组合的成本**：
   - 两家各自的原始 token 和按官方费率加权的成本，按阶段拆开；
   - 与单写基线对比：Astra、Sol、Luna、Hydrogen、Neon、Carbon 的单写数据，取自第 1 阶段和 S1b。
3. **两份额度都省、同时交付更好**这个目标，哪种方案最接近？分场景回答：
   - 起草稿有漏错时；
   - 起草稿已经很好时。
4. **给自动方案的规则建议**：结合 `docs/architecture/auto-strategy.md`，具体到：
   - 什么场景用哪个作者、哪个审查者；
   - 要不要审查，审查后由作者修改还是审查者改定；
   - 每条规则附数据依据；
   - 数据不足的地方明确写“数据不足，保守默认”。

## 交付物

- **`docs/evaluation/stage2-combos.md`**（中文）：
  - 开头一句话结论加关键数字；
  - 正文包括组合对照表、质量表、成本表（两家分列）、误报分析、工具事件证据、局限；
  - 最后一节“自动方案规则建议”。
- 复算用的脚本和派生数据放在 `docs/evaluation/stage2-combos-data/`。

## 约束

- 不要启动真实 CLI。不要 `git commit`、`git push`、切换分支或改写历史，不要删除已有文件，不要修改 `Sources/`。
- 数字必须能从原始数据重新算出来；推测要明确标成推测。

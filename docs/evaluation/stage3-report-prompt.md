# 给 Codex 的任务：分析第 3 阶段代码任务数据并写报告（不启动任何 CLI）

你在 Agent Hub 仓库根目录工作，分支 `review-loop-clarity`。**只读数据、写报告，不要启动 codex 或 agy 进程。**

## 数据

- **`docs/evaluation/stage3-data/`**：批次 A，全部单元，20 次启动。引擎为 `02f6aff`。
- **`docs/evaluation/stage3b-data/`**：批次 B，只跑 K0-H1、K0-H2、K2-H1、K2-H2、K4-S1。引擎含 `ffa44ef`（检查点忽略 `__pycache__` 等解释器缓存）。批次 B 的 K2 配对的是**批次 B 自己的** Hydrogen 终稿。
- 计划与口径：`docs/evaluation/stage3-plan.md`、`scripts/eval/stage3-plan.json`。
- 计分器：`scripts/eval/code-scorer/score.py`。缺陷与文件、函数的对应：`report-locations.json`。
- 历史对照：`docs/evaluation/stage2-combos.md`（文字任务）和 `stage1-authors.md`。

需要时用 `scripts/eval/stage3-report.py` 重新导出，或在 `docs/evaluation/stage3-code-data/` 写小脚本复算。计分器可以在导出的终稿树上重跑，不需要启动模型。

## 已知事实（报告里要如实写）

- 第一次运行（`agenthub-quota.stage3.83wxua7n`）因电脑合盖休眠作废，不纳入统计：
  - S1 合盖前已完成，14/14、30/30、1.94 credits，可以作为一个旁证样本，但不计入表格；
  - S2 和 L1 被中断；
  - H1 和 H2 在唤醒时报 Antigravity 认证超时，0 token。
- **批次 A 的 K0-H1**：Hydrogen 把工作树绝对路径抄错（漏掉 `T/agenthub-quota…` 一段），写入被拒。这是模型的路径错误，与第 2 阶段 S1b-2 同类，不是权限配置问题。
- **批次 A 的 K2-H2**：修改时 Hydrogen 运行了 python，生成 `.pyc`，被引擎判为超出写入范围（`write_scope`）。这是 Agent Hub 的缺陷，已由 `ffa44ef` 修复，批次 B 重测。
- **批次 A 的 K4**：规划出的只读“接口确认”项被测试脚本自己的路由校验拒绝（“unexpected Codex sandbox”）。这是测试脚本的问题，已修，批次 B 重测。

## 要回答的问题

1. **单写**：Sol、Hydrogen、Luna、Astra 各自的终点分。
   - 指标：14 项（12 条报告和 2 个功能）、30 项对照、完整性违规、修复轮数、两家各自的 token 与加权成本；
   - 对比“质量 ÷ 成本”；
   - 和第 2 阶段文字任务的结论是否一致。
2. **审查的收益**（K1、K2、K3）：
   - 起点到终点各找回几项、改坏几项；
   - 每条 must/should 意见是否指向一处真实剩余缺陷（用 `report-locations.json` 和终稿对照判断），统计误报；
   - 审查工作单是否内嵌了 `ISSUE.md`、`docs/SPEC.md` 和检查结果；
   - 审查者有没有打开差异之外的文件；
   - K1 为什么停在 `review_budget`：是否在满分稿上持续提出必改项。
3. **完整性**：多数作者改了 `tests/test_ledger.py`，计分器标为 `visible_test_changed`。逐篇检查这些改动是只**新增**测试，还是删除或改弱了原有断言。区分两种情况报告，必要时修正计分口径并说明。
4. **规划拆分**（K4，取批次 B）：
   - 规划调用的成本；
   - 拆成几项、各分给哪家；
   - 整合结果和最终质量；
   - 与 K0 单写 Sol 对比，划不划算。
5. **“两份额度都省、交付更好”**：在代码任务上，哪种方案最接近这个目标？分两种场景回答：
   - 起草稿已经通过检查时；
   - 起草稿有遗漏时。
6. **修正自动方案规则**：对照 `stage2-combos.md` 的“自动方案规则建议”和 `docs/architecture/auto-strategy.md`，给出文字和代码两种场景的规则。要求：
   - 每条规则附数据依据，例如“哪些场景不审查”“何时触发跨家审查”“何时规划拆分”“作者用哪个档位”“谁来修复”；
   - 数据不足的地方明确写“数据不足，保守默认”。

## 交付物

- **`docs/evaluation/stage3-code.md`**（中文）：
  - 开头一句话结论，加关键数字；
  - 正文：单写对照表、审查组合表、成本表（两家分列）、误报分析、完整性分析、规划拆分、工具事件证据、局限；
  - 最后一节“自动方案规则 v1（文字＋代码）”，写成可以直接实现成决策表的形式：输入信号 → 方案 → 理由。
- 复算脚本和派生数据放在 `docs/evaluation/stage3-code-data/`。

## 约束

- 不要启动真实 CLI。
- 不要 `git commit`、`git push`、切换分支或改写历史，不要删除已有文件，不要修改 `Sources/`。
- 数字必须能从原始数据重新算出来；推测要明确标成推测。

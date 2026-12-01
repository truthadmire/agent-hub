# 给 Codex 的补充指令：继续第 3 阶段准备

你上次报告的阻断问题已在提交 `02f6aff` 修复：`repair` 现在跳过 `review` 角色的工作项，修复派给最近的作者角色。K3 中 Astra 改定后检查失败，修复会派给 Luna（`lead`）。回归测试是 `EngineLifecycleTests.testCheckBrokenByReviewerFinalizationGoesBackToAuthor`。

请继续完成 `docs/evaluation/stage3-prepare-prompt.md` 的全部交付物：种子、隐藏计分器、参考解、校准、`stage3-plan.json`、`stage3-run.sh`、`stage3-report.py`、离线干跑、测试，以及 `docs/evaluation/stage3-plan.md`。

要求：

- 删掉 `stage3-plan.md` 里的“阻断问题”一节，改为一句话说明这个修复及其提交号。
- 在干跑里加一个用例：K3 改定后检查失败，修复由 Luna 完成。
- 只有让实验**无法运行**或**数据失真**的问题才算阻断。成本归属、角色选择这类问题，先在计划里记录你的判断，然后继续。

其他约束与原任务相同：不启动真实 CLI，不提交，不修改 `Sources/`。

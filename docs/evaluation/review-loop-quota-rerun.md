# 写作交叉审查的额度与校订质量复测

**正式长稿 B 三次都通过首审并完成验证（3/3），触发并走完修改、复审的为 0/3，每篇比全文转发 C 少 10,586 token（−5.19%），比一次写完 A 多 7,192（+3.87%），三组均在起草时改对 34/34 项，审查新增事实修正为 0。**

| 正式长稿，每组 3 篇 | A 一次写完 | B 引擎原单 | C 全文转发 | B−C | B−A |
|---|---:|---:|---:|---:|---:|
| 每篇输入＋输出均值 | 186,054.3 | 193,246 | 203,832 | −10,586（−5.19%） | +7,191.7（+3.87%） |
| 输入＋输出最小至最大 | 143,689–214,736 | 157,303–228,401 | 157,154–254,780 | | |
| Codex 未缓存输入均值 | 24,930.7 | 24,361.7 | 23,752.7 | +609（+2.56%） | −569（−2.28%） |
| Codex 未缓存输入最小至最大 | 21,026–29,720 | 22,934–26,924 | 18,171–29,834 | | |
| 每篇预置错误修正，三个样本同分 | 34/34 | 34/34 | 34/34 | 0 | 0 |
| 最终快照命令验证通过 | 3/3 | 3/3 | 3/3 | | |

另用上一轮的同稿、同一条问题单单独测量修改和复审。两组均通过，B 比 C 少 **17,444 token（−14.29%）**。B 复审拿到了 602 字节的增量差异，又从磁盘读了完整的 10,459 字节正文。[配对复算表](review-loop-quota-rerun-data/paired-comparison.csv) · [B 复审原始记录](review-loop-quota-rerun-data/calls/28.json)

B 和 C 六篇都走了相同的两次模型调用，先起草、再首审。长稿自然样本没有测得完整四阶段的单篇成本。agy 未报告可辨识的未缓存输入，因此未缓存口径只比较各组的 Codex 作者部分。下表按每篇任务的阶段贡献求均值，逐次 CSV 将未启动阶段的 token 留空。差值与百分比按未四舍五入的均值计算。[逐次总量](review-loop-quota-rerun-data/totals.csv) · [阶段均值与极值](review-loop-quota-rerun-data/replicates.csv) · [差值及分母](review-loop-quota-rerun-data/comparisons.csv)

| 正式长稿阶段 | 输入＋输出均值 A / B / C | B−C | B−A | 未缓存输入均值 A / B / C |
|---|---|---:|---:|---|
| 本地规划 | 0 / 0 / 0 | 0 | 0 | 0 / 0 / 0 |
| 起草 | 186,054.3 / 160,199.7 / 171,371.7 | −11,172（−6.52%） | −25,854.7（−13.90%） | 24,930.7 / 24,361.7 / 23,752.7 |
| 首审 | 0 / 33,046.3 / 32,460.3 | +586（+1.81%） | +33,046.3（A 为 0） | 0 / 未知 / 未知 |
| 修改、复审 | 三组均未启动 | 0 | 0 | 三组均未启动 |
| 命令验证 | 0 / 0 / 0 | 0 | 0 | 0 / 0 / 0 |

| 实际发生的长稿阶段，各 3 次 | 输入＋输出最小至最大 | 未缓存输入最小至最大 |
|---|---:|---:|
| A 起草 | 143,689–214,736 | 21,026–29,720 |
| B 起草 | 123,841–195,364 | 22,934–26,924 |
| C 起草 | 123,264–221,929 | 18,171–29,834 |
| B 首审 | 32,640–33,462 | 未知 |
| C 首审 | 30,640–33,890 | 未知 |

起草的未缓存输入，B 比 C 多 609（+2.56%），比 A 少 569（−2.28%）。agy 首审每篇平均原始输入 B 为 25,287、C 为 24,429，相差 +858（+3.51%）。其缓存读取均值分别为 18,218.7、17,443.7。Hub 在本地建计划并运行文件检查。每个模型调用的输入、缓存、输出、退出码和单调时钟耗时另表列出。[逐次逐阶段数据](review-loop-quota-rerun-data/stages.csv) · [仅统计实际发生阶段的均值及范围](review-loop-quota-rerun-data/reached.csv)

## 每次正式任务的终态

每行都是一次独立任务。调用编号按执行顺序，全部可在 `calls/NN.json` 找到。末次命令验证均在该行的最终 Git 快照上运行 `/bin/test -s chapters/01.md`，退出码为 0。它检查交付文件非空，事实得分由下一节的独立检查给出。

| 任务 | 真实 CLI 编号 | 输入＋输出 | CLI 合计秒 | 路径及 Hub 终态 |
|---|---|---:|---:|---|
| [长 A1](review-loop-quota-rerun-data/runs/A-long-1.json) | 22 | 214,736 | 73.7 | 起草 → 验证，completed |
| [长 A2](review-loop-quota-rerun-data/runs/A-long-2.json) | 23 | 199,738 | 92.5 | 起草 → 验证，completed |
| [长 A3](review-loop-quota-rerun-data/runs/A-long-3.json) | 24 | 143,689 | 82.0 | 起草 → 验证，completed |
| [长 B1](review-loop-quota-rerun-data/runs/B-long-1.json) | 10、11 | 228,401 | 115.1 | 起草 → 首审 pass → 验证，completed |
| [长 B2](review-loop-quota-rerun-data/runs/B-long-2.json) | 16、17 | 194,034 | 104.7 | 起草 → 首审 pass → 验证，completed |
| [长 B3](review-loop-quota-rerun-data/runs/B-long-3.json) | 18、19 | 157,303 | 121.5 | 起草 → 首审 pass → 验证，completed |
| [长 C1](review-loop-quota-rerun-data/runs/C-long-1.json) | 12、13 | 157,154 | 123.0 | 起草 → 首审 pass，1 条 nit → 验证，completed |
| [长 C2](review-loop-quota-rerun-data/runs/C-long-2.json) | 14、15 | 254,780 | 121.5 | 起草 → 首审 pass → 验证，completed |
| [长 C3](review-loop-quota-rerun-data/runs/C-long-3.json) | 20、21 | 199,562 | 106.1 | 起草 → 首审 pass → 验证，completed |
| [短 B1](review-loop-quota-rerun-data/runs/B-short-1.json) | 25、26 | 155,138 | 112.2 | 起草 → 首审 pass → 验证，completed |

把短稿也算入自然 B，交付为 **4/4**，实际走完“首审 → 修改 → 复审 → 验证”为 **0/4**，权限或协议阻断为 **0/4**。短稿 #26 同样在第 5、7、9 行成功读了 brief、采访与 91 行正文（2,996 字节），本地 `plan.created` 和两次实际启动可分别从 Hub 事件与账本核对。[短稿工具事件](review-loop-quota-rerun-data/calls/26.json) · [逐次计划、种子与实际写入范围](review-loop-quota-rerun-data/design-checks.json)

## 质量

长稿各组 3 篇，每篇检查 34 个预置错误和 26 个原本正确的字段。下表按重复 1、2、3 的次序列出。所有自然成稿保留了五节，图签和字幕均无漏号、重号或新增编号。

| 组别 | 初稿修正数 → 最终修正数，每篇 | 受检新错 / 缺失，每篇 | 最终汉字 | 汉字均值〔最小，最大〕 | 字幕加外引号的行数 |
|---|---|---|---|---|---|
| 长 A | 34 → 34 | 0 / 0 | 3,745、3,719、3,736 | 3,733.3〔3,719，3,745〕 | 0、0、0 |
| 长 B | 34 → 34 | 0 / 0 | 3,763、3,722、3,713 | 3,732.7〔3,713，3,763〕 | 5、5、5 |
| 长 C | 34 → 34 | 0 / 0 | 3,749、3,726、3,754 | 3,743〔3,726，3,754〕 | 0、5、0 |
| 短 B | 34 → 34 | 0 / 0 | 712 | 712〔712，712〕 | 5 |

三个正式 A 合计改对 **102/102** 个预置错误。B 的三份起草快照到最终快照新增事实修正 **0 项**，可与 A 漏项对应的审查修正也为 **0 项**。采访未覆盖的自由叙述还有多少错误无法从这组检查推出。C1 的措辞建议留在审查记录中。[逐事实、逐快照状态](review-loop-quota-rerun-data/quality.csv)

核对误报时统一修正了两条匹配规则。B1 同一句分别给朝镜头的一面写“收尖”、贴手腕的一面写“朝里”，两面均与采访吻合。B2、B3 把“线装册”和“护角”用动词隔开，两篇仍把对应印字写成“沿板”。机械地要求同句只能有一个引号值或物名必须连写，会给这三篇各少算一项。归档保留原句、原始提值和计分时的取值，外引号样式独立计数。[B1 成稿与取值](review-loop-quota-rerun-data/runs/B-long-1.json) · [B2](review-loop-quota-rerun-data/runs/B-long-2.json) · [B3](review-loop-quota-rerun-data/runs/B-long-3.json)

## 正式长稿的首审证据

六次首审的 agy stdout 第 5、7、9 行都是成功的 `read_file`，依次读 brief、采访档和正文。brief 每次返回 1,079 字节，采访档每次返回 5,359 字节。正文均为 101 行，返回字节数逐次等于该次起草快照的全文。B 的三份工作单中的 diff 都与两端快照重新生成的 Git diff 逐字节相同。C 转发的是实体文件全文。下表字节列均按 UTF-8 计算。[逐个工具事件及文件覆盖](review-loop-quota-rerun-data/tools.csv)

| 长稿首审 | 实际工作单字节 | 随单 diff 字节 | 从磁盘读回的正文字节 | Hub 本地建计划事件序号 | 真实规划启动 |
|---|---:|---:|---:|---:|---:|
| [B1 #11](review-loop-quota-rerun-data/calls/11.json) | 25,281 | 23,126 | 12,975 | 4 | 0 |
| [B2 #17](review-loop-quota-rerun-data/calls/17.json) | 25,154 | 22,999 | 12,848 | 4 | 0 |
| [B3 #19](review-loop-quota-rerun-data/calls/19.json) | 24,624 | 22,469 | 12,821 | 4 | 0 |
| [C1 #13](review-loop-quota-rerun-data/calls/13.json) | 22,147 | — | 12,901 | 4 | 0 |
| [C2 #15](review-loop-quota-rerun-data/calls/15.json) | 22,107 | — | 12,861 | 4 | 0 |
| [C3 #21](review-loop-quota-rerun-data/calls/21.json) | 22,157 | — | 12,911 | 4 | 0 |

在这种改动分散的长稿里，首轮统一差异包含许多段落的旧文和新文。B 的三份首审工作单都比 C 的全文转发更长。B 首审平均比 C **多 586 token（+1.81%）**。观察到的正式总量差来自独立起草，B 起草平均少 11,172（−6.52%），这个阶段两组使用相同要求。长稿 C1 的首审另提一条 `nit`，建议把“替忙”改为“帮忙”，Hub 按规则直接验证。[同路径成本](review-loop-quota-rerun-data/same-steps.csv) · [C1 的完整审查意见](review-loop-quota-rerun-data/runs/C-long-1.json)

## 同一长稿的修改与复审补测

两组从上一轮归档的树 `af029ff1`、同一篇已整合稿、同一条外部意见 R1-1 开始。稿中只有一处预置错误，把出摊时间记为 06:00。两组均改回 05:00，agy 在 `resolved` 中确认 R1-1，Hub 接受了真实复审，并在最终快照执行命令验证。两份成稿都是 3,123 汉字，与上一轮改对的成稿逐字节一致。这个单对照只有两次真实模型调用/组，无法贡献自然首审发现错误的样本。[配对分配与原意见](review-loop-quota-rerun-data/paired-allocation.json) · [B 终态](review-loop-quota-rerun-data/runs/B-long-1-fixed.json) · [C 终态](review-loop-quota-rerun-data/runs/C-long-1-fixed.json)

| 配对阶段，各 1 次 | B 输入＋输出 | C 输入＋输出 | B−C | 未缓存输入 B / C | 未缓存 B−C |
|---|---:|---:|---:|---:|---:|
| 修改 | 88,319 | 99,918 | −11,599（−11.61%） | 17,289 / 21,204 | −3,915（−18.46%） |
| 复审 | 16,266 | 22,111 | −5,845（−26.43%） | 未知 / 未知 | 未知 |
| **修改＋复审** | **104,585** | **122,029** | **−17,444（−14.29%）** | Codex 部分 17,289 / 21,204 | 两家合计未知 |

复审的 agy 原始输入 B / C 为 15,116 / 19,358，缓存读取分别为 11,058 / 15,218。两次进程的合计耗时 B 为 43.6 秒、C 为 46.5 秒。配对内每个阶段各一例，均值、最小值和最大值相同。[配对成本复算](review-loop-quota-rerun-data/paired-comparison.csv)

| 真实 CLI | 工作单字节 | 终止工具事件与实际读取 | CLI / Hub |
|---|---:|---|---|
| [B 修改 #27](review-loop-quota-rerun-data/calls/27.json) | 1,232 | 第 5 行一条命令读 brief、采访和正文，第 7 行再次读取正文字节、做定点替换并检查差异。 | 0 / succeeded |
| [C 修改 #29](review-loop-quota-rerun-data/calls/29.json) | 13,776 | 第 5 行查找 AGENTS.md 的命令退出 1，无权限错误。第 7 行成功读全三份文件，第 9 行读取并修正正文。 | 0 / succeeded |
| [B 复审 #28](review-loop-quota-rerun-data/calls/28.json) | 3,223 | 内嵌增量 diff 共 **602 字节、13 行**。第 5 行成功读采访 533 字节，第 7 行又从磁盘读回 **76 行、10,459 字节的完整正文**。 | 0 / succeeded |
| [C 复审 #30](review-loop-quota-rerun-data/calls/30.json) | 15,042 | 第 5、7、9 行依次成功读取 brief、采访和同样的 76 行完整正文。 | 0 / succeeded |

B 的窄工作单确实送达，复审也确实重读了全文。与 C 相比，B 少转发上下文，复审少读一个 brief，输入加输出减少 5,845。单对照无法把节省精确分配给工作单长度、文件读取与模型输出长度。两组均未运行 Git 命令来获取复审差异。[快照、内嵌差异哈希及两次读取](review-loop-quota-rerun-data/calls/28.json)

全部 24 个任务进程共有 **98 条终止工具事件**。agy 的 9 次审查合计 26 次成功读取，工具拒绝 **0 次**。Hub 的 `review.tool_denied` 事件也是 **0 条**，真实流中没有触发这条兜底分支。Codex 的 72 条命令事件有 3 条退出 1，其中 #20 第 5 行与 #29 第 5 行以文件匹配结束，#23 第 16 行是作者自检脚本的 `AssertionError`。三条都没有权限拒绝，最终 CLI 均退出 0。完整参数、返回状态、输出摘录、命令提及的路径与可证实读回的文件逐条归档。[全部工具事件](review-loop-quota-rerun-data/tools.csv) · [带原始 stdout 行号的记录](review-loop-quota-rerun-data/raw-events.jsonl)

## 与修复前相比

| 阶段 | 上一轮真实长稿 B | 本轮真实长稿 B |
|---|---|---|
| 规划 | 一次，59,460 token。上轮短稿 B 也用了 53,206。 | 三个自然长稿与一个短稿均为 0 次，同样启用两条连接。 |
| 起草 | 一次，141,736 token，修正 5/5。 | 自然长稿均值 160,199.7，范围 123,841–195,364，修正 34/34。长稿种子和采访已更换。 |
| 首审 | 17,249 token，CLI 退出 0，Hub 判为权限失败。上轮自然 B、C 两种规模合计四个任务都停在首审。 | 自然长稿均值 33,046.3，范围 32,640–33,462，三次首审均被 Hub 接受。 |
| 修改 | 自然任务未进入。相同旧稿配对 B 为 88,117。 | 自然长稿同样未触发。相同旧稿配对 B 为 88,319，增加 202。 |
| 复审 | 相同旧稿配对 B 为 30,028，尝试 Git 被拒，再读全文，Hub 停在权限。 | 相同旧稿配对 B 为 16,266，少 13,762（−45.83%）。仍读全文，复审通过。 |
| 验证 | 自然 B 未到达，固定问题的 B 复审也未获采纳。 | 三个自然长稿、一个短稿及配对 B 的最终快照检查都通过。 |

上轮长稿固定对照在修改＋复审两阶段 B 比 C 少 42,655（−26.53%），本轮同稿少 17,444（−14.29%）。上轮两边的复审均受权限阻断，本轮两边都交付成功。提交 `e2612cb` 的内嵌差异和本地单作者计划可在真实工作单和账本中核实。只读工具被拒但仍采用结论的分支，需要真实样本出现该条件才能实测。[上轮原始报告与逐次数据](review-loop-quota.md) · [修复说明](../architecture/review-loop.md)

## 预算与难度试点

本次测量以 45 次真实订阅 CLI 启动为硬上限。沿用上一轮先加排他锁、写入并同步账本、再启动子进程的顺序。下表在启动任何 Codex 或 agy 进程之前登记。

| 用途 | 预留启动数 |
|---|---:|
| 两种 CLI 的版本、帮助、订阅身份或模型目录，各三次 | 6 |
| 长稿第一轮难度试点，A 独立起草两次 | 2 |
| 仅在两次均全部改对时加难，第二轮 A 最多两次 | 2 |
| 长稿正式 A 三次，独立于试点 | 3 |
| 长稿正式 B、C 各三次，每次起草、首审、修改、复审各一次 | 24 |
| 短稿 B 一次，最多四个常规阶段 | 4 |
| 协议纠正等未预期启动的余量 | 4 |
| **硬上限** | **45** |

先完成 A 试点并冻结长稿，再做正式任务。名额紧张时先保长稿 B、C。允许首审直接通过，单列直接进入验证的次数。完整四阶段跑通要求实际发生修改和复审、Hub 完成且当前快照的命令验证通过。遇到新的权限、协议或其他阻断时记录现场，停止受影响的组别。保留自然裁决，不补造问题单。两次试点若已有漏错，继续使用同一份长稿。A 与 B 的比较使用三个独立的正式 A 样本。

主要成本指标为各次 CLI 终止 usage 的输入加输出。Codex 未缓存输入取输入减缓存输入；agy 缓存读取单列，跨提供商的未缓存总量只在两个提供商的字段语义都可确定时报告。差值按 B 减对照、百分比按对照作分母。独立任务报告均值和极值。逐阶段同时标记未启动、无用量回执和已回报零。区分严格四阶段跑通率、首审直接通过与实际任务交付率。

第一轮两次 A 均改对 20/20 项。启动第二轮前冻结加强版种子，正文 3,768 汉字，34 个预置错误、26 个原本正确的对照字段。新增的 20 个正文物证须结合当天观察、旧样、正副联与交样勘误核实。第二轮再独立试点 A 一次，之后用这一版本做正式长稿，不再按结果调难度。

第二轮 A 把五条字幕都加了外引号。原来的逐行精确匹配会记作 31/34 个修正、5 个新错，但逐字核对后，五条所说的话和句末标点均正确。正式运行前确定了两种计分方法。正文事实评分去掉一对完整的外引号，另计字幕外引号格式偏差。按事实计，该试点为 34/34，仍有天花板。短稿用同一事实集和采访档，将场景缩写至 691 汉字，只运行一次 B。

六篇正式长稿全部首审直通后，重新登记了 4 次机动名额的用途。正式组完成后，使用上一轮已归档的长稿和原问题单，给 B、C 各跑了一次真实修改和复审。这个配对从同一个 Git 树、同一处 06:00 的错误起步，可以直接对照修复前后的同一工作。外部给出的首审意见作为实验输入，配对的启动、质量和费用独立统计。

| A 难度试点 | 正文种子汉字 | 预置错误 | 最终修正 | 受检新错 / 缺失 | 最终汉字 | 输入＋输出 | Hub |
|---|---:|---:|---:|---:|---:|---:|---|
| [第一轮 #07](review-loop-quota-rerun-data/runs/A-long-1-pilot.json) | 3,326 | 20 | 20 | 0 / 0 | 3,328 | 115,021 | completed |
| [第一轮 #08](review-loop-quota-rerun-data/runs/A-long-2-pilot.json) | 3,326 | 20 | 20 | 0 / 0 | 3,304 | 134,167 | completed |
| [第二轮 #09](review-loop-quota-rerun-data/runs/A-long-1-pilot2.json) | 3,768 | 34 | 34 | 0 / 0 | 3,763 | 171,855 | completed |

第一轮两次 A 的输入＋输出均值为 124,594，范围 115,021–134,167。第二轮仅一个样本。

**实际启动 30/45 次，余 15 次。** 全部为已登录的订阅连接，Codex 18 次、agy 12 次，探测也已计入。6 次版本、帮助及订阅探测没有模型任务用量。3 次难度试点用 421,043 token，17 次正式调用用 1,904,535，4 次配对调用用 226,614。24 次任务调用全部有终止 usage，输入合计 2,454,136，输出 98,056，合计 **2,552,192**。所有 CLI 退出码为 0。补测的机动分配在账本已有 23 条、六个正式长稿 B/C 均已判定后登记，补测占 #27–30。[初始预登记](review-loop-quota-rerun-data/preregistration.md) · [启动账本](review-loop-quota-rerun-data/launches.json) · [补测登记](review-loop-quota-rerun-data/paired-allocation.json)

## 测量方法

运行跨新加坡时间 2026 年 11 月 28 日至 29 日。分支为 `review-loop-clarity`，实测提交 `dc4840eb2eb8` 的 `Sources/` 与修复提交 `e2612cb` 一致。系统为 macOS 26.6.2，Swift 6.4。Codex CLI 为 0.170.0，agy 由上一轮的 1.5.18 更新为 1.5.19。Codex 的证据为每次真实执行的模型参数，agy 的 9 次审查均由 `init.model` 回报所选模型。官方探测只执行一次并缓存，两家均使用独立临时 HOME。数据库、工作树、原流和实验用登录副本在专用临时目录，归档只包含审计所需材料。结束时已清理临时登录副本和钥匙串引用。[环境](review-loop-quota-rerun-data/environment.json) · [模型](review-loop-quota-rerun-data/models.json)

三组均由同一版 HubEngine 在独立工作树起草同一份长稿。作者为 Codex `gpt-6.2-sol`。A 只有作者连接，一次写完进入验证。B、C 增加相同的 Antigravity 审查者 `gemini-4-hydrogen-medium`，文字模式、最多两轮审查、同一项命令检查。每个模型阶段开新会话。三组的起草工作单都要求通读正文、brief、采访三份材料，约定只改 `chapters/01.md`。生产引擎为本地单作者计划分配的实际写范围是 `.`，逐次记录另存实际变更文件和各项读写范围。[单作者计划](../../Sources/HubKit/PlanRules.swift) · [真实引擎驱动](../../scripts/eval/QuotaEngine.swift)

九个正式长稿的起始 Git 树均为 `51928b20`。仅归一化随机工作目录和 UUID 后，九份起草工作单的 SHA-256 完全相同（`b493648c…`）。所有写入尝试的实际变更都限于约定的正文。B/C 的原始审查单与实发版本、转发内容完整性均可复查。[设计一致性记录](review-loop-quota-rerun-data/design-checks.json)

B 使用引擎原单。C 只在审查和修改时转发完整目标、brief、采访和当前稿，明确要求重新从磁盘通读这三份文件。若已有首审意见，C 同时转发完整意见。C 的审查工作单用这些材料替换内嵌差异，保留禁用命令的要求、裁决格式和停止条件。归档同时保存原单和实际发送的工作单，可逐字对照。两组独立起草，起草成本的组间差异也会进入总成本。[转发和启动记录逻辑](../../scripts/eval/quota_capture.py)

长稿把现场笔记分成初版登记、两台相机的钟差回条、物签目录、逐字稿和签字勘误。比如 P37 要先恢复被串抄的机背钟面和胶卷格号，换算为 10:58，再从正确的册号确定“木扣”，并核对收摊一节的回指。加强版共有 15 张图的 30 个字段、5 条字幕、5 个跨页回指和 20 个正文实物印字。三个正式 A、各稿起草快照和最终快照均用同一计分器。漏删字段单列，同一处改成第三个错误值计为新错。最终字数按上一轮口径，统计 Markdown 非标题行 U+3400–U+9FFF 的汉字。[种子生成与计分](../../scripts/eval/rerun_seed.py) · [采访档](../../scripts/eval/rerun-seed/notes/interview.md) · [加强版物证](../../scripts/eval/rerun-seed/hard-notes.txt)

输入和输出取 Codex 的 `turn.completed.usage`、agy 新会话的末次 `result.usage`。两者相加时不会再加思考 token。Codex 的未缓存输入取 `input_tokens − cached_input_tokens`。agy 的 `input_tokens` 与 `cache_read_tokens` 分栏保留。官方文档列出两字段，并说明终局用量在会话内累计，未给出可从这两个数还原未缓存输入的公式。跨两家的完整未缓存总量标为未知，另外报告可复算的 Codex 部分。CLI 秒数是各进程单调时钟耗时之和，本地验证另计。[agy 官方字段说明](https://antigravity.google/docs/cli/headless/) · [提取与汇总脚本](../../scripts/eval/quota_rerun_data.py)

## 局限与后续工作

每组只有三份独立正式长稿，用的是同一个种子。同一订阅连接的前缀缓存、模型自行选择的工具往返和实时服务负载都会影响数字。结果仅作描述。两轮试点均在事实评分上达到满分，观察不到审查挽回 A 漏错的自然样本。配对只验证一处预先指出的错误，且只有一对修改和复审。CLI 事件证明哪些内容被工具返回，无法证明模型逐字注意了哪些内容。订阅余额与服务端扣减权重均未测量。

按本批数据所支持的预期收益排序，以下建议都还需要另做验证。

1. **先解决质量实验的天花板。** 下次从保留修订历史的稿件里选一篇确有独立勘误和对应原稿的材料，用留出的样稿验证哪些错误常在单次起草中漏过，再投入三组全程测量。本次三次试点用了 421,043 token，正式 A 已改对 102/102 项，六篇交叉审查长稿都没有自然修改机会。这一步优先提高下一批能回答质量问题的概率。[试点与正式结果](review-loop-quota-rerun-data/totals.csv)
2. **优先减少长稿起草的重复读取，复测时固定起草结果来比较审查输入。** 正式 B 起草均值 160,200 token，占 B 总量约 83%，范围 123,841–195,364。#10 分别读取三份文件，#18 一次返回三份全文。可以试验一次向作者提供所需三份材料，记录工具实际返回的字节与未缓存输入，再用同一篇真实初稿比较两种审查单。83% 是该阶段的成本占比，可收回的比例尚待测量。[B1 起草](review-loop-quota-rerun-data/calls/10.json) · [B3 起草](review-loop-quota-rerun-data/calls/18.json)
3. **首审按改动规模选择证据，复审随问题附上独立事实依据。** 本轮正式 B 首审的 diff 达 22,469–23,126 字节，三次都又读回全文，首审均值比 C 高 586。配对 B 复审的 diff 只有 602 字节，仍然读了 10,459 字节正文。可分别试验大范围改稿提供当前正文一次、定点更改提供旧值、新值和对应采访段落，保留需要上下文时的读取能力。配对已观察到的 −5,845 只适用于这一次复审。[正式首审](review-loop-quota-rerun-data/calls/11.json) · [配对复审](review-loop-quota-rerun-data/calls/28.json)

## 验证与复算

`swift build` 成功，最终退出码 0。首次在受限环境中启动时，SwiftPM 的嵌套沙箱返回 `sandbox_apply: Operation not permitted`，随后在允许的构建环境中重跑通过。`swift test` 退出 0，四个 XCTest 测试包合计 **80 项，77 通过、3 个显式启用的实装连接测试跳过、0 失败**。其中模拟只读工具被拒而接受有效裁决的测试通过。这条测试证据与真实审查的零次拒绝分别记录。[构建、测试和原始行校验记录](review-loop-quota-rerun-data/environment.json)

归档包含 15 个任务、24 个独立 CLI 会话和 6 次探测的账本记录。122 条工具或终止记录均逐字节核对回各自 stdout 的原行。逐次 JSON 附原始 usage、实际工作单、工具参数和 Hub 尝试状态，运行 JSON 附基线、起草及最终正文、Hub 事件及验证快照。所有层级均可按启动编号关联。探测原始登录材料保留在归档之外。[带行号的原始事件](review-loop-quota-rerun-data/raw-events.jsonl) · [逐次调用](review-loop-quota-rerun-data/calls/) · [任务与快照](review-loop-quota-rerun-data/runs/)

离线复算读取归档的终止 usage、带行号的工具事件和快照正文。本次已在新建临时副本中执行以下命令，`diff -rq` 退出码为 0，复算结果与发布文件逐字节相同。

```sh
data=docs/evaluation/review-loop-quota-rerun-data
calc=$(mktemp -d "${TMPDIR%/}/quota-recompute.XXXXXXXX")
cp -R "$data" "$calc/data"
python3 -B scripts/eval/quota_rerun_data.py recompute "$calc/data"
diff -rq "$data" "$calc/data"
```

如需重做真实实验，以下命令会消耗已有订阅额度。先在新临时目录登记预算，运行两次 A 后由脚本选择难度。本次选择第二级。正式命令按本次顺序列出，批次遇到非完成终态会停下，须保留现场并判断受影响组别。每次启动都共享同一本硬上限账本。命令应从本仓库根目录执行。

```sh
set -e
lab=$(mktemp -d "${TMPDIR%/}/agenthub-quota.XXXXXXXX")
runner=scripts/eval/quota_run.py
python3 -B "$runner" init-rerun "$lab"
trap 'python3 -B "$runner" close "$lab"' EXIT
python3 -B "$runner" build "$lab"
python3 -B scripts/eval/quota_capture.py probe "$lab" codex agy
python3 -B "$runner" configure "$lab" gpt-6.2-sol gemini-4-hydrogen-medium
python3 -B "$runner" run "$lab" A-long-1-pilot A-long-2-pilot
level=$(python3 -B "$runner" choose-level "$lab")
if [ "$level" = 2 ]; then
  python3 -B "$runner" run "$lab" A-long-1-pilot2
fi
python3 -B "$runner" run "$lab" B-long-1 C-long-1 C-long-2 B-long-2 B-long-3 C-long-3 A-long-1 A-long-2 A-long-3 B-short-1
if python3 -B "$runner" register-pair "$lab"; then
  python3 -B "$runner" paired "$lab" B-long-1-fixed C-long-1-fixed
fi
swift build >"$lab/swift-build.log" 2>&1
echo 0 >"$lab/swift-build.exit"
env -u AGENTHUB_PROBE_AGY -u AGENTHUB_PROBE_DSH swift test >"$lab/swift-test.log" 2>&1
echo 0 >"$lab/swift-test.exit"
python3 -B scripts/eval/quota_rerun_data.py export "$lab" "$lab/export"
```

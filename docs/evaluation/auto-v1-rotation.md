# 自动方案 v1 实测：作者换到 Hydrogen 后的 Gemini 额度消耗

日期：2026-11-30。数据在 [auto-v1-rotation-data/](auto-v1-rotation-data/)，脚本是 `scripts/eval/rotation_run.py`。

**结论**：

- **选人对了**：方案由 `StrategyRules.decide` 用两家实时额度现场决定，结果把作者交给了 Antigravity 的 Hydrogen High。
- **两次都没交付**：两次运行都在作者这一轮停下，原因相同。Hydrogen 把工作区的绝对路径漏抄了两段，写到了工作区外面。Antigravity 拒绝了这次操作，然后直接结束这一轮。引擎把它记为 `permission`，停下来等用户处理。
- **额度量到了**：真正写了 147 秒的那次，Gemini 7 天额度用掉 **0.97 个百分点**，5 小时额度用掉 **1.90 个百分点**。

## 做法

- 起点：第 3 阶段代码种子（14 项缺陷与需求，隐藏计分，30 项对照），从零开始写。项目检查是原有的 `python3 -B -m unittest discover -s tests`，自动修复 2 次，启动上限 5 次。
- 方案：两家都开，没有指定作者模型，作者连接沿用默认的 Codex。
  - Codex 额度取自它最近的会话日志：7 天窗口已用 91%，是今天 08:38 的读数。
  - Antigravity 额度：先从 shell 跑一次 `agy -p /usage`，把结果存成文件，引擎读这个文件。
  - 模型目录：Antigravity 来自 `agy models`；Codex 是 Luna、Sol、Astra 三个模型。
- 决定：先单独跑 `QuotaEngine --decide`，只做决定，不启动 CLI。框架核对作者是 Antigravity 后，再按这个决定启动任务。
- 额度：任务前后各从 shell 读一次 `/usage`。第 2 次运行直接用第 1 次跑完后的读数作为起点。
- 单次任务后引擎记录的额度在这个框架里取不到。框架给引擎注入了替身 CLI 路径，`HubEngine` 会因此进入替身模式，跳过这一步。Codex 会话日志也是同样的原因取不到。在应用里不受影响。

## 方案

> Hydrogen High 写（Antigravity） · 不审查 · 跳过规划 · 修不好再请 Carbon High

- **选作者的原因**：Codex 7 天额度已用 91%，超过了 90%，作者改用 Antigravity。这一条走的是“额度压力”规则，不是“按每天余量轮换”。昨晚 Codex 还是 78%，那时会按轮换规则选到同一个作者。
- **升级对象**：也换到了 Antigravity。因为 Codex 有压力，升级用的是 Carbon。
- **Carbon 选了 High**：第 3 阶段实测的是 Carbon Medium，但 `ModelTiers.preferredVariants` 的顺序是 high 在前，目录里有 `gemini-4-carbon-high`，所以选了 High。这和代码里“Carbon 实测于 medium”的注释不一致，见“发现”第 2 条。

## 结果

| | 第 1 次 | 第 2 次 |
|---|---|---|
| 启动 | 1 次 Hydrogen High，17 秒 | 1 次 Hydrogen High，153 秒 |
| 停在哪里 | 第一次 `read_file` 就写错路径 | 读完全部文件、跑了测试，做了 7 次编辑。第 31 步写错路径，同一批里另外两个编辑写对了 |
| 结束 | Antigravity：read_file 被拒，没有输出 | Antigravity：write_file 被拒，没有输出 |
| 引擎状态 | `needs_user` · `permission` | `needs_user` · `permission` |
| Token（input / output / 思考 / 缓存读） | 14,567 / 1,306 / 59 / 12,055 | 61,791 / 28,536 / 22,367 / 227,671 |
| 合计 | 15,873 | 90,327 |
| Gemini 7 天 | 78.6384% → 78.6113%，**0.0271 点** | 78.6113% → 77.6367%，**0.9745 点** |
| Gemini 5 小时 | 100% → 99.8915%，**0.1085 点** | 99.8915% → 97.9933%，**1.8982 点** |
| Claude 和 GPT 组 | 未动 | 未动 |
| 留下的改动 | 无 | 3 个文件，隐藏计分 5/14，可见测试 1 个报错 |

**粗估一次完整任务**：第 3 阶段 B 批 Hydrogen 满分稿每篇约 140,600 token。按第 2 次每个点对应的 token 数换算，一次完整的 Hydrogen 代码任务约用 Gemini 7 天额度 **1.5 个点**、5 小时额度 **3 个点**。这只是线性外推，没有实测过完整交付。

**和 Codex 对比**：Codex 一次 Sol 代码任务在 7 天窗口上不到 1 个点（只有整数读数）。Antigravity 读数有小数，单次消耗能看出来。

## 路径错误

- **规律**：工作区路径是 `…/T/agenthub-quota.rotation.<随机>/R1/managed/worktrees/<UUID>/…`。两次被拒的路径都正好少了 `T/agenthub-quota.rotation.<随机>` 这两段，其余部分都对。
- **以前就出现过**：
  - 第 3 阶段 A-H1 的漏法完全一样（见 [stage3-code.md](stage3-code.md) 受阻路径一节）。
  - 第 2 阶段文字任务 S1b-2 也有同类的一次。
- **出错比例**：Hydrogen 写代码一共启动 6 次，3 次因此没有交付，A-H1 和今天这 2 次；另外 3 次都是 14/14。
- **为什么会停**：这类错误一出现，Antigravity 就结束这一轮，不再继续。引擎看到 `permission` 就停下等用户。用户能做的只有重试，因为权限设置本身没有问题。
- **对现在的影响**：自动方案在 Codex 用到 90% 以上时，会把代码作者交给 Hydrogen；两家都有余量时，Antigravity 每天余量更宽也会交给它。所以现在这条路径会被用得更多，而按目前的比例，大约一半任务会卡在这里。

## 发现

1. **需要处理**：Antigravity 拒绝写入或读取工作区外的路径时，如果被拒的路径去掉多余前缀后其实落在工作区内，引擎不应该当作权限故障停下。可选的做法：
   - 保留作者已经写好的部分，在同一个工作区里再起一轮，并在指令里给出正确的工作区路径。
   - 在作者指令里要求只用相对路径。目前不知道 Antigravity 的工具是否接受相对路径，需要先验证。
2. **小问题**：`ModelTiers.preferredVariants` 让 Carbon 选到了 High，但实测数据来自 Medium。应该让各模型系列按自己实测过的变体优先。
3. **框架的局限**：注入替身 CLI 路径会让引擎进入替身模式，单次任务后的额度读取和 Codex 会话日志都取不到。要验证应用里每次任务后记录的额度，需要在应用里真实跑一次。

## 局限

- 2 次运行都没有交付，所以完整任务的额度只能外推，质量这次没有数据。
- 第 2 次和第 1 次相隔约 1 分钟。5 小时窗口在两次之间是连续的，前后读数没有被其他使用混进来：Claude 和 GPT 组没动，读数期间也没有其他 Antigravity 任务。

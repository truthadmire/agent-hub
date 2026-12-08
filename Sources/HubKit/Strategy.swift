import Foundation
import HubProviders

/// Model tiers per connection. The defaults come from the stage 1–3 measurements in docs/evaluation.
public enum ModelTier: String, Codable, CaseIterable, Sendable {
    case economy, standard, strong

    public var title: String {
        switch self {
        case .economy: "便宜档"
        case .standard: "中档"
        case .strong: "强档"
        }
    }
}

public enum ModelTiers {
    /// Model families by connection and tier. A family matches the exact ID or the ID followed by a variant suffix.
    static let families: [ProviderID: [ModelTier: String]] = [
        .codex: [.economy: "gpt-6-luna", .standard: "gpt-6.2-sol", .strong: "gpt-6.2-astra"],
        .antigravity: [.economy: "gemini-4-hydrogen", .standard: "gemini-4-neon", .strong: "gemini-4-carbon"],
    ]
    /// The variant each family was measured at in docs/evaluation (stages 1–3); tried before the others.
    static let measuredVariants = ["gemini-4-hydrogen": "high", "gemini-4-neon": "high", "gemini-4-carbon": "medium"]
    /// Variants tried after the measured one, in order.
    static let preferredVariants = ["high", "medium", "low"]

    /// The catalog model for a tier, or nil when the catalog does not list it. Unknown models are never chosen.
    public static func model(_ provider: ProviderID, tier: ModelTier, catalog: [String]) -> String? {
        guard let family = families[provider]?[tier] else { return nil }
        if catalog.contains(family) { return family }
        let order = [measuredVariants[family]].compactMap { $0 } + preferredVariants
        for variant in order where catalog.contains(family + "-" + variant) { return family + "-" + variant }
        return catalog.filter { $0.hasPrefix(family + "-") }.sorted().first
    }

    public static func tier(of model: String, provider: ProviderID) -> ModelTier? {
        families[provider]?.first { model == $0.value || model.hasPrefix($0.value + "-") }?.key
    }

    /// A short name for summaries: "gpt-6.2-sol" → "Sol", "gemini-4-hydrogen-high" → "Hydrogen High".
    public static func shortName(_ model: String) -> String {
        let parts = model.split(separator: "-").map(String.init)
        guard parts.count >= 3, ["gpt", "gemini"].contains(parts[0]) else { return model }
        return parts.dropFirst(2).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

/// Recent use of one connection, from this machine's attempt records. Subscription balances are unknown.
public struct ProviderUsage: Codable, Equatable, Sendable {
    public var tokens5h = 0
    public var tokens7d = 0
    public var lastQuotaFailure: Date?
    public init(tokens5h: Int = 0, tokens7d: Int = 0, lastQuotaFailure: Date? = nil) {
        self.tokens5h = tokens5h
        self.tokens7d = tokens7d
        self.lastQuotaFailure = lastQuotaFailure
    }
}

/// The plan chosen for one task when it was created, with the reason for each decision.
/// Stored on the task so the result page can compare plan and spend afterwards.
public struct HubStrategy: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable { case auto, manual }
    public var source: Source
    public var workMode: HubWorkMode
    /// Auto plans skip the planner and hand the whole task to one author.
    public var skipsPlanning: Bool
    public var authorProvider: ProviderID?
    public var authorModel: String?
    public var authorTier: ModelTier?
    public var reviewRounds: Int
    public var reviewerRevises: Bool
    /// Code tasks: ask the author to turn the specification's key boundaries into tests.
    public var boundaryTests: Bool
    /// Code tasks: when check repairs run out, one strong reviewer on this connection reviews and finalizes.
    public var escalationProvider: ProviderID?
    public var escalationModel: String?
    public var summary: String
    public var reasons: [String]
    public var decidedAt: Date
}

/// Everything the decision reads. Built at task creation; the decision itself is a pure function.
public struct StrategySignals: Equatable, Sendable {
    public var workMode: HubWorkMode
    public var hasChecks: Bool
    public var sources: [String]
    /// Free (subscription) connections that are signed in, with their model catalogs.
    public var available: [ProviderID: [String]]
    public var usage: [ProviderID: ProviderUsage]
    /// Account quota the CLIs reported: Codex from its session log, Antigravity from `agy -p /usage`.
    public var quota: [ProviderID: ProviderQuota]
    /// The configured lead connection, and whether the user chose it for this task.
    public var leadProvider: ProviderID?
    public var leadPinned: Bool
    /// A model the user set for the lead role (task, project or global settings).
    public var leadModel: String?
    /// Manual plan: review rounds chosen by the user. Nil lets the automatic plan decide.
    public var manualReviewRounds: Int?
    public var manualReviewerRevises: Bool
    public var now: Date
    public init(workMode: HubWorkMode, hasChecks: Bool = false, sources: [String] = [],
                available: [ProviderID: [String]] = [:], usage: [ProviderID: ProviderUsage] = [:],
                quota: [ProviderID: ProviderQuota] = [:], leadProvider: ProviderID? = nil, leadPinned: Bool = false, leadModel: String? = nil,
                manualReviewRounds: Int? = nil, manualReviewerRevises: Bool = false, now: Date = Date()) {
        self.workMode = workMode
        self.hasChecks = hasChecks
        self.sources = sources
        self.available = available
        self.usage = usage
        self.quota = quota
        self.leadProvider = leadProvider
        self.leadPinned = leadPinned
        self.leadModel = leadModel
        self.manualReviewRounds = manualReviewRounds
        self.manualReviewerRevises = manualReviewerRevises
        self.now = now
    }
}

/// Automatic plan v1. The rules and their evidence are in docs/evaluation/stage3-code.md, last section.
public enum StrategyRules {
    /// A connection that reported a quota failure is not chosen as author during this window.
    public static let quotaCooldown: TimeInterval = 5 * 3600
    /// A connection whose reported quota is this full is not chosen as author when another is available.
    /// One automatic Sol code task used under 1 point of Codex's 7-day window (auto-v1-realrun.md); 90% keeps a reserve.
    public static let quotaPressurePercent = 90.0
    /// The connections automatic plans may choose, in default order. Paid API connections are never chosen.
    static let autoProviders: [ProviderID] = [.codex, .antigravity]
    /// The author tier measured as good enough on each connection: Sol on Codex, Hydrogen High on Antigravity.
    static let authorTier: [ProviderID: ModelTier] = [.codex: .standard, .antigravity: .economy]

    public static func decide(_ s: StrategySignals) -> HubStrategy {
        var reasons: [String] = []
        let manual = s.manualReviewRounds != nil
        let failing = Set(s.usage.compactMap { provider, use in
            use.lastQuotaFailure.map { s.now.timeIntervalSince($0) < quotaCooldown } == true ? provider : nil
        })
        let quota = currentQuota(s, model: { intendedModel($0, s) })
        let full = Set(quota.compactMap { $0.value.limitReached || $0.value.usedPercent >= quotaPressurePercent ? $0.key : nil })
        let cooling = failing.union(full)
        func pressure(_ id: ProviderID) -> String {
            if let q = quota[id], full.contains(id) { return "\(id.displayName) " + HubPresentation.quota(q) }
            return "\(id.displayName) 近 5 小时报过额度受限"
        }

        // 1. User choices and availability.
        var provider: ProviderID?
        var model: String?
        if manual {
            provider = s.leadProvider
        } else if s.leadPinned, let lead = s.leadProvider {
            provider = lead
            reasons.append("你为这个任务指定了 \(lead.displayName) 作为作者连接。")
        } else if let lead = s.leadProvider, !autoProviders.contains(lead) {
            provider = lead
            reasons.append("设置里的作者连接是 \(lead.displayName)，自动方案不替你改用其他连接。")
        } else {
            let ready = autoProviders.filter { s.available[$0] != nil }
            let order = s.leadProvider.map { lead in [lead] + ready.filter { $0 != lead } } ?? ready
            let candidates = order.filter { s.available[$0] != nil }
            let open = candidates.filter { !cooling.contains($0) }
            if var pick = open.first {
                // Both quotas known and no author model set. With a measured task share on every connection, use the one
                // where this task takes the least of a day's quota; otherwise the one with more quota per day left.
                let rooms = open.map { id in quota[id].flatMap { dailyRoom($0, now: s.now) } }
                let loads = open.map { id in quota[id].flatMap { taskLoad(id, s, quota: $0) } }
                if (s.leadModel ?? "").isEmpty, open.count > 1, let first = loads[0], loads.allSatisfy({ $0 != nil }) {
                    let best = open.indices.min { loads[$0]!.ofDay < loads[$1]!.ofDay }!
                    let described = open.indices.map { "\(open[$0].displayName) " + loadText(loads[$0]!) }.joined(separator: "；")
                    if best != 0, first.ofDay >= loads[best]!.ofDay * rotationMargin { pick = open[best] }
                    reasons.append("按这个任务约占各家周额度的比例选作者：\(described)。" + (pick == open[best]
                        ? "作者用占比更小的 \(pick.displayName)。"
                        : "相差不到 \(Int(((rotationMargin - 1) * 100).rounded()))%，作者用 \(pick.displayName)（\(s.leadProvider == pick ? "设置里的作者连接" : "默认顺序")）。"))
                } else if (s.leadModel ?? "").isEmpty, open.count > 1, let first = rooms[0], rooms.allSatisfy({ $0 != nil }) {
                    let best = open.indices.max { rooms[$0]!.perDay < rooms[$1]!.perDay }!
                    let described = open.indices.map { "\(open[$0].displayName) " + roomText(rooms[$0]!) }.joined(separator: "；")
                    if best != 0, rooms[best]!.perDay >= first.perDay * rotationMargin {
                        pick = open[best]
                        reasons.append("两家额度都有余量，按到重置前平均每天可用的额度比较：\(described)。作者用余量更宽的 \(pick.displayName)，另一家留着。")
                    } else {
                        reasons.append("两家额度都有余量：\(described)。相差不到 \(Int(((rotationMargin - 1) * 100).rounded()))%，作者用 \(pick.displayName)（\(s.leadProvider == pick ? "设置里的作者连接" : "默认顺序")）。")
                    }
                } else if let lead = s.leadProvider, s.available[lead] == nil, lead != pick {
                    reasons.append("设置里的作者连接 \(lead.displayName) 尚未连接，作者改用 \(pick.displayName)。")
                } else if let skipped = candidates.first, skipped != pick {
                    reasons.append(pressure(skipped) + "，作者改用 \(pick.displayName)。")
                } else if candidates.count > 1 {
                    reasons.append("两个连接都可用，作者用 \(pick.displayName)（\(s.leadProvider == pick ? "设置里的作者连接" : "默认顺序")）。")
                }
                provider = pick
            } else if let first = candidates.first {
                provider = first
                reasons.append(candidates.map(pressure).joined(separator: "；") + "。仍按设置使用 \(first.displayName)，可能需要等待额度恢复。")
            } else {
                provider = s.leadProvider
                reasons.append("还没有检测到已登录的连接，先按设置使用 \(s.leadProvider?.displayName ?? "默认连接")，开始时再检测。")
            }
        }
        var tier: ModelTier?
        if let chosen = s.leadModel, !chosen.isEmpty, provider == s.leadProvider {
            model = chosen
            tier = provider.flatMap { ModelTiers.tier(of: chosen, provider: $0) }
            reasons.append("作者模型沿用你的设置：\(chosen)。")
        } else if manual {
            // Said after the manual-plan line below.
        } else if let provider, let wanted = authorTier[provider] {
            let catalog = s.available[provider] ?? []
            model = ModelTiers.model(provider, tier: wanted, catalog: catalog)
            tier = model == nil ? nil : wanted
            if let model {
                reasons.append(authorEvidence(provider: provider, mode: s.workMode, model: model))
            } else {
                reasons.append("\(provider.displayName) 的模型目录里没有\(wanted.title)模型，使用 CLI 默认模型。")
            }
        }

        // 2. Drafting and planning.
        let skipsPlanning = !manual
        if skipsPlanning {
            reasons.append(s.workMode == .text
                ? "跳过规划，一人写完：文字任务拆分没有收益，规划每次约 5.3 万到 5.9 万 token。"
                : "跳过规划，一人写完：第 3 阶段规划拆成 5 项，得分与 Sol 单写相同（14/14），成本约为 2 倍，还要人工验收。")
        }

        // 3. Checks and review.
        let rounds: Int
        if manual, let chosen = s.manualReviewRounds {
            rounds = min(HubEngine.reviewRoundCap, max(0, chosen))
            reasons.insert(rounds == 0 ? "你选择了手动方案：不审查。"
                : "你选择了手动方案：交叉审查最多 \(rounds) 轮" + (s.manualReviewerRevises ? "，审查者直接改定。" : "，必改问题交回作者修改。"), at: 0)
            if model == nil { reasons.append("作者使用设置里的连接和 CLI 默认模型。") }
            reasons.append("手动方案沿用原有规划规则：只有一个连接或写作开了审查时一人完成，代码任务在两个连接下先规划再分工。")
        } else {
            rounds = 0
            switch s.workMode {
            case .code where s.hasChecks:
                reasons.append("不做模型审查：项目有命令检查，失败时交回作者修复。第 3 阶段 Hydrogen 满分稿再加 Astra 审查，每篇多花 4.9 到 11 credits，得分不变。")
            case .code:
                reasons.append("不做模型审查。没有检测到项目检查命令，数据不足，保守默认；建议在项目设置里配置检查命令。")
            case .text:
                reasons.append(s.sources.isEmpty
                    ? "不做模型审查：没有附来源文件，审查缺少核对依据（无来源的强审查实测找回 0/18）。"
                    : "不做模型审查：第 2 阶段满分初稿再审查没有找回任何一处，成本多约 65%。需要逐条核对来源时，可改为手动方案开启审查。")
            case .auto:
                reasons.append("工作类型未定，数据不足，保守默认：不审查。")
            }
        }
        let boundaryTests = s.workMode == .code && !manual
        if boundaryTests {
            reasons.append("要求作者把规格里的关键边界写成测试：第 3 阶段 Luna 一篇可见测试全过，仍漏了 06:00 夜班边界。")
        }
        var escalation: (provider: ProviderID, model: String)?
        if !manual, s.workMode == .code, s.hasChecks {
            for candidate in autoProviders where s.available[candidate] != nil && !cooling.contains(candidate) {
                if let strong = ModelTiers.model(candidate, tier: .strong, catalog: s.available[candidate] ?? []) {
                    escalation = (candidate, strong)
                    break
                }
            }
            if let escalation {
                let name = ModelTiers.shortName(escalation.model)
                reasons.append(escalation.provider == .codex
                    ? "检查修复用完仍不通过时，升级一次：\(name) 审查并直接改定。第 3 阶段 K3 用这个办法追回漏项且没有回归，每篇约多 10 credits。"
                    : "检查修复用完仍不通过时，升级一次：\(name)（\(escalation.provider.displayName)）审查并直接改定。它改定的效果数据不足，保守只升级一次。")
            }
        }

        // 4. Quota and observed use.
        let observed = autoProviders.compactMap { id -> String? in
            if let q = quota[id] { return "\(id.displayName) " + HubPresentation.quota(q) }
            guard let use = s.usage[id], use.tokens7d > 0 else { return nil }
            return "\(id.displayName) 本机近 5 小时 \(tokens(use.tokens5h))、7 天 \(tokens(use.tokens7d)) token（未读到额度）"
        }
        if !observed.isEmpty {
            reasons.append("额度：" + observed.joined(separator: "；") + "。用到 \(Int(quotaPressurePercent))% 以上或报额度受限时，作者改用另一家；两家都读到额度时，选这个任务占比更小的一家。")
        }

        return HubStrategy(source: manual ? .manual : .auto, workMode: s.workMode, skipsPlanning: skipsPlanning,
                           authorProvider: provider, authorModel: model, authorTier: tier,
                           reviewRounds: rounds, reviewerRevises: manual && s.manualReviewerRevises,
                           boundaryTests: boundaryTests,
                           escalationProvider: escalation?.provider, escalationModel: escalation?.model,
                           summary: summary(provider: provider, model: model, rounds: rounds, skipsPlanning: skipsPlanning,
                                            revises: manual && s.manualReviewerRevises, escalation: escalation?.model),
                           reasons: reasons, decidedAt: s.now)
    }

    static func authorEvidence(provider: ProviderID, mode: HubWorkMode, model: String) -> String {
        let name = ModelTiers.shortName(model)
        switch (provider, mode) {
        case (.codex, .text): return "作者用 \(name)：第 2 阶段长稿 2 篇满分，约 2.32 credits/篇；真实论文写作 2 篇硬性检查全过，约 3.7 credits/篇，Astra max 要 87.7 credits。"
        case (.codex, _): return "作者用 \(name)：第 3 阶段代码任务 2 篇都是 14/14，约 3.32 credits/篇；Astra 同分要 11.37 credits。"
        case (.antigravity, .text): return "作者用 \(name)：第 2 阶段长稿满分，约 0.39 美元/篇。"
        case (.antigravity, _): return "作者用 \(name)：第 3 阶段代码任务 2 篇都是 14/14，约 0.53 美元/篇。"
        default: return "作者用 \(name)。"
        }
    }

    /// The model an author on this connection would use: the user's model for the lead connection, else the measured tier.
    static func intendedModel(_ id: ProviderID, _ s: StrategySignals) -> String? {
        if id == s.leadProvider, let chosen = s.leadModel, !chosen.isEmpty { return chosen }
        return authorTier[id].flatMap { ModelTiers.model(id, tier: $0, catalog: s.available[id] ?? []) }
    }

    /// Quota readings still inside their window, narrowed to the model group the author would use.
    /// A reading whose window has reset says nothing about now.
    static func currentQuota(_ s: StrategySignals, model: (ProviderID) -> String? = { _ in nil }) -> [ProviderID: ProviderQuota] {
        var result: [ProviderID: ProviderQuota] = [:]
        for (id, reading) in s.quota {
            let q = reading.scoped(toModel: model(id))
            let current: Bool
            if let reset = q.tightest?.resetsAt { current = reset > s.now } else { current = s.now.timeIntervalSince(q.observedAt) < 7 * 86400 }
            if current { result[id] = q }
        }
        return result
    }

    /// Another connection takes the author role only when it is this much better.
    public static let rotationMargin = 1.25

    /// Points of the 7-day quota one task takes with the measured author model. Codex: 2.3–4.0 credits a task at about
    /// 94 credits a point on the Pro Lite plan. Antigravity: `/usage` readings around single tasks, 0.2–0.5 (text) and
    /// 0.5–1.3 (code). Evidence: docs/evaluation/academic-paper.md, auto-v1-rotation.md, real-acceptance.md.
    static let taskPoints: [ProviderID: (text: Double, code: Double)] = [.codex: (0.04, 0.04), .antigravity: (0.4, 0.5)]
    static let measuredCodexPlan = "prolite"

    struct Load: Equatable { var points: Double; var room: Room; var ofDay: Double }

    /// The task's share of one day's quota in the weekly window. Nil when the share was not measured: another Codex plan,
    /// a model outside the measured tier, or no weekly reading.
    static func taskLoad(_ id: ProviderID, _ s: StrategySignals, quota q: ProviderQuota) -> Load? {
        guard let measured = taskPoints[id], intendedModel(id, s) != nil,
              id != .codex || q.plan == nil || q.plan == measuredCodexPlan else { return nil }
        var weekly = q
        weekly.windows = q.windows.filter { $0.windowMinutes == 7 * 1440 }
        guard let room = dailyRoom(weekly, now: s.now), room.perDay > 0 else { return nil }
        let points = s.workMode == .text ? measured.text : measured.code
        return Load(points: points, room: room, ofDay: points / room.perDay)
    }

    static func loadText(_ l: Load) -> String {
        "约 \(String(format: "%g", l.points)) 个百分点，" + roomText(l.room) + String(format: "，占一天可用额度的 %.1f%%", l.ofDay * 100)
    }

    struct Room: Equatable { var left: Double; var days: Double; var perDay: Double }

    /// The binding window's remaining share spread over the days until it resets. A window about to reset counts as
    /// plenty: what is left would be lost anyway. Windows without a reset time count their full length.
    static func dailyRoom(_ q: ProviderQuota, now: Date) -> Room? {
        if q.limitReached { return Room(left: 0, days: 1, perDay: 0) }
        return q.windows.map { w -> Room in
            let left = max(0, 100 - w.usedPercent)
            let days = max(1.0 / 24, w.resetsAt.map { $0.timeIntervalSince(now) / 86400 } ?? Double(w.windowMinutes ?? 7 * 1440) / 1440)
            return Room(left: left, days: days, perDay: left / days)
        }.min { $0.perDay < $1.perDay }
    }

    static func roomText(_ r: Room) -> String {
        let when = r.days < 1 ? "\(max(1, Int((r.days * 24).rounded()))) 小时后重置" : String(format: "%.1f 天后重置", r.days)
        return "剩 \(Int(r.left.rounded()))%，\(when)（每天约 \(Int(r.perDay.rounded()))%）"
    }

    static func summary(provider: ProviderID?, model: String?, rounds: Int, skipsPlanning: Bool, revises: Bool,
                        escalation: String? = nil) -> String {
        let author = model.map(ModelTiers.shortName) ?? "默认模型"
        var parts = [author + (model == nil ? "写" : " 写") + (provider.map { "（\($0.displayName)）" } ?? "")]
        parts.append(rounds == 0 ? "不审查" : "交叉审查 \(rounds) 轮" + (revises ? "，审查者改定" : ""))
        if skipsPlanning { parts.append("跳过规划") }
        if let escalation { parts.append("修不好再请 " + ModelTiers.shortName(escalation)) }
        return parts.joined(separator: " · ")
    }

    static func tokens(_ value: Int) -> String { HubPresentation.tokens(value) }

    /// Tokens and quota failures per connection over the last 5 hours and 7 days.
    public static func usage(_ tasks: [HubTask], now: Date = Date()) -> [ProviderID: ProviderUsage] {
        providerUsage(in: tasks, now: now)
    }

    static func providerUsage<T: UsageTask>(in tasks: [T], now: Date) -> [ProviderID: ProviderUsage] {
        var result: [ProviderID: ProviderUsage] = [:]
        for attempt in tasks.lazy.flatMap(\.attempts) {
            let at = attempt.endedAt ?? attempt.startedAt
            let age = now.timeIntervalSince(at)
            guard age >= 0, age < 7 * 86400 else { continue }
            var use = result[attempt.provider] ?? ProviderUsage()
            let spent = (attempt.inputTokens ?? 0) + (attempt.outputTokens ?? 0)
            use.tokens7d += spent
            if age < 5 * 3600 { use.tokens5h += spent }
            if attempt.failureKind == "quota", use.lastQuotaFailure.map({ $0 < at }) ?? true { use.lastQuotaFailure = at }
            result[attempt.provider] = use
        }
        return result
    }
}

extension HubWorkMode {
    /// Build manifests at the repository root: their presence means a software project, whatever else it holds.
    static let codeManifests: Set<String> = ["Package.swift", "package.json", "pyproject.toml", "setup.py", "setup.cfg",
                                             "Cargo.toml", "go.mod", "pom.xml", "build.gradle", "build.gradle.kts",
                                             "Gemfile", "composer.json", "CMakeLists.txt", "requirements.txt"]

    /// Resolves `auto` from the repository's files. A tree that is mostly prose (a paper with its bibliography,
    /// data tables and a helper script or two) is writing; a build manifest or mostly source files means code.
    /// Large trees count as code.
    public static func detect(root: URL, limit: Int = 2000) -> HubWorkMode {
        var prose = 0, source = 0, files = 0
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        while let url = walker?.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            files += 1
            if files > limit { return .code }
            let path = url.path
            if walker?.level == 1, codeManifests.contains(url.lastPathComponent) { return .code }
            if isProse(path) { prose += 1 } else if !isWritingSupport(path) { source += 1 }
        }
        return prose > 0 && source * 4 <= prose ? .text : .code
    }
}

/// Repository facts the decision needs. Reading them walks the tree, so callers compute them off the main thread.
public struct RepositoryFacts: Equatable, Sendable {
    public var workMode: HubWorkMode
    public var hasChecks: Bool
    public init(workMode: HubWorkMode, hasChecks: Bool) {
        self.workMode = workMode
        self.hasChecks = hasChecks
    }

    public static func read(project: HubProject, configuration: HubConfiguration) -> RepositoryFacts {
        let root = URL(fileURLWithPath: project.path)
        let setting = project.workMode ?? .auto
        let mode = setting == .auto ? HubWorkMode.detect(root: root) : setting
        let configured = !(configuration.verificationCommands ?? []).isEmpty
        return RepositoryFacts(workMode: mode, hasChecks: configured || !ProjectTools.detect(in: root).checks.isEmpty)
    }
}

extension StrategyRules {
    /// The configuration a task will run with before it starts: defaults, global, project, then task overrides.
    public static func configuration(task: HubTask, project: HubProject, global: HubConfiguration) -> HubConfiguration {
        HubConfiguration.balanced.overriding(with: global).overriding(with: project.configuration).overriding(with: task.overrides)
    }

    public static func signals(task: HubTask, project: HubProject, global: HubConfiguration, facts: RepositoryFacts,
                               connections: [ProviderID: ProviderConnection], history: [HubTask], quota: [ProviderID: ProviderQuota] = [:],
                               manualReviewRounds: Int?, manualReviewerRevises: Bool, now: Date = Date()) -> StrategySignals {
        signals(task: task, project: project, global: global, facts: facts, connections: connections,
                usage: usage(history, now: now), quota: quota, manualReviewRounds: manualReviewRounds,
                manualReviewerRevises: manualReviewerRevises, now: now)
    }

    package static func signals(task: HubTask, project: HubProject, global: HubConfiguration, facts: RepositoryFacts,
                                connections: [ProviderID: ProviderConnection], usage: [ProviderID: ProviderUsage],
                                quota: [ProviderID: ProviderQuota], manualReviewRounds: Int?,
                                manualReviewerRevises: Bool, now: Date) -> StrategySignals {
        let config = configuration(task: task, project: project, global: global)
        let disabled = Set(config.disabledProviders ?? [])
        var available: [ProviderID: [String]] = [:]
        for (id, connection) in connections where connection.configured && connection.auth == .subscription && !disabled.contains(id) {
            available[id] = connection.models
        }
        let root = URL(fileURLWithPath: project.path)
        let sources = ReviewRules.referencePaths(in: task, exists: { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) },
                                                 excluding: [])
        return StrategySignals(workMode: facts.workMode, hasChecks: facts.hasChecks, sources: sources, available: available,
                               usage: usage, quota: quota, leadProvider: config.roles["lead"],
                               leadPinned: task.overrides.roles["lead"] != nil, leadModel: config.models["lead"],
                               manualReviewRounds: manualReviewRounds, manualReviewerRevises: manualReviewerRevises, now: now)
    }

    /// Records the plan on the task and, for automatic plans, routes the author role to the chosen connection and model.
    public static func apply(_ plan: HubStrategy, to task: inout HubTask) {
        task.strategy = plan
        task.reviewRounds = plan.reviewRounds
        task.reviewerRevises = plan.reviewerRevises
        guard plan.source == .auto, let provider = plan.authorProvider else { return }
        task.overrides.roles["lead"] = provider
        if let model = plan.authorModel { task.overrides.models["lead"] = model }
    }
}

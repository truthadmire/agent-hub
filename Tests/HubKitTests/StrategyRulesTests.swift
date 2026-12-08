import XCTest
@testable import HubProviders
@testable import HubKit

final class StrategyRulesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let codexCatalog = ["gpt-6-luna", "gpt-6.2-sol", "gpt-6.2-astra"]
    private let agyCatalog = ["gemini-4-hydrogen-low", "gemini-4-hydrogen-high", "gemini-4-neon-high", "gemini-4-carbon-medium"]

    private struct Row {
        let name: String
        let signals: StrategySignals
        let provider: ProviderID?
        let model: String?
        let rounds: Int
        let skipsPlanning: Bool
        let source: HubStrategy.Source
    }

    func testDecisionTable() {
        let both: [ProviderID: [String]] = [.codex: codexCatalog, .antigravity: agyCatalog]
        let recentQuota = ProviderUsage(tokens5h: 10, tokens7d: 10, lastQuotaFailure: now.addingTimeInterval(-3600))
        let oldQuota = ProviderUsage(tokens5h: 0, tokens7d: 10, lastQuotaFailure: now.addingTimeInterval(-6 * 3600))
        let rows: [Row] = [
            Row(name: "code, checks, both connections → Sol alone",
                signals: .init(workMode: .code, hasChecks: true, available: both, leadProvider: .codex, now: now),
                provider: .codex, model: "gpt-6.2-sol", rounds: 0, skipsPlanning: true, source: .auto),
            Row(name: "code without checks → conservative, no review",
                signals: .init(workMode: .code, available: both, leadProvider: .codex, now: now),
                provider: .codex, model: "gpt-6.2-sol", rounds: 0, skipsPlanning: true, source: .auto),
            Row(name: "text with sources → Sol alone, no review",
                signals: .init(workMode: .text, sources: ["notes/interview.md"], available: both, leadProvider: .codex, now: now),
                provider: .codex, model: "gpt-6.2-sol", rounds: 0, skipsPlanning: true, source: .auto),
            Row(name: "only Antigravity → Hydrogen High",
                signals: .init(workMode: .code, hasChecks: true, available: [.antigravity: agyCatalog], leadProvider: .codex, now: now),
                provider: .antigravity, model: "gemini-4-hydrogen-high", rounds: 0, skipsPlanning: true, source: .auto),
            Row(name: "Codex in quota cooldown → Antigravity",
                signals: .init(workMode: .code, hasChecks: true, available: both, usage: [.codex: recentQuota], leadProvider: .codex, now: now),
                provider: .antigravity, model: "gemini-4-hydrogen-high", rounds: 0, skipsPlanning: true, source: .auto),
            Row(name: "quota failure older than the cooldown is ignored",
                signals: .init(workMode: .code, hasChecks: true, available: both, usage: [.codex: oldQuota], leadProvider: .codex, now: now),
                provider: .codex, model: "gpt-6.2-sol", rounds: 0, skipsPlanning: true, source: .auto),
            Row(name: "both cooling → stay on the configured connection",
                signals: .init(workMode: .text, available: both, usage: [.codex: recentQuota, .antigravity: recentQuota], leadProvider: .codex, now: now),
                provider: .codex, model: "gpt-6.2-sol", rounds: 0, skipsPlanning: true, source: .auto),
            Row(name: "configured lead Antigravity is respected",
                signals: .init(workMode: .text, available: both, leadProvider: .antigravity, now: now),
                provider: .antigravity, model: "gemini-4-hydrogen-high", rounds: 0, skipsPlanning: true, source: .auto),
            Row(name: "pinned lead wins over cooldown",
                signals: .init(workMode: .code, available: both, usage: [.codex: recentQuota], leadProvider: .codex, leadPinned: true, now: now),
                provider: .codex, model: "gpt-6.2-sol", rounds: 0, skipsPlanning: true, source: .auto),
            Row(name: "user model wins over tier mapping",
                signals: .init(workMode: .code, available: both, leadProvider: .codex, leadModel: "gpt-6-luna", now: now),
                provider: .codex, model: "gpt-6-luna", rounds: 0, skipsPlanning: true, source: .auto),
            Row(name: "user model for another connection is dropped when the author moves",
                signals: .init(workMode: .code, available: [.antigravity: agyCatalog], leadProvider: .codex, leadModel: "gpt-6-luna", now: now),
                provider: .antigravity, model: "gemini-4-hydrogen-high", rounds: 0, skipsPlanning: true, source: .auto),
            Row(name: "tier missing from catalog → CLI default model",
                signals: .init(workMode: .code, available: [.codex: ["gpt-5"]], leadProvider: .codex, now: now),
                provider: .codex, model: nil, rounds: 0, skipsPlanning: true, source: .auto),
            Row(name: "paid DSH lead is never swapped",
                signals: .init(workMode: .code, available: both, leadProvider: .dsh, now: now),
                provider: .dsh, model: nil, rounds: 0, skipsPlanning: true, source: .auto),
            Row(name: "nothing detected yet → configured lead",
                signals: .init(workMode: .code, leadProvider: .codex, now: now),
                provider: .codex, model: nil, rounds: 0, skipsPlanning: true, source: .auto),
            Row(name: "manual review rounds keep the engine's own planning",
                signals: .init(workMode: .text, available: both, leadProvider: .codex, leadModel: "gpt-6-luna",
                               manualReviewRounds: 2, manualReviewerRevises: true, now: now),
                provider: .codex, model: "gpt-6-luna", rounds: 2, skipsPlanning: false, source: .manual),
            Row(name: "manual review is capped",
                signals: .init(workMode: .code, available: both, leadProvider: .codex, manualReviewRounds: 9, now: now),
                provider: .codex, model: nil, rounds: HubEngine.reviewRoundCap, skipsPlanning: false, source: .manual),
            Row(name: "manual plan without review keeps the engine's planning",
                signals: .init(workMode: .code, hasChecks: true, available: both, leadProvider: .codex, manualReviewRounds: 0, now: now),
                provider: .codex, model: nil, rounds: 0, skipsPlanning: false, source: .manual),
        ]
        for row in rows {
            let plan = StrategyRules.decide(row.signals)
            XCTAssertEqual(plan.authorProvider, row.provider, row.name)
            XCTAssertEqual(plan.authorModel, row.model, row.name)
            XCTAssertEqual(plan.reviewRounds, row.rounds, row.name)
            XCTAssertEqual(plan.skipsPlanning, row.skipsPlanning, row.name)
            XCTAssertEqual(plan.source, row.source, row.name)
            XCTAssertFalse(plan.reasons.isEmpty, row.name)
            XCTAssertEqual(plan, StrategyRules.decide(row.signals), "deterministic: " + row.name)
        }
    }

    func testReasonsCarryEvidenceAndSummaryNamesTheAuthor() {
        let plan = StrategyRules.decide(.init(workMode: .code, hasChecks: true, available: [.codex: ["gpt-6-luna", "gpt-6.2-sol"]],
                                              usage: [.codex: ProviderUsage(tokens5h: 120_000, tokens7d: 1_500_000)],
                                              leadProvider: .codex, now: now))
        XCTAssertEqual(plan.summary, "Sol 写（Codex） · 不审查 · 跳过规划")
        XCTAssertNil(plan.escalationModel, "no strong model in this catalog")
        XCTAssertTrue(plan.boundaryTests)
        XCTAssertTrue(plan.reasons.contains { $0.contains("3.32 credits") })
        XCTAssertTrue(plan.reasons.contains { $0.contains("12.0 万") && $0.contains("150.0 万") })
        let manual = StrategyRules.decide(.init(workMode: .text, available: [.codex: codexCatalog], leadProvider: .codex,
                                                manualReviewRounds: 2, manualReviewerRevises: true, now: now))
        XCTAssertEqual(manual.summary, "默认模型写（Codex） · 交叉审查 2 轮，审查者改定")
        XCTAssertFalse(manual.boundaryTests)
        XCTAssertTrue(manual.reviewerRevises)
    }

    func testReportedQuotaMovesTheAuthorAndPicksTheEscalation() {
        let both: [ProviderID: [String]] = [.codex: codexCatalog, .antigravity: agyCatalog]
        func codex(_ used: Double, resets: TimeInterval = 86400, reached: Bool = false) -> ProviderQuota {
            ProviderQuota(provider: .codex, plan: "prolite", windows: [QuotaWindow(usedPercent: used, windowMinutes: 10080, resetsAt: now.addingTimeInterval(resets))],
                          limitReached: reached, observedAt: now.addingTimeInterval(-60))
        }
        let calm = StrategyRules.decide(.init(workMode: .code, hasChecks: true, available: both, quota: [.codex: codex(75)], leadProvider: .codex, now: now))
        XCTAssertEqual(calm.authorModel, "gpt-6.2-sol")
        XCTAssertEqual(calm.escalationModel, "gpt-6.2-astra")
        XCTAssertEqual(calm.summary, "Sol 写（Codex） · 不审查 · 跳过规划 · 修不好再请 Astra")
        XCTAssertTrue(calm.reasons.contains { $0.contains("7 天额度已用 75%") })

        let full = StrategyRules.decide(.init(workMode: .code, hasChecks: true, available: both, quota: [.codex: codex(93)], leadProvider: .codex, now: now))
        XCTAssertEqual(full.authorProvider, .antigravity)
        XCTAssertEqual(full.authorModel, "gemini-4-hydrogen-high")
        XCTAssertEqual(full.escalationModel, "gemini-4-carbon-medium", "a pressed connection is not used to escalate either")
        XCTAssertTrue(full.reasons.contains { $0.contains("已用 93%") && $0.contains("改用 Antigravity") })

        let reached = StrategyRules.decide(.init(workMode: .text, available: both, quota: [.codex: codex(40, reached: true)], leadProvider: .codex, now: now))
        XCTAssertEqual(reached.authorProvider, .antigravity)
        XCTAssertNil(reached.escalationModel, "text tasks have no check-driven escalation")

        let stale = StrategyRules.decide(.init(workMode: .code, hasChecks: true, available: both, quota: [.codex: codex(99, resets: -60)], leadProvider: .codex, now: now))
        XCTAssertEqual(stale.authorProvider, .codex, "a reading from a window that has reset is ignored")

        let noChecks = StrategyRules.decide(.init(workMode: .code, available: both, leadProvider: .codex, now: now))
        XCTAssertNil(noChecks.escalationModel)
        let manual = StrategyRules.decide(.init(workMode: .code, hasChecks: true, available: both, leadProvider: .codex, manualReviewRounds: 1, now: now))
        XCTAssertNil(manual.escalationModel)
    }

    func testCodexSessionLogParsesContextAndRateLimits() throws {
        let log = """
        {"timestamp":"2026-11-29T08:13:53.644Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"primary":{"used_percent":74.0,"window_minutes":10080,"resets_at":1796199342},"secondary":null,"plan_type":"prolite","rate_limit_reached_type":null}}}
        {"timestamp":"2026-11-29T08:14:00Z","type":"event_msg","payload":{"type":"agent_message","message":"token_count is mentioned here"}}
        {"timestamp":"2026-11-29T08:15:48.910Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":44369,"cached_input_tokens":44000,"output_tokens":512},"model_context_window":475000},"rate_limits":{"primary":{"used_percent":75.0,"window_minutes":10080,"resets_at":1796199342},"secondary":{"used_percent":12.5,"window_minutes":300},"plan_type":"prolite","rate_limit_reached_type":null}}}
        """
        let snapshot = try XCTUnwrap(CodexSessionLog.parse(log, observedAt: now))
        XCTAssertEqual(snapshot.context, ContextUse(usedTokens: 44369, windowTokens: 475000))
        let quota = try XCTUnwrap(snapshot.quota)
        XCTAssertEqual(quota.plan, "prolite")
        XCTAssertEqual(quota.usedPercent, 75)
        XCTAssertEqual(quota.windows.count, 2)
        XCTAssertFalse(quota.limitReached)
        XCTAssertEqual(quota.observedAt.timeIntervalSince1970, ISO8601DateFormatter().date(from: "2026-11-29T08:15:48Z")!.timeIntervalSince1970 + 0.91, accuracy: 0.01)
        XCTAssertEqual(quota.windows[0].resetsAt, Date(timeIntervalSince1970: 1796199342))
        XCTAssertNil(CodexSessionLog.parse("{\"type\":\"other\"}", observedAt: now))
        XCTAssertNil(CodexSessionLog.file(threadID: "../../etc"))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("codex-sessions-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let today = CodexSessionLog.dayFolders(root: root, now: Date(), days: 0)[0]
        try FileManager.default.createDirectory(at: today, withIntermediateDirectories: true)
        try Data(log.utf8).write(to: today.appendingPathComponent("rollout-2026-11-29T16-13-01a2265e-0622-7492-943b-68c00355649b.jsonl"))
        XCTAssertEqual(CodexSessionLog.snapshot(threadID: "01a2265e-0622-7492-943b-68c00355649b", root: root)?.context?.usedTokens, 44369)
        XCTAssertEqual(CodexSessionLog.latestQuota(root: root)?.usedPercent, 75)
    }

    func testQuotaAndContextTextForTheInterface() {
        let quota = ProviderQuota(provider: .codex, windows: [QuotaWindow(usedPercent: 75, windowMinutes: 10080), QuotaWindow(usedPercent: 12.5, windowMinutes: 300)],
                                  observedAt: now)
        XCTAssertEqual(HubPresentation.quota(quota), "7 天额度已用 75%；5 小时额度已用 12.5%")
        XCTAssertEqual(HubPresentation.quotaLeft(quota), "剩 25%")
        // Chinese dates whatever the process locale (the evaluation driver runs in English).
        let reset = ProviderQuota(provider: .codex, windows: [QuotaWindow(usedPercent: 76, windowMinutes: 10080, resetsAt: now)], observedAt: now)
        XCTAssertTrue(HubPresentation.quota(reset).contains("月"), HubPresentation.quota(reset))
        XCTAssertFalse(HubPresentation.quota(reset).contains(" PM") || HubPresentation.quota(reset).contains(" AM"), HubPresentation.quota(reset))
        XCTAssertEqual(HubPresentation.context(ContextUse(usedTokens: 44369, windowTokens: 475000)), "上下文 4.4 万 / 47.5 万（9%）")
        XCTAssertEqual(HubPresentation.context(ContextUse(usedTokens: 82706)), "上下文 8.3 万（窗口大小未公开）")
        XCTAssertEqual(HubPresentation.windowTitle(minutes: 90), "90 分钟")
    }

    /// Recorded from `agy -p "/usage" --output-format json` (CLI 1.5.20) on 2026-11-29; no account fields in it.
    static let agyUsage = """
    {"conversation_id":"","status":"SUCCESS","response":"","duration_seconds":0,"num_turns":0,"usage":{"input_tokens":0,"output_tokens":0,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":0},"command":{"name":"usage","data":{"description":"Within each group, models share a weekly limit and a 5-hour limit.","groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.7863839864730835,"reset_time":"2026-12-03T15:15:30Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"2026-11-29T19:30:19Z"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}
    """

    func testAntigravityUsageParsesGroupsAndScopesByModel() throws {
        let quota = try XCTUnwrap(AntigravityUsage.parse(Data(Self.agyUsage.utf8), observedAt: now))
        XCTAssertEqual(quota.provider, .antigravity)
        XCTAssertEqual(quota.windows.count, 4)
        XCTAssertEqual(quota.windows[0].usedPercent, 21.3616, accuracy: 0.001)
        XCTAssertEqual(quota.windows[0].windowMinutes, 10080)
        XCTAssertEqual(quota.windows[1].windowMinutes, 300)
        XCTAssertEqual(quota.windows[0].group, "gemini")
        XCTAssertEqual(quota.windows[2].group, "3p")
        XCTAssertNil(quota.windows[2].resetsAt, "an unused group reports the epoch, which means no reset time")
        XCTAssertEqual(quota.windows[0].resetsAt, ISO8601DateFormatter().date(from: "2026-12-03T15:15:30Z"))

        let gemini = quota.scoped(toModel: "gemini-4-hydrogen-high")
        XCTAssertEqual(gemini.windows.map(\.group), ["gemini", "gemini"])
        XCTAssertEqual(quota.scoped(toModel: nil), gemini, "the CLI default model is a Gemini model")
        XCTAssertEqual(quota.scoped(toModel: "claude-opus-5-5-high").usedPercent, 0)
        XCTAssertFalse(gemini.limitReached)
        var drained = quota
        drained.windows[1].usedPercent = 100
        XCTAssertTrue(drained.scoped(toModel: nil).limitReached)
        XCTAssertFalse(drained.scoped(toModel: "claude-sonnet-5-5-low").limitReached, "groups are separate")
        let codex = ProviderQuota(provider: .codex, windows: [QuotaWindow(usedPercent: 40)], observedAt: now)
        XCTAssertEqual(codex.scoped(toModel: "gpt-6.2-sol"), codex)

        let text = HubPresentation.quota(quota)
        XCTAssertTrue(text.hasPrefix("Gemini 模型：7 天额度已用 21.4%，12月"), text)
        XCTAssertTrue(text.contains("5 小时额度已用 0%"), text)
        XCTAssertTrue(text.hasSuffix("Claude 和 GPT 模型：未使用"), text)
        XCTAssertEqual(HubPresentation.quotaLeft(gemini), "剩 79%")

        XCTAssertNil(AntigravityUsage.parse(Data("{\"status\":\"SUCCESS\",\"response\":\"hi\"}".utf8), observedAt: now))
        XCTAssertNil(AntigravityUsage.parse(Data("not json".utf8), observedAt: now))
        XCTAssertEqual(AntigravityUsage.minutes("2d"), 2880)
        XCTAssertNil(AntigravityUsage.minutes("soon"))
        // The decoded form of older attempts (no group key) still reads.
        let legacy = try JSONDecoder().decode(QuotaWindow.self, from: Data(#"{"usedPercent":75,"windowMinutes":10080}"#.utf8))
        XCTAssertNil(legacy.group)
    }

    func testAntigravityUsageReaderRunsTheReadOnlyCommand() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agy-usage-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let payload = dir.appendingPathComponent("usage.json")
        try Data(Self.agyUsage.utf8).write(to: payload)
        let fake = dir.appendingPathComponent("agy")
        try """
        #!/bin/sh
        [ "$*" = "-p /usage --output-format json" ] || { echo "unexpected: $*" >&2; exit 3; }
        cat '\(payload.path)'
        """.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let quota = await AntigravityUsage.read(executable: fake)
        XCTAssertEqual(quota?.windows.count, 4)
        let broken = dir.appendingPathComponent("agy-broken")
        try "#!/bin/sh\nexit 2\n".write(to: broken, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: broken.path)
        let none = await AntigravityUsage.read(executable: broken)
        XCTAssertNil(none)
    }

    func testBothQuotasPickTheAuthorByTaskShare() {
        let both: [ProviderID: [String]] = [.codex: codexCatalog, .antigravity: agyCatalog]
        func codex(_ used: Double, days: Double, plan: String? = "prolite") -> ProviderQuota {
            ProviderQuota(provider: .codex, plan: plan, windows: [QuotaWindow(usedPercent: used, windowMinutes: 10080, resetsAt: now.addingTimeInterval(days * 86400))],
                          observedAt: now.addingTimeInterval(-60))
        }
        func agy(gemini used: Double, days: Double, thirdParty: Double = 0) -> ProviderQuota {
            ProviderQuota(provider: .antigravity, windows: [
                QuotaWindow(usedPercent: used, windowMinutes: 10080, resetsAt: now.addingTimeInterval(days * 86400), group: "gemini"),
                QuotaWindow(usedPercent: 0, windowMinutes: 300, resetsAt: now.addingTimeInterval(5 * 3600), group: "gemini"),
                QuotaWindow(usedPercent: thirdParty, windowMinutes: 10080, group: "3p"),
            ], observedAt: now.addingTimeInterval(-60))
        }
        func plan(_ quota: [ProviderID: ProviderQuota], mode: HubWorkMode = .code, leadModel: String? = nil, pinned: Bool = false) -> HubStrategy {
            StrategyRules.decide(.init(workMode: mode, hasChecks: true, available: both, quota: quota, leadProvider: .codex,
                                       leadPinned: pinned, leadModel: leadModel, now: now))
        }

        // The paper-writing readings of 2026-12-08: the old rule chose Antigravity here for having more room per day,
        // although a Sol paper takes about a tenth of the weekly share a Hydrogen paper does.
        let paper = plan([.codex: codex(82, days: 2.3), .antigravity: agy(gemini: 10.1, days: 6.9)], mode: .text)
        XCTAssertEqual(paper.authorProvider, .codex)
        XCTAssertEqual(paper.authorModel, "gpt-6.2-sol")
        XCTAssertTrue(paper.reasons.contains { $0.contains("Codex 约 0.04 个百分点，剩 18%，2.3 天后重置（每天约 8%），占一天可用额度的 0.5%")
            && $0.contains("Antigravity 约 0.4 个百分点") && $0.contains("占比更小的 Codex") }, paper.reasons.joined(separator: "\n"))
        XCTAssertEqual(plan([.codex: codex(76, days: 2), .antigravity: agy(gemini: 21.4, days: 4)]).authorProvider, .codex)

        // A configured Antigravity author moves to Codex for the same reason.
        let moved = StrategyRules.decide(.init(workMode: .text, available: both, quota: [.codex: codex(50, days: 3), .antigravity: agy(gemini: 50, days: 3)],
                                               leadProvider: .antigravity, now: now))
        XCTAssertEqual(moved.authorProvider, .codex)

        // Codex nearly spent for the week while Gemini's window is about to reset: Gemini's leftover would be lost.
        let expiring = plan([.codex: codex(89, days: 6), .antigravity: agy(gemini: 10, days: 0.25)])
        XCTAssertEqual(expiring.authorProvider, .antigravity)
        XCTAssertEqual(expiring.escalationModel, "gpt-6.2-astra", "Codex is not under pressure, so it still takes the escalation")
        XCTAssertTrue(expiring.reasons.contains { $0.contains("6 小时后重置") && $0.contains("占比更小的 Antigravity") }, expiring.reasons.joined(separator: "\n"))

        // Shares were measured on one Codex plan. Elsewhere the author still follows the quota left per day.
        let otherPlan = plan([.codex: codex(76, days: 2, plan: "plus"), .antigravity: agy(gemini: 21.4, days: 4)])
        XCTAssertEqual(otherPlan.authorProvider, .antigravity)
        XCTAssertTrue(otherPlan.reasons.contains { $0.contains("Codex 剩 24%，2.0 天后重置（每天约 12%）") && $0.contains("作者用余量更宽的 Antigravity") },
                      otherPlan.reasons.joined(separator: "\n"))
        let close = plan([.codex: codex(50, days: 3, plan: "plus"), .antigravity: agy(gemini: 45, days: 3)])
        XCTAssertEqual(close.authorProvider, .codex)
        XCTAssertTrue(close.reasons.contains { $0.contains("相差不到 25%") })

        // Only one reading, a user-set model, or a pinned author: no rotation.
        XCTAssertEqual(plan([.codex: codex(76, days: 2)]).authorProvider, .codex)
        XCTAssertEqual(plan([.codex: codex(76, days: 2), .antigravity: agy(gemini: 21, days: 4)], leadModel: "gpt-6-luna").authorModel, "gpt-6-luna")
        XCTAssertEqual(plan([.codex: codex(76, days: 2), .antigravity: agy(gemini: 21, days: 4)], pinned: true).authorProvider, .codex)

        // Gemini nearly used up moves the author back, even though the Claude/GPT group is untouched.
        let geminiFull = plan([.antigravity: agy(gemini: 95, days: 4)], mode: .text)
        XCTAssertEqual(geminiFull.authorProvider, .codex)
        XCTAssertTrue(geminiFull.reasons.contains { $0.contains("Antigravity Gemini 模型：7 天额度已用 95%") }, geminiFull.reasons.joined(separator: "\n"))
        // The Claude/GPT group being full does not press a Gemini author.
        XCTAssertEqual(plan([.codex: codex(93, days: 2), .antigravity: agy(gemini: 10, days: 4, thirdParty: 100)]).authorProvider, .antigravity)
        // Codex under pressure: Antigravity writes and escalates.
        let pressed = plan([.codex: codex(93, days: 2), .antigravity: agy(gemini: 10, days: 4)])
        XCTAssertEqual(pressed.escalationModel, "gemini-4-carbon-medium")
    }

    func testTierMappingPrefersMeasuredVariantsAndNeverInventsModels() {
        XCTAssertEqual(ModelTiers.model(.antigravity, tier: .economy, catalog: agyCatalog), "gemini-4-hydrogen-high")
        XCTAssertEqual(ModelTiers.model(.antigravity, tier: .strong, catalog: agyCatalog), "gemini-4-carbon-medium")
        // The real `agy models` list on 2026-11-30 offers High too; the measured variant still wins.
        let listed = ["gemini-4-neon-high", "gemini-4-neon-xhigh", "gemini-4-neon-medium", "gemini-4-neon-low",
                      "gemini-4-carbon-medium", "gemini-4-carbon-high", "gemini-4-carbon-low",
                      "gemini-4-hydrogen-high", "gemini-4-hydrogen-xhigh", "gemini-4-hydrogen-medium", "gemini-4-hydrogen-low"]
        XCTAssertEqual(ModelTiers.model(.antigravity, tier: .strong, catalog: listed), "gemini-4-carbon-medium")
        XCTAssertEqual(ModelTiers.model(.antigravity, tier: .standard, catalog: listed), "gemini-4-neon-high")
        XCTAssertEqual(ModelTiers.model(.antigravity, tier: .economy, catalog: listed), "gemini-4-hydrogen-high")
        // Without the measured variant, fall back to the general order.
        XCTAssertEqual(ModelTiers.model(.antigravity, tier: .strong, catalog: ["gemini-4-carbon-low", "gemini-4-carbon-high"]), "gemini-4-carbon-high")
        XCTAssertEqual(ModelTiers.model(.codex, tier: .strong, catalog: codexCatalog), "gpt-6.2-astra")
        XCTAssertNil(ModelTiers.model(.codex, tier: .economy, catalog: []))
        XCTAssertNil(ModelTiers.model(.dsh, tier: .standard, catalog: ["deepseek"]))
        XCTAssertEqual(ModelTiers.tier(of: "gemini-4-hydrogen-high", provider: .antigravity), .economy)
        XCTAssertNil(ModelTiers.tier(of: "gpt-6.2-solar", provider: .codex))
        XCTAssertEqual(ModelTiers.shortName("gemini-4-hydrogen-high"), "Hydrogen High")
        XCTAssertEqual(ModelTiers.shortName("custom-model"), "custom-model")
    }

    func testUsageWindowsAndQuotaFailures() {
        func attempt(_ provider: ProviderID, hoursAgo: Double, tokens: Int, kind: String? = nil) -> HubAttempt {
            var a = HubAttempt(itemID: "implementation", provider: provider, role: "lead", requirementRevision: 1, planRevision: 1, generation: 1)
            a.startedAt = now.addingTimeInterval(-hoursAgo * 3600)
            a.endedAt = a.startedAt
            a.inputTokens = tokens
            a.outputTokens = tokens / 10
            a.failureKind = kind
            return a
        }
        var task = HubTask(projectID: "p", title: "t", goal: "g")
        task.attempts = [attempt(.codex, hoursAgo: 1, tokens: 1000), attempt(.codex, hoursAgo: 30, tokens: 2000, kind: "quota"),
                         attempt(.codex, hoursAgo: 200, tokens: 9000), attempt(.antigravity, hoursAgo: 2, tokens: 500, kind: "quota")]
        let usage = StrategyRules.usage([task], now: now)
        XCTAssertEqual(usage[.codex]?.tokens5h, 1100)
        XCTAssertEqual(usage[.codex]?.tokens7d, 3300)
        XCTAssertEqual(usage[.codex]?.lastQuotaFailure, now.addingTimeInterval(-30 * 3600))
        XCTAssertEqual(usage[.antigravity]?.lastQuotaFailure, now.addingTimeInterval(-2 * 3600))
    }

    func testOlderTasksWithoutStrategyStillDecode() throws {
        let legacy = HubTask(projectID: "p", title: "t", goal: "g")
        var data = try JSONEncoder().encode(legacy)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "strategy")
        data = try JSONSerialization.data(withJSONObject: object)
        XCTAssertNil(try JSONDecoder().decode(HubTask.self, from: data).strategy)
    }
}

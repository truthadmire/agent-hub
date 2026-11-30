import Foundation
import HubProviders

/// What a task that requires a final review needs before it can complete.
public struct HubFinalReviewRule: Codable, Equatable, Sendable {
    /// Completion needs a passing review, or a recorded human confirmation, on the delivered snapshot.
    public var required: Bool
    /// The reviewer of the final change must differ (connection or model) from that change's author.
    public var independent: Bool
    public init(required: Bool = true, independent: Bool = false) {
        self.required = required
        self.independent = independent
    }
}

/// Where a dispatched task came from, so its progress and result can be returned to that conversation.
public struct HubTaskOrigin: Codable, Equatable, Sendable {
    /// The client that sent the request, e.g. "codex" or "antigravity". Free text from the client.
    public var client: String
    /// The client's own conversation or session identifier, when it reports one.
    public var conversation: String?
    /// The idempotency key: the same key always returns the same task.
    public var requestKey: String
    public var receivedAt = Date()
    public init(client: String, conversation: String?, requestKey: String) {
        self.client = client
        self.conversation = conversation
        self.requestKey = requestKey
    }
}

/// One step of a workflow preset. Planner output may refine the title, inputs and deliverables at run
/// time; the role, connection, model, scopes, dependencies and checks are fixed by the preset.
public struct HubPresetStage: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var role: String
    public var provider: ProviderID?
    public var model: String?
    public var effort: String?
    public var dependencies: [String] = []
    public var readScope: [String] = ["."]
    public var writeScope: [String] = []
    public var deliverables: [String] = []
    /// Step acceptance: argv lists run in the step's own worktree on its delivered snapshot before integration.
    public var checks: [[String]] = []
    public init(id: String, title: String, role: String) {
        self.id = id
        self.title = title
        self.role = role
    }
}

/// The agent that plans or reviews a preset run.
public struct HubPresetAgent: Codable, Equatable, Sendable {
    public var provider: ProviderID
    public var model: String?
    public var effort: String?
    public init(provider: ProviderID, model: String? = nil, effort: String? = nil) {
        self.provider = provider
        self.model = model
        self.effort = effort
    }
}

/// A named, versioned workflow: stages and their dependencies, who runs each, what each may write, how each
/// step and the whole delivery are accepted, and the final-review rule. A task stores a frozen copy.
public struct HubWorkflowPreset: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Increases on every save under the same name; a task records the version it started with.
    public var version = 1
    public var updatedAt = Date()
    /// Nil skips the planning call; stages are then dispatched as written.
    public var planner: HubPresetAgent?
    public var stages: [HubPresetStage] = []
    public var referenceFiles: [String] = []
    /// Whole-delivery checks after integration (argv lists). Empty uses the project's checks.
    public var checks: [[String]] = []
    public var reviewer: HubPresetAgent?
    public var reviewRounds = 1
    public var independentReview = true
    public var reviewerRevises = false
    public var maxConcurrent: Int?
    /// Step and whole checks may bind and reach localhost, e.g. to start the app under test and request it.
    /// Optional so presets saved before this field still decode.
    public var loopbackChecks: Bool?
    public init(id: String = UUID().uuidString, name: String) {
        self.id = id
        self.name = name
    }

    public static let reasoningEfforts = ["minimal", "low", "medium", "high", "xhigh"]

    /// The roles this preset needs, mapped to connections, models and efforts.
    public var configuration: HubConfiguration {
        var config = HubConfiguration()
        var roles: [String] = []
        if let planner { config.roles["lead"] = planner.provider; config.models["lead"] = planner.model; roles.append("lead") }
        for stage in stages {
            if let provider = stage.provider, config.roles[stage.role] == nil { config.roles[stage.role] = provider }
            if let model = stage.model, config.models[stage.role] == nil { config.models[stage.role] = model }
            if !roles.contains(stage.role) { roles.append(stage.role) }
        }
        if let reviewer, reviewRounds > 0 {
            config.roles["review"] = reviewer.provider
            if let model = reviewer.model { config.models["review"] = model }
            if !roles.contains("review") { roles.append("review") }
        }
        if planner == nil, config.roles["lead"] == nil, let first = stages.first?.provider { config.roles["lead"] = first }
        if !roles.contains("lead") { roles.insert("lead", at: 0) }
        config.enabledRoles = roles
        if !checks.isEmpty { config.verificationCommands = checks }
        if let maxConcurrent { config.maxConcurrent = maxConcurrent }
        return config
    }

    /// Structural problems that would make the preset unrunnable.
    public func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw HubStoreError.invalid("预设需要名称。") }
        guard !stages.isEmpty else { throw HubStoreError.invalid("预设至少需要一个步骤。") }
        let ids = stages.map(\.id)
        guard Set(ids).count == ids.count, ids.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("review-") && !$0.hasPrefix("revise-")
            && !$0.hasPrefix("repair-") && !$0.hasPrefix("followup-") && $0 != "@plan" }) else {
            throw HubStoreError.invalid("步骤 ID 须唯一，且不能以 review-、revise-、repair-、followup- 开头。")
        }
        for stage in stages {
            guard PlanRules.roles.contains(stage.role) else { throw HubStoreError.invalid("未知角色：\(stage.role)") }
            guard stage.dependencies.allSatisfy({ ids.contains($0) && $0 != stage.id }) else {
                throw HubStoreError.invalid("步骤“\(stage.title)”依赖了不存在的步骤。")
            }
            guard (stage.readScope + stage.writeScope).allSatisfy(PlanRules.validPath) else {
                throw HubStoreError.invalid("步骤“\(stage.title)”的读写范围须为相对路径。")
            }
            guard stage.checks.allSatisfy({ !($0.first ?? "").isEmpty }) else { throw HubStoreError.invalid("步骤检查命令不能为空。") }
            if let effort = stage.effort { guard Self.reasoningEfforts.contains(effort) else { throw HubStoreError.invalid("未知推理强度：\(effort)") } }
        }
        // Dependencies must not form a cycle.
        var state: [String: Int] = [:]
        func visit(_ id: String) throws {
            if state[id] == 2 { return }
            guard state[id] != 1 else { throw HubStoreError.invalid("步骤依赖形成了循环。") }
            state[id] = 1
            for dep in stages.first(where: { $0.id == id })?.dependencies ?? [] { try visit(dep) }
            state[id] = 2
        }
        for id in ids { try visit(id) }
        // Parallel writers need disjoint scopes; overlapping writers must be ordered.
        for (i, a) in stages.enumerated() {
            for b in stages[(i + 1)...] where Self.overlap(a.writeScope, b.writeScope) {
                guard depends(a.id, on: b.id) || depends(b.id, on: a.id) else {
                    throw HubStoreError.invalid("步骤“\(a.title)”和“\(b.title)”的写入范围重叠，须声明先后。")
                }
            }
        }
        guard (0...4).contains(reviewRounds) else { throw HubStoreError.invalid("终审轮数须在 0–4 之间。") }
    }

    func depends(_ id: String, on other: String) -> Bool {
        var seen = Set<String>(), queue = stages.first { $0.id == id }?.dependencies ?? []
        while let next = queue.popLast() {
            if next == other { return true }
            guard seen.insert(next).inserted else { continue }
            queue += stages.first { $0.id == next }?.dependencies ?? []
        }
        return false
    }

    static func overlap(_ a: [String], _ b: [String]) -> Bool {
        a.contains { x in b.contains { y in PlanRules.covers(x, y) || PlanRules.covers(y, x) } }
    }

    /// The built-in example: a planner, parallel frontend and backend, integration that depends on both,
    /// and an independent final review.
    public static var webFullstack: Self {
        var preset = Self(id: "web-fullstack", name: "Web Fullstack")
        // Authors and reviewer use different models so the independent final review is possible on Codex.
        preset.planner = HubPresetAgent(provider: .codex, model: "gpt-6.2-sol", effort: "medium")
        var backend = HubPresetStage(id: "backend", title: "后端接口", role: "backend")
        backend.provider = .codex
        backend.model = "gpt-6.2-sol"
        backend.effort = "medium"
        backend.writeScope = ["server"]
        backend.checks = [["python3", "server/check.py"]]
        backend.deliverables = ["实现服务端接口及其测试。"]
        var frontend = HubPresetStage(id: "frontend", title: "前端页面", role: "frontend")
        frontend.provider = .antigravity
        frontend.model = "gemini-4-hydrogen-high"
        frontend.writeScope = ["web"]
        frontend.deliverables = ["实现从接口读取并展示数据的页面。"]
        var integration = HubPresetStage(id: "integration", title: "前后端联调", role: "backend")
        integration.provider = .codex
        integration.model = "gpt-6.2-sol"
        integration.effort = "medium"
        integration.dependencies = ["backend", "frontend"]
        integration.writeScope = ["server", "web"]
        integration.deliverables = ["确认前端请求的接口与后端一致，补齐联调所需的改动。"]
        preset.stages = [backend, frontend, integration]
        preset.reviewer = HubPresetAgent(provider: .codex, model: "gpt-6.2-astra", effort: "high")
        preset.checks = [["python3", "tests/e2e.py"]]
        preset.loopbackChecks = true
        preset.reviewRounds = 2
        preset.independentReview = true
        return preset
    }
}

extension HubStore {
    /// Presets live in the existing `config` table, so no schema change is needed.
    public func presets() throws -> [HubWorkflowPreset] {
        try configRecord([HubWorkflowPreset].self, id: "presets") ?? []
    }

    /// Saves a preset by name. A changed preset gets the next version; an unchanged one keeps its version.
    @discardableResult
    public func savePreset(_ preset: HubWorkflowPreset) throws -> HubWorkflowPreset {
        try preset.validate()
        var all = try presets()
        var value = preset
        if let index = all.firstIndex(where: { $0.id == preset.id || $0.name == preset.name }) {
            let old = all[index]
            value.id = old.id
            value.version = old.version
            value.updatedAt = old.updatedAt
            guard value != old else { return old }
            value.version = old.version + 1
            value.updatedAt = Date()
            all[index] = value
        } else {
            value.version = 1
            value.updatedAt = Date()
            all.append(value)
        }
        try saveConfigRecord(all, id: "presets")
        return value
    }

    public func deletePreset(id: String) throws {
        let all = try presets().filter { $0.id != id }
        try saveConfigRecord(all, id: "presets")
    }

    public func preset(named name: String) throws -> HubWorkflowPreset? {
        let all = try presets()
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return all.first { $0.id.lowercased() == key || $0.name.lowercased() == key }
            ?? (HubWorkflowPreset.webFullstack.name.lowercased() == key || HubWorkflowPreset.webFullstack.id == key ? .webFullstack : nil)
    }
}

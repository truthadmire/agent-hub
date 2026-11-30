import CryptoKit
import Foundation
import HubProviders

/// How a workflow preset turns into a task and a plan.
public enum PresetRules {
    /// Freezes the preset on the task and applies its roles, models, checks and review rule.
    public static func apply(_ preset: HubWorkflowPreset, to task: inout HubTask) {
        task.preset = preset
        task.overrides = task.overrides.overriding(with: preset.configuration)
        task.reviewRounds = preset.reviewRounds
        task.reviewerRevises = preset.reviewerRevises
        task.crossReview = true
        task.finalReview = preset.reviewRounds > 0 ? HubFinalReviewRule(required: true, independent: preset.independentReview) : nil
        task.strategy = nil
        task.loopbackChecks = preset.loopbackChecks == true ? true : nil
    }

    /// The plan the preset fixes. Planner output, when given, refines each step's title, inputs and
    /// deliverables; role, connection, model, effort, dependencies, scopes and checks stay as written.
    static func plan(task: HubTask, preset: HubWorkflowPreset, routes: [String: ProviderID],
                     draft: PlanRules.Draft? = nil) throws -> PlanRevision {
        let refined = Dictionary((draft?.items ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let references = preset.referenceFiles.isEmpty ? [] : ["参考文件：" + preset.referenceFiles.joined(separator: "、")]
        let items: [WorkItem] = try preset.stages.map { stage in
            guard let provider = stage.provider ?? routes[stage.role] else {
                throw PlanIssue.invalid("预设步骤“\(stage.title)”没有可用的连接。")
            }
            var item = WorkItem(id: stage.id, title: stage.title, role: stage.role, provider: provider)
            item.dependencies = stage.dependencies
            item.readScope = stage.readScope.isEmpty ? ["."] : stage.readScope
            item.writeScope = stage.writeScope
            item.model = stage.model
            item.effort = stage.effort
            item.checks = stage.checks.isEmpty ? nil : stage.checks
            item.inputs = references + [task.goal]
            item.deliverables = stage.deliverables
            if let detail = refined[stage.id] {
                if !detail.title.trimmingCharacters(in: .whitespaces).isEmpty { item.title = detail.title }
                item.inputs += detail.inputs
                item.deliverables += detail.deliverables.filter { !item.deliverables.contains($0) }
            }
            if item.deliverables.isEmpty { item.deliverables = ["完成“\(item.title)”所需的更改，列出实际修改的文件和执行的检查。"] }
            return item
        }
        var plan = PlanRevision(revision: task.planRevision, requirementRevision: task.requirementRevision,
                                goal: draft?.goal.isEmpty == false ? draft!.goal : task.goal, items: items)
        plan.acceptance = Array(NSOrderedSet(array: task.acceptance + (draft?.acceptance ?? []))) as? [String] ?? task.acceptance
        plan.interfaces = draft?.interfaces ?? []
        plan.checks = preset.checks.map { $0.joined(separator: " ") } + preset.stages.flatMap { stage in
            stage.checks.map { "\(stage.title)：" + $0.joined(separator: " ") }
        }
        plan.questions = draft?.questions ?? []
        return plan
    }

    static func decode(_ answer: String, task: HubTask, preset: HubWorkflowPreset, routes: [String: ProviderID]) throws -> PlanRevision {
        try plan(task: task, preset: preset, routes: routes, draft: PlanRules.draft(answer))
    }

    static func plannerPrompt(task: HubTask, preset: HubWorkflowPreset, routes: [String: ProviderID], correction: String?) -> String {
        let stages = preset.stages.map { stage in
            "- id \(stage.id) · role \(stage.role) · depends on [\(stage.dependencies.joined(separator: ", "))] · writes [\(stage.writeScope.joined(separator: ", "))]"
                + (stage.deliverables.isEmpty ? "" : " · deliverables: " + stage.deliverables.joined(separator: "; "))
        }.joined(separator: "\n")
        return PlanRules.plannerPrompt(task: task, routes: routes, correction: correction) + """

        This task follows the workflow preset "\(preset.name)" (version \(preset.version)). Its steps are fixed:
        \(stages)
        Output exactly these item IDs with the same roles, dependencies and write scopes. You decide each step's title, concrete inputs (interfaces, file names, data formats) and deliverables, and the shared interfaces both sides must follow.
        """ + (preset.referenceFiles.isEmpty ? "" : "\nRead these reference files first: " + preset.referenceFiles.joined(separator: ", "))
    }
}

/// What a dispatch would do, computed without starting any worker or model call.
public struct TaskPackPreview: Codable, Equatable, Sendable {
    public struct Agent: Codable, Equatable, Sendable {
        public var role: String
        public var provider: String
        public var model: String
        public var effort: String
    }
    public struct Step: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var role: String
        public var provider: String
        public var model: String
        public var effort: String
        public var dependencies: [String]
        public var readScope: [String]
        public var writeScope: [String]
        public var checks: [String]
        public var deliverables: [String]
    }
    public static let runtime = "运行时决定"
    public var project: String
    public var goal: String
    public var acceptance: [String]
    public var references: [String]
    public var preset: String?
    public var presetVersion: Int?
    public var planner: Agent?
    public var steps: [Step]
    public var stepsNote: String?
    public var checks: [String]
    public var finalReview: String
    public var reviewer: Agent?
    /// What checks may reach over the network: nothing, or localhost only.
    public var checkNetwork: String = "检查不可联网"
    /// Fields only known after the planner runs.
    public var runtimeDecided: [String]
    /// Why the automatic plan chose this author, model and review setup. Nil for presets and manual plans.
    public var planReasons: [String]?
    /// A digest of the static configuration; dispatching with it fails if the configuration changed since.
    public var digest: String

    /// Builds the preview from the same task value that dispatch would store.
    public static func build(task: HubTask, project: HubProject, detectedChecks: [String]) -> Self {
        let config = task.overrides
        func agent(_ role: String, _ provider: ProviderID?, model: String?, effort: String?) -> Agent? {
            guard let provider else { return nil }
            return Agent(role: role, provider: provider.displayName, model: model ?? config.models[role] ?? "CLI 默认",
                         effort: effort ?? (provider == .codex ? "CLI 默认" : "不适用（由模型决定）"))
        }
        var runtime: [String] = []
        var steps: [Step] = []
        var note: String?
        var planner: Agent?
        var reviewer: Agent?
        var reasons: [String]?
        var escalation: String?
        if let preset = task.preset {
            if let p = preset.planner {
                planner = agent("lead", p.provider, model: p.model, effort: p.effort)
                runtime += ["各步骤的具体标题与输入（由 Planner 细化）", "共享接口约定"]
            }
            steps = preset.stages.map { stage in
                let provider = stage.provider ?? config.roles[stage.role]
                return Step(id: stage.id, title: stage.title, role: stage.role, provider: provider?.displayName ?? runtimeLabel,
                            model: stage.model.map { $0.isEmpty ? "CLI 默认" : $0 } ?? config.models[stage.role] ?? "CLI 默认",
                            effort: stage.effort ?? (provider == .codex ? "CLI 默认" : "不适用（由模型决定）"),
                            dependencies: stage.dependencies, readScope: stage.readScope.isEmpty ? ["."] : stage.readScope,
                            writeScope: stage.writeScope, checks: stage.checks.map { $0.joined(separator: " ") },
                            deliverables: stage.deliverables)
            }
            if let r = preset.reviewer, preset.reviewRounds > 0 { reviewer = agent("review", r.provider, model: r.model, effort: r.effort) }
        } else if let plan = task.strategy, plan.source == .auto, let author = plan.authorProvider {
            // The automatic plan is decided before dispatch, so show it rather than a planner that will not run.
            note = "自动方案：" + plan.summary
            reasons = plan.reasons
            if plan.skipsPlanning {
                steps = [Step(id: "implementation", title: "一人完成全部工作", role: "lead", provider: author.displayName,
                              model: plan.authorModel ?? config.models["lead"] ?? "CLI 默认",
                              effort: author == .codex ? "CLI 默认" : "不适用（由模型决定）", dependencies: [],
                              readScope: ["."], writeScope: ["."], checks: [], deliverables: [])]
            } else {
                planner = agent("lead", author, model: plan.authorModel, effort: nil)
                runtime += ["步骤、分工、依赖与写入范围"]
            }
            if plan.reviewRounds > 0, let r = config.roles["review"] { reviewer = agent("review", r, model: nil, effort: nil) }
            if let up = plan.escalationProvider {
                escalation = "检查修复用完仍不通过时，升级一次：\(up.displayName) \(plan.escalationModel ?? "CLI 默认") 审查并改定"
            }
        } else {
            note = "未指定预设：由 Hub 按自动方案或 Planner 决定步骤。"
            runtime += ["步骤、分工、依赖与写入范围"]
            if let lead = config.roles["lead"] { planner = agent("lead", lead, model: nil, effort: nil) }
            if (task.reviewRounds ?? 0) > 0, let r = config.roles["review"] { reviewer = agent("review", r, model: nil, effort: nil) }
        }
        let rounds = task.reviewRounds ?? 0
        let final: String
        if rounds == 0 { final = "不审查" + (escalation.map { "；" + $0 } ?? "") }
        else {
            final = "终审最多 \(rounds) 轮" + (task.finalReview?.required == true ? "，须审到最终提交" : "")
                + (task.finalReview?.independent == true ? "，审查者须与终稿作者分离" : "")
                + (task.reviewerRevises == true ? "，审查者可直接改定" : "")
        }
        let checks = (config.verificationCommands ?? []).map { $0.joined(separator: " ") }
        var value = Self(project: project.name, goal: task.goal, acceptance: task.acceptance,
                         references: task.preset?.referenceFiles ?? [], preset: task.preset?.name, presetVersion: task.preset?.version,
                         planner: planner, steps: steps, stepsNote: note,
                         checks: checks.isEmpty ? detectedChecks : checks,
                         finalReview: final, reviewer: reviewer, runtimeDecided: runtime, digest: "")
        value.planReasons = reasons
        if task.loopbackChecks == true { value.checkNetwork = "检查只可访问本机回环地址（localhost）" }
        value.digest = value.computeDigest()
        return value
    }

    static let runtimeLabel = runtime

    func computeDigest() -> String {
        var copy = self
        copy.digest = ""
        // Reasons quote live quota readings; they explain the plan but are not part of what runs.
        copy.planReasons = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(copy)) ?? Data()
        return SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Human-readable differences from an earlier preview of the same request.
    public func changes(from old: TaskPackPreview) -> [String] {
        var result: [String] = []
        if old.goal != goal { result.append("目标已修改") }
        if old.preset != preset || old.presetVersion != presetVersion {
            result.append("预设：\(old.preset ?? "无") v\(old.presetVersion ?? 0) → \(preset ?? "无") v\(presetVersion ?? 0)")
        }
        let before = Dictionary(old.steps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for step in steps {
            guard let prior = before[step.id] else { result.append("新增步骤：\(step.title)"); continue }
            if prior.writeScope != step.writeScope { result.append("\(step.title) 写入范围：\(prior.writeScope.joined(separator: ", ")) → \(step.writeScope.joined(separator: ", "))") }
            if prior.readScope != step.readScope { result.append("\(step.title) 读取范围：\(prior.readScope.joined(separator: ", ")) → \(step.readScope.joined(separator: ", "))") }
            if prior.provider != step.provider || prior.model != step.model || prior.effort != step.effort {
                result.append("\(step.title) 执行者：\(prior.provider) \(prior.model) \(prior.effort) → \(step.provider) \(step.model) \(step.effort)")
            }
            if prior.dependencies != step.dependencies { result.append("\(step.title) 依赖：\(prior.dependencies.joined(separator: ", ")) → \(step.dependencies.joined(separator: ", "))") }
            if prior.checks != step.checks { result.append("\(step.title) 验收：\(prior.checks.joined(separator: "；")) → \(step.checks.joined(separator: "；"))") }
        }
        for id in before.keys where !steps.contains(where: { $0.id == id }) { result.append("移除步骤：\(before[id]!.title)") }
        if old.checks != checks { result.append("整体验收命令已修改") }
        if old.checkNetwork != checkNetwork { result.append("检查网络：\(old.checkNetwork) → \(checkNetwork)") }
        if old.finalReview != finalReview || old.reviewer != reviewer { result.append("终审规则：\(old.finalReview) → \(finalReview)") }
        return result
    }
}

import Foundation
import HubGit
import HubKit
import HubProviders

// Standalone evaluation driver, linked to the checkout's real SwiftPM modules.
@main struct QuotaEngine {
    struct Stage2: Decodable {
        let lead: ProviderID
        let review: ProviderID?
        let reviewRounds: Int
        let reviewerRevises: Bool
        let launchLimit: Int
        let paired: Bool
        let tree: String
        let baseline: String
    }

    struct Stage3: Decodable {
        struct Route: Decodable {
            let provider: ProviderID
            let model: String
        }

        let roles: [String: Route]
        let reviewRounds: Int
        let reviewerRevises: Bool
        let launchLimit: Int
        let baseline: String
        let pairCommit: String?
        let pairTree: String?
        let pairPaths: [String]
        let verificationCommands: [[String]]
        /// Escalation run only: the repair budget and whether the task carries the automatic plan.
        let maxRepairs: Int?
        let autoPlan: Bool?
        /// Rotation run only: both connections stay on, and the author comes from the live quota of both.
        let rotation: Bool?
        let agyUsage: String?
        let catalogs: [String: [String]]?
    }

    /// The decision a new task would get in the app: lead connection Codex by default, no model set,
    /// Codex quota from the CLI's last session log and the Antigravity reading the harness just saved.
    static func decideRotation(_ spec: Stage3, run: URL) throws {
        guard let usage = spec.agyUsage, let catalogs = spec.catalogs else { throw CocoaError(.fileReadCorruptFile) }
        let file = URL(fileURLWithPath: usage)
        let observed = (try file.resourceValues(forKeys: [.contentModificationDateKey])).contentModificationDate ?? Date()
        var quota: [ProviderID: ProviderQuota] = [:]
        quota[.codex] = CodexSessionLog.latestQuota()
        quota[.antigravity] = AntigravityUsage.parse(try Data(contentsOf: file), observedAt: observed)
        var available: [ProviderID: [String]] = [:]
        for (key, models) in catalogs { if let id = ProviderID(rawValue: key) { available[id] = models } }
        let signals = StrategySignals(workMode: .code, hasChecks: true, sources: ["ISSUE.md", "docs/SPEC.md"],
                                      available: available, quota: quota, leadProvider: .codex)
        let plan = StrategyRules.decide(signals)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(plan).write(to: run.appendingPathComponent("strategy.json"), options: .atomic)
        try encoder.encode(Dictionary(uniqueKeysWithValues: quota.map { ($0.key.rawValue, $0.value) })).write(to: run.appendingPathComponent("decision-quota.json"), options: .atomic)
        print(plan.summary)
        plan.reasons.forEach { print("· " + $0) }
    }

    static func restorePair(_ spec: Stage3, run: URL, git: GitWorkspaceService,
                            project: GitProject, task: inout HubTask, goal: String) throws {
        guard let commit = spec.pairCommit, let expectedTree = spec.pairTree,
              let lead = spec.roles["lead"] else { throw CocoaError(.fileReadCorruptFile) }
        let work = try git.createTask(project: project, id: UUID(uuidString: task.id)!, baseCommit: spec.baseline)
        // The source already contains the independently verified pair Git object.
        // Replacing index and files transfers adds, deletes and executable bits.
        let restore = Process()
        restore.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        restore.currentDirectoryURL = work.path
        restore.arguments = ["read-tree", "--reset", "-u", commit]
        try restore.run()
        restore.waitUntilExit()
        guard restore.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        let snapshot = try git.checkpoint(work, message: "Restore archived code delivery")
        let tree = try git.snapshotID(of: work)
        guard tree == expectedTree else { throw CocoaError(.fileReadCorruptFile) }
        try Data(tree.utf8).write(to: run.appendingPathComponent("verified-tree.txt"), options: .atomic)
        var ref = WorkspaceReference(id: work.id.uuidString, path: work.path.path,
                                     branch: work.branch, baseCommit: work.baseline)
        ref.snapshot = snapshot
        task.workspace = ref
        var draft = WorkItem(id: "archived-draft", title: "已保存的代码交付", role: "lead", provider: lead.provider)
        draft.readScope = ["."]
        draft.writeScope = ["."]
        draft.state = .integrated
        task.planRevision = 1
        task.plan = PlanRevision(revision: 1, requirementRevision: task.requirementRevision, goal: goal, items: [draft])
        task.phase = .implementing
        var archived = HubAttempt(id: draft.id, itemID: draft.id, provider: lead.provider, role: draft.role,
                                  requirementRevision: task.requirementRevision, planRevision: 1, generation: 0)
        archived.model = lead.model
        archived.state = .succeeded
        archived.integratedCommit = snapshot
        archived.changedPaths = spec.pairPaths
        task.attempts = [archived]
    }

    static func main() async throws {
        let run = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL.resolvingSymlinksInPath()
        let lab = run.deletingLastPathComponent()
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        guard lab.deletingLastPathComponent().path == temp.path, lab.lastPathComponent.hasPrefix("agenthub-quota.") else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let economy = FileManager.default.fileExists(atPath: lab.appendingPathComponent("economy-pair").path)
        let stage1 = FileManager.default.fileExists(atPath: lab.appendingPathComponent("stage1-authors").path)
        let stage2 = FileManager.default.fileExists(atPath: lab.appendingPathComponent("stage2-plan.json").path)
            ? try JSONDecoder().decode(Stage2.self, from: Data(contentsOf: run.appendingPathComponent("engine.json"))) : nil
        let stage3 = FileManager.default.fileExists(atPath: lab.appendingPathComponent("stage3-plan.json").path)
            ? try JSONDecoder().decode(Stage3.self, from: Data(contentsOf: run.appendingPathComponent("engine.json"))) : nil
        if let stage3, stage3.rotation == true, CommandLine.arguments.last == "--decide" {
            try decideRotation(stage3, run: run)
            return
        }
        let single = stage1 || run.lastPathComponent.hasPrefix("A-") || (economy && run.lastPathComponent.hasPrefix("L-"))
        let lead: ProviderID = stage1 && !run.lastPathComponent.hasPrefix("S-") ? .antigravity : .codex
        let source = run.appendingPathComponent("seed")
        let managed = run.appendingPathComponent("managed")
        let git = try GitWorkspaceService(managedRoot: managed)
        let info = try git.inspectProject(at: source)
        var project = HubProject(id: info.id, name: "菜市场采访校订", path: info.path.path)
        project.branch = info.branch
        project.baseCommit = info.head
        project.workMode = .text
        project.reviewRounds = single ? 0 : 2
        if let stage2 {
            project.reviewRounds = stage2.reviewRounds
            project.reviewerRevises = stage2.reviewerRevises
        }
        if let stage3 {
            project.name = "每周排班计薪"
            project.workMode = .code
            project.reviewRounds = stage3.reviewRounds
            project.reviewerRevises = stage3.reviewerRevises
        }
        project.crossReview = true
        var cfg = HubConfiguration()
        cfg.roles = ["lead": .codex, "review": economy ? .codex : .antigravity]
        cfg.enabledRoles = single ? ["lead"] : ["lead", "review"]
        cfg.disabledProviders = single || economy ? [.antigravity, .dsh] : [.dsh]
        cfg.executableOverrides = ["codex": run.appendingPathComponent("bin/codex").path,
                                   "antigravity": run.appendingPathComponent("bin/agy").path]
        if economy { cfg.executableOverrides.removeValue(forKey: "antigravity") }
        cfg.models = ["lead": CommandLine.arguments[2], "review": CommandLine.arguments[3]]
        if stage1 {
            cfg.roles = ["lead": lead]
            cfg.disabledProviders = ProviderID.allCases.filter { $0 != lead }
            cfg.executableOverrides = cfg.executableOverrides.filter { $0.key == lead.rawValue }
            cfg.models = ["lead": CommandLine.arguments[2]]
        }
        cfg.paidProviders = []
        cfg.allowedFallbacks = []
        cfg.maxRetries = 0
        cfg.maxRepairs = 0
        cfg.maxConcurrent = 1
        let editOnly = run.lastPathComponent.hasSuffix("-fixed-edit")
        let fixed = run.lastPathComponent.hasSuffix("-fixed") || editOnly
        cfg.maxAttempts = editOnly ? 1 : (fixed ? 2 : (single ? 1 : 5))
        if let stage2 {
            cfg.roles = ["lead": stage2.lead]
            if let review = stage2.review { cfg.roles["review"] = review }
            cfg.enabledRoles = cfg.roles.keys.sorted()
            cfg.disabledProviders = ProviderID.allCases.filter { !cfg.roles.values.contains($0) }
            cfg.executableOverrides = cfg.executableOverrides.filter { key, _ in
                cfg.roles.values.contains { $0.rawValue == key }
            }
            if stage2.review == nil { cfg.models.removeValue(forKey: "review") }
            cfg.maxAttempts = stage2.launchLimit + (stage2.paired ? 1 : 0)
        }
        cfg.maxSeconds = 1200
        cfg.verificationCommands = [["/bin/test", "-s", "chapters/01.md"]]
        if let stage3 {
            cfg.roles = stage3.roles.mapValues(\.provider)
            cfg.models = stage3.roles.mapValues(\.model)
            cfg.enabledRoles = cfg.roles.keys.sorted()
            cfg.disabledProviders = ProviderID.allCases.filter { !cfg.roles.values.contains($0) }
            cfg.executableOverrides = cfg.executableOverrides.filter { key, _ in
                cfg.roles.values.contains { $0.rawValue == key }
            }
            cfg.maxAttempts = stage3.launchLimit + (stage3.pairCommit == nil ? 0 : 1)
            cfg.maxRepairs = stage3.maxRepairs ?? 2
            cfg.verificationCommands = stage3.verificationCommands
            if stage3.rotation == true {
                // Both connections stay available so the automatic escalation can reach the other one.
                cfg.disabledProviders = [.dsh]
                cfg.executableOverrides = ["codex": run.appendingPathComponent("bin/codex").path,
                                           "antigravity": run.appendingPathComponent("bin/agy").path]
            }
        }
        let goal = try String(contentsOf: run.appendingPathComponent("goal.txt"), encoding: .utf8)
        let store = try HubStore(directory: run.appendingPathComponent("db"))
        try store.saveProject(project)
        var task = HubTask(projectID: project.id, title: stage3 == nil ? "校订雨季市场专栏" : "修正排班和计薪", goal: goal, overrides: cfg)
        task.reviewRounds = project.reviewRounds
        task.crossReview = true
        if let stage2 {
            task.reviewerRevises = stage2.reviewerRevises
            if stage2.paired {
                // Keep the original baseline so the real first gate sees the archived
                // manuscript as the integrated change. Install it before dispatch.
                let work = try git.createTask(project: info, id: UUID(uuidString: task.id)!, baseCommit: stage2.baseline)
                let article = "chapters/01.md"
                try Data(contentsOf: source.appendingPathComponent(article))
                    .write(to: work.path.appendingPathComponent(article), options: .atomic)
                let snapshot = try git.checkpoint(work, message: "Restore archived manuscript")
                let tree = try git.snapshotID(of: work)
                guard tree == stage2.tree else { throw CocoaError(.fileReadCorruptFile) }
                try Data(tree.utf8).write(to: run.appendingPathComponent("verified-tree.txt"), options: .atomic)
                var ref = WorkspaceReference(id: work.id.uuidString, path: work.path.path,
                                             branch: work.branch, baseCommit: work.baseline)
                ref.snapshot = snapshot
                task.workspace = ref
                var draft = WorkItem(id: "archived-draft", title: "已保存的作者初稿", role: "lead", provider: stage2.lead)
                draft.readScope = ["."]
                draft.writeScope = [article]
                draft.state = .integrated
                task.planRevision = 1
                task.plan = PlanRevision(revision: 1, requirementRevision: task.requirementRevision, goal: goal, items: [draft])
                task.phase = .implementing
                // Attribute the saved draft to its historical model for the gate's
                // self-review check. No CLI receipt or usage is generated here.
                var archived = HubAttempt(id: "archived-draft", itemID: draft.id, provider: stage2.lead, role: draft.role,
                                          requirementRevision: task.requirementRevision, planRevision: 1, generation: 0)
                archived.model = cfg.models["lead"]
                archived.state = .succeeded
                archived.integratedCommit = snapshot
                archived.changedPaths = [article]
                task.attempts = [archived]
            }
        }
        if let stage3 {
            task.reviewerRevises = stage3.reviewerRevises
            if stage3.pairCommit != nil {
                try restorePair(stage3, run: run, git: git, project: info, task: &task, goal: goal)
            }
            if stage3.rotation == true {
                // Apply the plan the --decide pass recorded, exactly as the new-task panel would.
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let plan = try decoder.decode(HubStrategy.self, from: Data(contentsOf: run.appendingPathComponent("strategy.json")))
                guard plan.authorProvider == stage3.roles["lead"]?.provider, plan.authorModel == stage3.roles["lead"]?.model else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                StrategyRules.apply(plan, to: &task)
            } else if stage3.autoPlan == true, let lead = stage3.roles["lead"] {
                // The real decision, with the user's lead model kept and the Codex quota the CLI last reported.
                let catalog = ["gpt-6-luna", "gpt-6.2-sol", "gpt-6.2-astra"]
                let quota = CodexSessionLog.latestQuota().map { [ProviderID.codex: $0] } ?? [:]
                let signals = StrategySignals(workMode: .code, hasChecks: true, sources: ["ISSUE.md", "docs/SPEC.md"],
                                              available: [lead.provider: catalog], quota: quota,
                                              leadProvider: lead.provider, leadModel: lead.model)
                task.strategy = StrategyRules.decide(signals)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                try encoder.encode(task.strategy).write(to: run.appendingPathComponent("strategy.json"), options: .atomic)
            }
        }
        if fixed {
            // A separate paired intervention, never part of the natural pilot. Resume the
            // real gate from an identical prepared manuscript and an explicit external issue.
            var draft = WorkItem(id: "draft", title: "已交付的对照稿", role: "lead", provider: .codex)
            draft.readScope = ["."]
            draft.writeScope = ["chapters/01.md"]
            draft.state = .integrated
            var gate = WorkItem(id: "review-1", title: "固定事实意见（实验输入）", role: "review", provider: .antigravity)
            gate.state = .integrated
            gate.dependencies = [draft.id]
            task.plan = PlanRevision(revision: 1, requirementRevision: task.requirementRevision, goal: goal, items: [draft, gate])
            let receipt = try String(contentsOf: run.appendingPathComponent("last-review.txt"), encoding: .utf8)
            let parsed = try ReviewRules.decode(receipt, round: 1)
            var review = HubReview(round: 1, itemID: gate.id, attemptID: "external-fixed-input",
                                   requirementRevision: task.requirementRevision, snapshot: info.head,
                                   verdict: .revise, summary: parsed.summary, fingerprint: ReviewRules.fingerprint(parsed.issues),
                                   reviewerProvider: .antigravity)
            review.issues = parsed.issues
            review.authorProviders = [.codex]
            task.reviews = [review]
        }
        // The evaluation wrappers enforce subscriptions and the registered routes.
        // Inject only those wrappers so engine discovery never needs a CLI probe.
        let endpoints = (stage2 != nil || stage3 != nil)
            ? cfg.executableOverrides.mapValues { URL(fileURLWithPath: $0) } : nil
        let engine = HubEngine(store: store, workspaceRoot: managed, availableExecutables: endpoints)
        let id: String
        let stateFile = run.appendingPathComponent("task.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if CommandLine.arguments.last == "--resume" {
            let data = try Data(contentsOf: stateFile)
            let previous = try JSONDecoder().decode(HubTask.self, from: data)
            guard previous.state == .needsUser, ["authentication", "network", "quota", "connection_required"].contains(previous.attentionReason) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try data.write(to: run.appendingPathComponent("before-resume-\(previous.generation).json"))
            id = previous.id
            try await engine.resume(id)
        } else {
            id = try store.createTask(task).id
            try await engine.start(id)
        }
        let deadline = Date().addingTimeInterval(1250)
        while true {
            let current = try store.task(id)
            if stage3 != nil {
                try encoder.encode(current).write(to: stateFile, options: .atomic)
            }
            if [.needsUser, .completed, .cancelled, .paused].contains(current.state) { break }
            if Date() > deadline { try await engine.pause(id); break }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        try await engine.shutdown()
        let final = try store.task(id)
        try encoder.encode(final).write(to: stateFile, options: .atomic)
        if stage3 != nil {
            var events: [HubEvent] = []
            var after: Int64 = 0
            while true {
                let page = try store.events(taskID: id, after: after, limit: 500)
                guard let last = page.last else { break }
                events.append(contentsOf: page)
                after = last.sequence
            }
            try encoder.encode(events).write(to: run.appendingPathComponent("hub-events.json"), options: .atomic)
        }
        if economy {
            // selfReview is a computed HubReview property and is absent from Codable output.
            let selfReviews = Dictionary(uniqueKeysWithValues: (final.reviews ?? []).map { ($0.attemptID, $0.selfReview) })
            try encoder.encode(selfReviews).write(to: run.appendingPathComponent("self-reviews.json"), options: .atomic)
            try encoder.encode(project).write(to: run.appendingPathComponent("project.json"), options: .atomic)
        }
        if stage2 != nil, let draft = final.attempts.first(where: { $0.itemID == "implementation" && $0.integratedCommit != nil }),
           let path = draft.workspace?.path {
            let article = URL(fileURLWithPath: path).appendingPathComponent("chapters/01.md")
            try Data(contentsOf: article).write(to: run.appendingPathComponent("draft.md"), options: .atomic)
        }
        if stage3 == nil, let workspace = final.workspace {
            let article = URL(fileURLWithPath: workspace.path).appendingPathComponent("chapters/01.md")
            try Data(contentsOf: article).write(to: run.appendingPathComponent("final.md"), options: .atomic)
        }
        print("\(run.lastPathComponent) \(final.state.rawValue) \(final.attentionReason ?? "") \(final.attempts.map { $0.itemID + "/" + $0.state.rawValue })")
    }
}

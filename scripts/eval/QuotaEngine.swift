import Foundation
import HubGit
import HubKit
import HubProviders

// Standalone evaluation driver, linked to the checkout's real SwiftPM modules.
@main struct QuotaEngine {
    static func main() async throws {
        let run = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL.resolvingSymlinksInPath()
        let lab = run.deletingLastPathComponent()
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        guard lab.deletingLastPathComponent().path == temp.path, lab.lastPathComponent.hasPrefix("agenthub-quota.") else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let single = run.lastPathComponent.hasPrefix("A-")
        let source = run.appendingPathComponent("seed")
        let managed = run.appendingPathComponent("managed")
        let git = try GitWorkspaceService(managedRoot: managed)
        let info = try git.inspectProject(at: source)
        var project = HubProject(id: info.id, name: "菜市场采访校订", path: info.path.path)
        project.branch = info.branch
        project.baseCommit = info.head
        project.workMode = .text
        project.reviewRounds = single ? 0 : 2
        project.crossReview = true
        var cfg = HubConfiguration()
        cfg.roles = ["lead": .codex, "review": .antigravity]
        cfg.enabledRoles = single ? ["lead"] : ["lead", "review"]
        cfg.disabledProviders = single ? [.antigravity, .dsh] : [.dsh]
        cfg.executableOverrides = ["codex": run.appendingPathComponent("bin/codex").path,
                                   "antigravity": run.appendingPathComponent("bin/agy").path]
        cfg.models = ["lead": CommandLine.arguments[2], "review": CommandLine.arguments[3]]
        cfg.paidProviders = []
        cfg.allowedFallbacks = []
        cfg.maxRetries = 0
        cfg.maxRepairs = 0
        cfg.maxConcurrent = 1
        let editOnly = run.lastPathComponent.hasSuffix("-fixed-edit")
        let fixed = run.lastPathComponent.hasSuffix("-fixed") || editOnly
        cfg.maxAttempts = editOnly ? 1 : (fixed ? 2 : (single ? 1 : 5))
        cfg.maxSeconds = 1200
        cfg.verificationCommands = [["/bin/test", "-s", "chapters/01.md"]]
        let goal = try String(contentsOf: run.appendingPathComponent("goal.txt"), encoding: .utf8)
        let store = try HubStore(directory: run.appendingPathComponent("db"))
        try store.saveProject(project)
        var task = HubTask(projectID: project.id, title: "校订雨季市场专栏", goal: goal, overrides: cfg)
        task.reviewRounds = project.reviewRounds
        task.crossReview = true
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
        let engine = HubEngine(store: store, workspaceRoot: managed)
        let id: String
        let stateFile = run.appendingPathComponent("task.json")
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
            if [.needsUser, .completed, .cancelled, .paused].contains(current.state) { break }
            if Date() > deadline { try await engine.pause(id); break }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        try await engine.shutdown()
        let final = try store.task(id)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(final).write(to: stateFile, options: .atomic)
        if let workspace = final.workspace {
            let article = URL(fileURLWithPath: workspace.path).appendingPathComponent("chapters/01.md")
            try Data(contentsOf: article).write(to: run.appendingPathComponent("final.md"), options: .atomic)
        }
        print("\(run.lastPathComponent) \(final.state.rawValue) \(final.attentionReason ?? "") \(final.attempts.map { $0.itemID + "/" + $0.state.rawValue })")
    }
}

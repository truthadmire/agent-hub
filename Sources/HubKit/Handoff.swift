import Foundation
import HubGit

/// The default work order: the current action and only what this step needs, with references (task, revision,
/// commits, changed paths, check IDs) to everything else. The earlier full order stays available per task for
/// comparison (`HubTask.fullHandoff`).
extension HubEngine {
    static func slimBrief(_ task: HubTask, item: WorkItem, work: GitWorkspace, handoff: HubHandoff, previous: HubAttempt?) -> String {
        var lines: [String] = []
        lines.append("Agent Hub work order. Work only in the current managed repository; do not switch branches, push, publish, install credentials, or modify other worktrees.")
        lines.append("Task \(task.id) · step \(item.id).")
        // Kept on one line pair so tools that read earlier work orders still find the role and assignment.
        lines.append("Requirement revision \(task.requirementRevision), plan \(task.planRevision). Role: \(item.role).")
        lines.append("Assignment: \(item.title)")
        lines.append("Goal: \(task.goal)")
        let inputs = item.inputs.filter { $0 != task.goal }
        if !inputs.isEmpty { lines.append("Inputs: " + inputs.joined(separator: "\n")) }
        lines.append("Deliverables: " + item.deliverables.joined(separator: "\n"))
        lines.append("Write scope: \(item.writeScope.isEmpty ? "read only" : item.writeScope.joined(separator: ", ")). Read scope: \(item.readScope.joined(separator: ", ")).")
        let interfaces = task.plan?.interfaces ?? []
        if !interfaces.isEmpty { lines.append("Shared interfaces: " + interfaces.joined(separator: "\n")) }
        if !task.decisions.isEmpty { lines.append("Shared decisions: " + task.decisions.suffix(8).joined(separator: "\n")) }
        let acceptance = task.plan?.acceptance ?? task.acceptance
        if !acceptance.isEmpty { lines.append("Acceptance: " + acceptance.joined(separator: "\n")) }
        if let checks = item.checks, !checks.isEmpty {
            lines.append("This step is accepted by: " + checks.map { $0.joined(separator: " ") }.joined(separator: "; "))
        }
        // Upstream results as references: what was delivered, at which commit, touching which files.
        let upstream = item.dependencies.compactMap { id -> String? in
            guard let a = task.attempts.last(where: { $0.itemID == id && $0.integratedCommit != nil }) else { return nil }
            let title = task.plan?.items.first { $0.id == id }?.title ?? id
            let paths = a.changedPaths.prefix(12).joined(separator: ", ") + (a.changedPaths.count > 12 ? " …" : "")
            return "- \(id) (\(title)) at \(a.integratedCommit!.prefix(12)): \(paths)"
        }
        if !upstream.isEmpty {
            lines.append("Upstream results already in your worktree (read the files or `git show <commit>` when you need detail):\n" + upstream.joined(separator: "\n"))
        }
        // This step's own last result, when it is being continued or repaired.
        if let previous, let failure = previous.failure, !failure.isEmpty {
            lines.append("Your previous attempt \(previous.id.prefix(8)) did not finish this step:\n" + String(failure.prefix(2400)))
            if !previous.changedPaths.isEmpty { lines.append("It changed: " + previous.changedPaths.prefix(20).joined(separator: ", ")) }
        }
        lines.append("Finish by summarizing the files you changed, the checks you ran, and anything left open. Agent Hub checks the diff and runs the configured checks itself.")
        return lines.joined(separator: "\n")
    }
}

/// Both work orders for one step, built from the same task state, for measuring the slim order against the full one.
public struct WorkOrderComparison: Codable, Sendable {
    public var taskID: String
    public var stepID: String
    public var attemptID: String
    public var baseline: String
    public var slim: String
    public var full: String
}

extension HubEngine {
    /// Rebuilds the work orders the given step's first attempt would get in each mode. Starts nothing.
    public func compareWorkOrders(taskID: String, stepID: String) throws -> WorkOrderComparison {
        let t = try store.task(taskID)
        guard let item = t.plan?.items.first(where: { $0.id == stepID }),
              let attempt = t.attempts.first(where: { $0.itemID == stepID }) else { throw EngineError("找不到该步骤或其尝试记录。") }
        let work = try attemptWorkspace(attempt, task: t)
        // The task as it was when the step was first dispatched: only attempts and checks that existed then.
        var before = t
        before.attempts = t.attempts.filter { $0.startedAt < attempt.startedAt }
        before.verifications = t.verifications.filter { $0.startedAt < attempt.startedAt }
        before.handoffs = t.handoffs.filter { $0.createdAt < attempt.startedAt }
        before.artifacts = t.artifacts
        let source = before.attempts.last(where: { item.dependencies.contains($0.itemID) && $0.integratedCommit != nil })
        var handoff = Self.handoff(before, from: source, next: item.title)
        handoff.workspace = attempt.workspace
        return WorkOrderComparison(taskID: taskID, stepID: stepID, attemptID: attempt.id, baseline: work.baseline,
                                   slim: Self.slimBrief(before, item: item, work: work, handoff: handoff, previous: nil),
                                   full: Self.brief(before, item: item, work: work, handoff: handoff))
    }
}

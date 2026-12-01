import Foundation
import HubGit

/// Step acceptance: a step with its own checks is verified in a copy of its worktree at its delivered
/// commit before it is integrated. A failing step goes back to the same role, continuing its own work,
/// and steps that depend on it stay waiting; independent steps keep going.
extension HubEngine {
    static func stepCheckName(_ item: WorkItem, index: Int, argv: [String]) -> String {
        "Step · \(item.id) · \(index + 1) · " + ((argv.first as NSString?)?.lastPathComponent ?? "check")
    }

    /// The delivered attempt a step would integrate.
    static func deliveredAttempt(_ t: HubTask, item: WorkItem) -> HubAttempt? {
        t.attempts.last { $0.itemID == item.id && $0.state == .succeeded && $0.requirementRevision == t.requirementRevision &&
            $0.planRevision == t.planRevision && ($0.generation == t.generation || $0.revalidatedGeneration == t.generation) }
    }

    /// Step check records for this item on one commit, latest per check.
    static func stepRecords(_ t: HubTask, item: WorkItem, snapshot: String) -> [String: HubVerification] {
        var latest: [String: HubVerification] = [:]
        for check in t.verifications where check.actor == "step" && check.snapshot == snapshot &&
            check.requirementRevision == t.requirementRevision && check.name.hasPrefix("Step · \(item.id) · ") {
            latest[check.name] = check
        }
        return latest
    }

    /// True when the step's checks all passed on its delivered commit (or it has none).
    static func stepAccepted(_ t: HubTask, item: WorkItem) -> Bool {
        guard let checks = item.checks, !checks.isEmpty else { return true }
        guard let attempt = deliveredAttempt(t, item: item), let snapshot = attempt.workspace?.snapshot else { return false }
        let records = stepRecords(t, item: item, snapshot: snapshot)
        return checks.enumerated().allSatisfy { index, argv in
            records[stepCheckName(item, index: index, argv: argv)].map(satisfied) == true
        }
    }

    func runStepChecks(_ t: HubTask, item: WorkItem) async throws {
        guard try same(t), let checks = item.checks, let attempt = Self.deliveredAttempt(t, item: item),
              let snapshot = attempt.workspace?.snapshot else { return }
        let git = try service()
        let work = try workspace(t)
        let worker = try attemptWorkspace(attempt, task: t)
        // A scratch copy at the delivered commit: build outputs and caches never reach the step's own worktree.
        // Like the baseline scratch copy, it stays registered as evidence and is cleaned with the task.
        let scratch = try git.createAttempt(task: work, id: UUID(), continuing: worker, expectedHead: snapshot)
        let cfg = t.runtimeConfig ?? .balanced
        try store.updateTask(t.id, kind: "step.check_started", detail: "\(item.title) · 提交 \(snapshot.prefix(12))") { _ in }
        var failed: HubVerification?
        for (index, argv) in checks.enumerated() {
            try Task.checkCancellation()
            guard try same(t) else { return }
            let name = Self.stepCheckName(item, index: index, argv: argv)
            if let done = Self.stepRecords(try store.task(t.id), item: item, snapshot: snapshot)[name], Self.satisfied(done) { continue }
            let remaining = max(1, Double(cfg.maxSeconds ?? 3600) - Self.elapsed(try store.task(t.id)))
            let command = ProjectCheckCommand(name: name, argv: argv, workingDirectory: cfg.commandWorkingDirectory ?? ".",
                                              timeout: min(300, remaining), environment: cfg.commandEnvironment ?? [:],
                                              loopback: t.loopbackChecks == true)
            let output = try await ProjectTools.run(command, in: scratch.path, onStart: { _ in })
            var record = HubVerification(name: name, state: output.status, requirementRevision: t.requirementRevision, snapshot: snapshot)
            record.actor = "step"
            record.command = argv
            record.directory = scratch.path.path
            record.environment = output.toolVersion
            record.startedAt = output.startedAt
            record.endedAt = output.finishedAt
            record.exitCode = output.exitCode.flatMap(Int32.init(exactly:))
            record.reason = output.reason ?? "\(item.title) · 尝试 \(attempt.id.prefix(8))"
            record.evidence = HubRedaction.text(String((output.stdout + "\n" + output.stderr).suffix(12000)))
            try store.updateTask(t.id, kind: "step.check_result",
                                 detail: "\(item.title) · \(argv.joined(separator: " ")) · \(HubPresentation.verificationStateTitle(output.status))") {
                $0.verifications.append(record)
            }
            if !Self.satisfied(record) { failed = record; break }
        }
        guard let failed else { return }
        try stepFailed(try store.task(t.id), item: item, attempt: attempt, check: failed)
    }

    /// Sends a failed step back to its own role with the command, exit code and output, or asks the user once
    /// the repair budget is used or the same failure repeats.
    func stepFailed(_ t: HubTask, item: WorkItem, attempt: HubAttempt, check: HubVerification) throws {
        let cfg = t.runtimeConfig ?? .balanced
        let global = HubConfiguration.balanced.overriding(with: try store.globalConfiguration())
        let fingerprint = Self.fingerprint(check)
        let repeated = t.verifications.contains { $0.id != check.id && $0.actor == "step" && $0.name == check.name &&
            $0.requirementRevision == t.requirementRevision && $0.state == .failed && Self.fingerprint($0) == fingerprint }
        let output = String((check.evidence ?? "").suffix(3000))
        let detail = "步骤“\(item.title)”的验收未通过：\(check.command.joined(separator: " "))，退出码 \(check.exitCode.map(String.init) ?? "未知")，提交 \(check.snapshot.prefix(12))。\n" + output
        guard t.repairCount < min(cfg.maxRepairs ?? 2, global.maxRepairs ?? 2), !repeated else {
            try attention(t.id, code: "step_check_failed", detail: detail + "\n依赖这一步的工作仍在等待；已完成的独立步骤已保留。")
            return
        }
        try store.updateTask(t.id, kind: "step.check_failed", detail: "\(item.id) · \(check.id) · 交回\(HubPresentation.roleTitle(item.role))") { task in
            guard task.generation == t.generation, task.planRevision == t.planRevision,
                  let a = task.attempts.firstIndex(where: { $0.id == attempt.id }),
                  let i = task.plan?.items.firstIndex(where: { $0.id == item.id }) else { throw CancellationError() }
            // The attempt delivered, but its step was not accepted: the next attempt continues its worktree.
            task.addReceipt(HubReceipt(kind: .nack, sender: "验收", receiver: Self.receiver(item, provider: attempt.provider), stepID: item.id,
                                       correlationID: Self.correlation(task, item: item), attemptID: attempt.id,
                                       reason: "退回：" + String(detail.prefix(600))))
            task.attempts[a].state = .failed
            task.attempts[a].failureKind = "step_check"
            task.attempts[a].failure = detail + "\n请修复上述问题，使该命令在你的工作树中通过。"
            task.plan?.items[i].state = .pending
            task.repairCount += 1
        }
    }
}

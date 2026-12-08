import Foundation
import XCTest
import HubGit
import HubProviders
@testable import HubKit

/// Receipts, workflow lanes and the cross-task usage overview. CLIs are shell doubles.
final class InsightTests: XCTestCase {
    private func engine(_ script: String, root: URL) throws -> (HubStore, HubEngine, HubProject) {
        let git = try GitWorkspaceService(managedRoot: root.appendingPathComponent("work"))
        let source = root.appendingPathComponent("demo")
        if !FileManager.default.fileExists(atPath: source.path) { _ = try git.initializeProject(at: source) }
        let store = try HubStore(directory: root.appendingPathComponent("db"))
        var project = HubProject(name: "demo", path: source.path)
        project.configuration.verificationCommands = [["/bin/test", "-f", "result.txt"]]
        project.configuration.enabledRoles = ["lead"]
        try store.saveProject(project)
        let cli = root.appendingPathComponent("codex-double")
        try Data(("#!/bin/sh\n" + script).utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        return (store, HubEngine(store: store, workspaceRoot: root.appendingPathComponent("work"), availableExecutables: ["codex": cli]), project)
    }

    private func wait(_ store: HubStore, _ id: String, until: (HubTask) -> Bool) async throws -> HubTask {
        let deadline = Date().addingTimeInterval(45)
        while Date() < deadline {
            let t = try store.task(id)
            if until(t) { return t }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        return try store.task(id)
    }

    /// Acknowledges after a delay; the first run of a task fails with a network error, then succeeds.
    private let slowAck = #"""
    prompt=$(cat)
    dir=$(dirname "$0")
    sleep 1
    printf '%s\n' '{"type":"thread.started","thread_id":"ac013e45-bf70-40ee-b91a-1aaea3ee3dd1"}'
    if [ ! -f "$dir/ran-once" ]; then : > "$dir/ran-once"; printf '%s\n' '{"type":"turn.failed","error":{"message":"network connection timeout"}}'; exit 1; fi
    printf 'ready\n' > result.txt
    printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Done."}}' '{"type":"turn.completed","usage":{"input_tokens":100,"output_tokens":20}}' '{"type":"turn.completed","usage":{"input_tokens":100,"output_tokens":20}}'
    """#

    private let refuses = #"""
    prompt=$(cat)
    printf '%s\n' '{"type":"turn.failed","error":{"message":"401 Unauthorized: not logged in"}}'
    exit 1
    """#

    func testReceiptsTracePendingAckDoneRetriesAndAfterRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-insight-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        var taskID = ""
        do {
            let (store, engine, project) = try engine(slowAck, root: root)
            let task = try store.createTask(HubTask(projectID: project.id, title: "t", goal: "Write result.txt"))
            taskID = task.id
            try await engine.start(task.id)
            // Dispatched, not yet acknowledged by the CLI.
            let pending = try await wait(store, task.id) { !$0.unacknowledgedReceipts.isEmpty }
            XCTAssertEqual(pending.unacknowledgedReceipts.first?.kind, .syn)
            let done = try await wait(store, task.id) { [.completed, .needsUser].contains($0.state) }
            XCTAssertEqual(done.state, .completed, done.summary)
            let receipts = try XCTUnwrap(done.receipts)
            let attempts = done.attempts.filter { $0.itemID == "implementation" }
            XCTAssertEqual(attempts.count, 2)
            // First attempt: SYN, ACK (session started), NACK (network). The retry: SYN naming what it replaces, ACK, DONE.
            XCTAssertEqual(receipts.filter { $0.attemptID == attempts[0].id }.map(\.kind), [.syn, .ack, .nack])
            XCTAssertEqual(receipts.filter { $0.attemptID == attempts[1].id }.map(\.kind), [.syn, .ack, .done])
            XCTAssertEqual(Set(receipts.filter { $0.stepID == "implementation" }.map(\.correlationID)).count, 1,
                           "A retry belongs to the same request")
            XCTAssertTrue(receipts.first { $0.attemptID == attempts[1].id && $0.kind == .syn }?.reason?.contains(String(attempts[0].id.prefix(8))) == true)
            XCTAssertTrue(receipts.first { $0.kind == .nack }?.reason?.contains("网络") == true)
            XCTAssertTrue(done.unacknowledgedReceipts.isEmpty)
            // The terminal usage event arrived twice; the attempt keeps the single snapshot.
            XCTAssertEqual(attempts[1].inputTokens, 100)
            XCTAssertEqual(attempts[1].outputTokens, 20)
            try await engine.shutdown()
        }
        // Reopened after the engine and store are released, as after an app restart.
        let reopened = try HubStore(directory: root.appendingPathComponent("db"))
        XCTAssertEqual(try reopened.task(taskID).receipts?.count, 6)
    }

    func testRefusalIsANackWithTheRealReasonAndNoAck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-insight-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, engine, project) = try engine(refuses, root: root)
        let task = try store.createTask(HubTask(projectID: project.id, title: "t", goal: "Write result.txt"))
        try await engine.start(task.id)
        let done = try await wait(store, task.id) { $0.state == .needsUser }
        let receipts = try XCTUnwrap(done.receipts)
        XCTAssertEqual(receipts.map(\.kind), [.syn, .nack])
        XCTAssertTrue(receipts.last?.reason?.contains("身份验证") == true, receipts.last?.reason ?? "")
        XCTAssertEqual(receipts.first?.correlationID, receipts.last?.correlationID)
    }

    func testUsageOverviewMatchesItsRowsAndIgnoresRepeats() {
        func attempt(_ item: String, _ provider: ProviderID, _ model: String?, _ input: Int?, _ output: Int?, start: Double, end: Double) -> HubAttempt {
            var a = HubAttempt(itemID: item, provider: provider, role: "lead", requirementRevision: 1, planRevision: 1, generation: 1)
            a.model = model; a.inputTokens = input; a.outputTokens = output
            a.state = .succeeded
            a.startedAt = Date(timeIntervalSince1970: start); a.endedAt = Date(timeIntervalSince1970: end)
            return a
        }
        var codexTask = HubTask(projectID: "p", title: "Codex task", goal: "g")
        codexTask.attempts = [attempt("implementation", .codex, "gpt-6.2-sol", 100, 20, start: 0, end: 10)]
        var geminiTask = HubTask(projectID: "p", title: "Gemini task", goal: "g")
        geminiTask.attempts = [attempt("frontend", .antigravity, "gemini-4-hydrogen-high", 60, 10, start: 0, end: 8),
                               attempt("frontend", .antigravity, "gemini-4-hydrogen-high", 40, 5, start: 4, end: 12),
                               attempt("backend", .codex, nil, nil, nil, start: 20, end: 25)]
        let overview = UsageOverview.build([codexTask, geminiTask])
        XCTAssertEqual(overview.input, 200)
        XCTAssertEqual(overview.output, 35)
        XCTAssertEqual(overview.unknown.map(\.stepID), ["backend"])
        XCTAssertEqual(overview.rows.count, 4)
        let models = Dictionary(uniqueKeysWithValues: overview.byModel.map { ($0.title, ($0.input, $0.output, $0.calls)) })
        XCTAssertEqual(models["Codex · gpt-6.2-sol"]?.0, 100)
        XCTAssertEqual(models["Antigravity · gemini-4-hydrogen-high"]?.0, 100)
        XCTAssertEqual(models["Antigravity · gemini-4-hydrogen-high"]?.1, 15)
        XCTAssertEqual(models["Antigravity · gemini-4-hydrogen-high"]?.2, 2)
        XCTAssertEqual(overview.byModel.reduce(0) { $0 + $1.input }, overview.input)
        XCTAssertEqual(overview.byTask.map(\.title), ["Codex task", "Gemini task"], "Ranked by known tokens: 120 > 115")
        XCTAssertEqual(overview.byTask.map(\.input), [100, 100])
        XCTAssertEqual(overview.byTask.last?.unknownCalls, 1)
        XCTAssertEqual(overview.byTask.last?.seconds, 8 + 8 + 5)
        XCTAssertEqual(overview.byTask.last?.wallSeconds, 12 + 5, "Overlapping attempts count once")
        XCTAssertEqual(overview.byProvider.first { $0.key == "codex" }?.calls, 2)
        XCTAssertEqual(UsageOverview.build([codexTask, geminiTask]), overview, "Reading again changes nothing")

        // The same terminal usage event decoded twice is one snapshot, not a sum.
        var decoder = ProviderStreamDecoder(.codex)
        let line = Data(#"{"type":"turn.completed","usage":{"input_tokens":100,"output_tokens":20}}"#.utf8 + [0x0A])
        let usage = (decoder.feed(line) + decoder.feed(line)).filter { $0.kind == .usage }
        XCTAssertEqual(usage.last?.inputTokens, 100)
    }

    func testLanesShowParallelBranchesTheBlockedStepAndTheJoin() {
        var task = HubTask(projectID: "p", title: "t", goal: "g")
        task.state = .needsUser
        var plan = HubAttempt(itemID: "@plan", provider: .codex, role: "lead", requirementRevision: 1, planRevision: 1, generation: 1)
        plan.state = .succeeded
        var backend = WorkItem(id: "backend", title: "后端", role: "backend", provider: .codex)
        backend.state = .pending
        var frontend = WorkItem(id: "frontend", title: "前端", role: "frontend", provider: .antigravity)
        frontend.state = .integrated
        var join = WorkItem(id: "integration", title: "联调", role: "backend", provider: .codex)
        join.dependencies = ["backend", "frontend"]
        var review = WorkItem(id: "review-1", title: "终审", role: "review", provider: .codex)
        review.dependencies = ["integration"]
        task.plan = PlanRevision(revision: 1, requirementRevision: 1, goal: "g", items: [backend, frontend, join, review])
        var failed = HubAttempt(itemID: "backend", provider: .codex, role: "backend", requirementRevision: 1, planRevision: 1, generation: 1)
        failed.state = .failed
        failed.failureKind = "step_check"
        task.attempts = [plan, failed]
        let lanes = WorkflowLanes.build(task)
        let byID = Dictionary(uniqueKeysWithValues: lanes.nodes.map { ($0.id, $0) })
        XCTAssertEqual(lanes.usedLanes, ["Planner / Hub", "Antigravity", "Codex", "验收"])
        XCTAssertEqual(byID["backend"]?.status, .blocked, "The failed backend blocks the join")
        XCTAssertEqual(byID["frontend"]?.status, .passed)
        XCTAssertEqual(byID["integration"]?.status, .waiting)
        XCTAssertEqual(byID["backend"]?.row, byID["frontend"]?.row, "Parallel branches share a row")
        XCTAssertGreaterThan(byID["integration"]!.row, byID["backend"]!.row)
        XCTAssertEqual(byID["review-1"]?.lane, "验收")
        XCTAssertEqual(Set(lanes.edges.filter { $0.to == "integration" }.map(\.from)), ["backend", "frontend"])
        XCTAssertEqual(byID["@verify"]?.dependencies, ["review-1"])
    }
}

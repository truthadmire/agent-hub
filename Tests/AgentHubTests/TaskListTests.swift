import Foundation
import HubKit
import HubProviders
import XCTest
@testable import AgentHub

final class TaskListTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hub-board-\(UUID())")

    private final class Preferences: UserDefaults {
        var values: [String: Any] = [:]
        override func string(forKey key: String) -> String? { values[key] as? String }
        override func set(_ value: Any?, forKey key: String) { values[key] = value }
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func seed(_ store: HubStore) throws -> (HubTask, HubTask) {
        let project = HubProject(name: "Board", path: directory.path)
        try store.saveProject(project)
        func make(_ title: String) throws -> HubTask {
            var task = HubTask(projectID: project.id, title: title, goal: "Goal " + title, acceptance: ["accepted " + title])
            var attempt = HubAttempt(itemID: "draft", provider: .codex, role: "lead", requirementRevision: 1, planRevision: 1, generation: 1)
            attempt.state = .failed
            attempt.failureKind = "quota"
            attempt.inputTokens = 10
            attempt.endedAt = attempt.startedAt.addingTimeInterval(1)
            attempt.summary = String(repeating: title + " evidence. ", count: 32)
            attempt.quota = ProviderQuota(provider: .codex, windows: [.init(usedPercent: 15)], observedAt: attempt.startedAt)
            task.attempts = [attempt]
            task.artifacts = [.init(kind: "report", title: title, path: title + ".md")]
            task.decisions = ["decision " + title]
            task.handoffs = [.init(goal: task.goal, requirementRevision: 1, planRevision: 1, nextAction: title)]
            return try store.createTask(task)
        }
        return try (make("first"), make("second"))
    }

    @MainActor func testBoardActionPreservesFullPayloadAndSwitchLoadsEachWorkspace() throws {
        let writer = try HubStore(directory: directory, exclusiveOwner: false)
        let (first, second) = try seed(writer)
        let preferences = Preferences()
        preferences.set(second.id, forKey: "selectedTask")
        preferences.set(second.projectID, forKey: "selectedProject")
        let hub = HubController(preferences: preferences, dataDirectory: { directory })
        XCTAssertEqual(hub.selectedTask, second)
        let secondRow = try XCTUnwrap(hub.taskList[second.id])
        try hub.setPriority(taskID: first.id, priority: 3)
        var expected = first
        expected.priority = 3
        let saved = try writer.task(first.id)
        expected.updatedAt = saved.updatedAt
        XCTAssertEqual(saved, expected)
        XCTAssertEqual(try writer.tasks().first, expected)
        XCTAssertEqual(try writer.taskUpdates(known: [second.id: second.updatedAt]), [expected])
        XCTAssertTrue(hub.taskList[second.id] === secondRow)
        hub.selectedTaskID = first.id
        XCTAssertEqual(hub.selectedTask, expected)
        hub.selectedTaskID = second.id
        XCTAssertEqual(hub.selectedTask, second)
        hub.selectedTaskID = nil
        XCTAssertNil(hub.selectedTask)
    }

    @MainActor func testPollingPicksUpExternalTaskProjectAndEventWrites() async throws {
        let writer = try HubStore(directory: directory, exclusiveOwner: false)
        let (first, second) = try seed(writer)
        let hub = HubController(preferences: Preferences(), dataDirectory: { directory })
        let local = try XCTUnwrap(hub.store)
        let localChanges = local.changeCounter
        hub.selectedTaskID = first.id
        let updated = try writer.updateTask(first.id, kind: "test") {
            $0.title = "Remote title"
            $0.decisions.append("Remote decision")
            $0.attempts[0].summary = "New evidence"
        }
        var project = try writer.project(first.projectID)
        project.name = "Remote name"
        try writer.saveProject(project)
        let inserted = try writer.createTask(HubTask(projectID: project.id, title: "Third", goal: "Third"))
        await hub.pollChanges()
        XCTAssertEqual(local.changeCounter, localChanges)
        XCTAssertEqual(hub.taskList[first.id]?.title, updated.title)
        XCTAssertEqual(hub.selectedTask, updated)
        XCTAssertEqual(hub.projects.first?.name, project.name)
        XCTAssertNotNil(hub.taskList[inserted.id])
        let list = hub.taskList
        let clock = hub.revisionClock
        try writer.appendEvent(taskID: first.id, kind: "provider.text", detail: "new feed entry")
        await hub.pollChanges()
        XCTAssertTrue(hub.taskList === list)
        XCTAssertEqual(hub.revisionClock, clock + 1)
        XCTAssertEqual(try local.recentEvents(taskID: first.id).last?.detail, "new feed entry")
        await hub.pollChanges()
        XCTAssertEqual(hub.revisionClock, clock + 1)
        hub.selectedTaskID = second.id
        XCTAssertEqual(hub.selectedTask, second)

        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = [directory.appendingPathComponent("agent-hub.sqlite3").path, """
            UPDATE tasks SET updated=updated+1,
                payload=CAST(json_set(CAST(payload AS TEXT), '$.title', 'Child process',
                                      '$.updatedAt', json_extract(CAST(payload AS TEXT), '$.updatedAt')+1) AS BLOB)
            WHERE id='\(second.id)'
            """]
        try sqlite.run()
        sqlite.waitUntilExit()
        XCTAssertEqual(sqlite.terminationStatus, 0)
        await hub.pollChanges()
        XCTAssertEqual(hub.taskList[second.id]?.title, "Child process")
        XCTAssertEqual(hub.selectedTask, try writer.task(second.id))
    }

    @MainActor func testSummaryProvidersQuotaAndUsageMatchFullRecordsAfterUpdates() throws {
        let writer = try HubStore(directory: directory, exclusiveOwner: false)
        let (first, second) = try seed(writer)
        let hub = HubController(preferences: Preferences(), dataDirectory: { directory })
        _ = try writer.updateTask(second.id, kind: "test") {
            $0.plan = PlanRevision(revision: 1, requirementRevision: 1, goal: $0.goal,
                                   items: [.init(id: "check", title: "Check", role: "review", provider: .antigravity)])
            $0.overrides.roles["test"] = .dsh
            $0.attempts[0].quota = nil
        }
        hub.refresh()
        let now = Date().addingTimeInterval(10)
        let full = try writer.tasks()
        XCTAssertEqual(hub.taskList.usage(now: now), StrategyRules.usage(full, now: now))
        XCTAssertEqual(hub.taskList.usageOverview(), UsageOverview.build(full))
        XCTAssertEqual(hub.quota(.codex), first.attempts[0].quota)
        XCTAssertEqual(Set(hub.taskList[second.id]?.providers ?? []), [.codex, .antigravity])
        XCTAssertEqual(hub.taskList[second.id]?.lastFailedRole, "lead")
        _ = try writer.updateTask(second.id, kind: "test.reset") { $0.attempts = []; $0.plan = nil }
        hub.refresh()
        XCTAssertEqual(hub.taskList[second.id]?.providers, [.dsh])
    }
}

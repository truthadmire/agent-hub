import Foundation
import XCTest
import HubGit
import HubProviders
@testable import HubKit

/// The local dispatch entry: socket bridge, dispatch service on the real engine, and the MCP binary.
/// The CLIs are shell doubles; no model is called.
final class DispatchTests: XCTestCase {
    struct Env {
        var root: URL
        var store: HubStore
        var engine: HubEngine
        var project: HubProject
        var server: HubBridgeServer
        var socket: URL
    }

    static let writer = #"""
    #!/bin/sh
    prompt=$(cat)
    printf '%s\n' '{"type":"thread.started","thread_id":"ac013e45-bf70-40ee-b91a-1aaea3ee3dd1"}'
    printf 'ready\n' > result.txt
    printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Wrote result.txt."}}' '{"type":"turn.completed","usage":{"input_tokens":7,"output_tokens":3}}'
    """#

    private func env(acceptance: [String] = []) throws -> Env {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-dispatch-\(UUID().uuidString.prefix(8))")
        let git = try GitWorkspaceService(managedRoot: root.appendingPathComponent("work"))
        let source = root.appendingPathComponent("demo")
        _ = try git.initializeProject(at: source)
        let store = try HubStore(directory: root.appendingPathComponent("db"))
        var project = HubProject(name: "demo", path: source.path)
        project.configuration.verificationCommands = [["/bin/test", "-f", "result.txt"]]
        project.configuration.enabledRoles = ["lead"]
        try store.saveProject(project)
        let cli = root.appendingPathComponent("codex-double")
        try Data(Self.writer.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let engine = HubEngine(store: store, workspaceRoot: root.appendingPathComponent("work"), availableExecutables: ["codex": cli])
        let service = HubDispatchService(store: store, engine: engine,
            resolve: { key in
                guard let found = try store.projects().first(where: { $0.id == key || $0.name == key || $0.path == key }) else {
                    throw HubStoreError.invalid("找不到项目“\(key)”")
                }
                return found
            },
            create: { spec in
                var task = HubTask(projectID: spec.project.id, title: spec.goal, goal: spec.goal, acceptance: spec.acceptance + acceptance)
                task.origin = spec.origin
                if let preset = spec.preset { PresetRules.apply(preset, to: &task) }
                return try store.createTask(task, requestID: spec.requestID)
            },
            preview: { spec in
                var task = HubTask(projectID: spec.project.id, title: spec.goal, goal: spec.goal, acceptance: spec.acceptance)
                if let preset = spec.preset { PresetRules.apply(preset, to: &task) }
                return TaskPackPreview.build(task: task, project: spec.project, detectedChecks: [])
            })
        let socket = HubPaths.bridgeSocket(dataDirectory: root.appendingPathComponent("db"))
        let server = HubBridgeServer(socketURL: socket) { await service.handle($0) }
        try server.start()
        return Env(root: root, store: store, engine: engine, project: project, server: server, socket: socket)
    }

    private func call(_ e: Env, _ method: String, _ params: [String: BridgeValue] = [:]) throws -> [String: Any] {
        let response = try HubBridgeClient.call(BridgeRequest(method: method, params: params), socket: e.socket, timeout: 150)
        if let error = response.error { throw HubStoreError.invalid(error) }
        return response.result?.any as? [String: Any] ?? ["list": response.result?.any ?? NSNull()]
    }

    func testDispatchOverTheSocketReturnsIDProgressAndResultAndDeduplicates() throws {
        let e = try env()
        defer { e.server.stop(); try? FileManager.default.removeItem(at: e.root) }
        let projects = try call(e, "projects")["list"] as? [[String: Any]]
        XCTAssertEqual(projects?.first?["name"] as? String, "demo")

        let params: [String: BridgeValue] = ["project": .string("demo"), "goal": .string("Write result.txt with ready"),
                                             "client": .string("codex"), "conversation": .string("conv-1")]
        let first = try call(e, "dispatch", params)
        let id = try XCTUnwrap(first["taskID"] as? String)
        let again = try call(e, "dispatch", params)
        XCTAssertEqual(again["taskID"] as? String, id)
        XCTAssertEqual(again["deduplicated"] as? Bool, true)
        XCTAssertEqual(try e.store.tasks().count, 1, "A repeated request creates one task")

        var status = try call(e, "wait", ["task_id": .string(id), "timeout_seconds": .number(60)])
        if status["finished"] as? Bool != true { status = try call(e, "wait", ["task_id": .string(id), "timeout_seconds": .number(60)]) }
        XCTAssertEqual(status["state"] as? String, "completed", "\(status)")
        XCTAssertEqual(status["changedFiles"] as? [String], ["result.txt"])
        XCTAssertNotNil(status["branch"] as? String)
        let task = try e.store.task(id)
        XCTAssertEqual(task.origin?.client, "codex")
        XCTAssertEqual(task.origin?.conversation, "conv-1")
        XCTAssertEqual(status["snapshot"] as? String, task.workspace?.snapshot)

        // A different conversation with the same goal is a different request.
        var other = params
        other["conversation"] = .string("conv-2")
        XCTAssertNotEqual(try call(e, "dispatch", other)["taskID"] as? String, id)
    }

    func testBlockedTaskReturnsTheConcreteReason() throws {
        let e = try env(acceptance: ["Open the page and confirm it shows ready"])
        defer { e.server.stop(); try? FileManager.default.removeItem(at: e.root) }
        let first = try call(e, "dispatch", ["project": .string("demo"), "goal": .string("Write result.txt"), "client": .string("antigravity")])
        let id = try XCTUnwrap(first["taskID"] as? String)
        let status = try call(e, "wait", ["task_id": .string(id), "timeout_seconds": .number(90)])
        XCTAssertEqual(status["blocked"] as? Bool, true, "\(status)")
        XCTAssertEqual((status["blockedCode"] as? String)?.hasPrefix("manual_acceptance"), true)
        XCTAssertTrue((status["blockedReason"] as? String)?.contains("Open the page and confirm it shows ready") == true)
    }

    func testUnknownPresetAndMissingAppAreExplained() throws {
        let e = try env()
        defer { e.server.stop(); try? FileManager.default.removeItem(at: e.root) }
        XCTAssertThrowsError(try call(e, "dispatch", ["project": .string("demo"), "goal": .string("x"), "preset": .string("Nope")])) {
            XCTAssertTrue($0.localizedDescription.contains("Web Fullstack"), $0.localizedDescription)
        }
        e.server.stop()
        XCTAssertThrowsError(try HubBridgeClient.call(BridgeRequest(method: "projects"), socket: e.socket)) {
            XCTAssertTrue($0.localizedDescription.contains("没有运行"), $0.localizedDescription)
        }
    }

    private func soloPreset(scope: [String] = ["."]) -> HubWorkflowPreset {
        var preset = HubWorkflowPreset(id: "solo", name: "Solo")
        var step = HubPresetStage(id: "write", title: "写结果", role: "lead")
        step.provider = .codex
        step.model = "author-model"
        step.effort = "low"
        step.writeScope = scope
        step.checks = [["/bin/test", "-f", "result.txt"]]
        preset.stages = [step]
        preset.reviewRounds = 0
        return preset
    }

    func testPresetVersionsAndStartedTasksKeepTheirVersion() throws {
        let e = try env()
        defer { e.server.stop(); try? FileManager.default.removeItem(at: e.root) }
        let first = try e.store.savePreset(soloPreset())
        XCTAssertEqual(first.version, 1)
        XCTAssertEqual(try e.store.savePreset(soloPreset()).version, 1, "An unchanged save keeps the version")
        var task = HubTask(projectID: e.project.id, title: "t", goal: "g")
        PresetRules.apply(first, to: &task)
        let started = try e.store.createTask(task)
        let second = try e.store.savePreset(soloPreset(scope: ["out"]))
        XCTAssertEqual(second.version, 2)
        XCTAssertEqual(try e.store.task(started.id).preset?.version, 1, "A started task keeps the version it used")
        XCTAssertEqual(try e.store.task(started.id).preset?.stages.first?.writeScope, ["."])
        XCTAssertEqual(try e.store.preset(named: "solo")?.stages.first?.writeScope, ["out"])
    }

    func testPreviewStartsNothingAndDispatchRunsWhatItShowed() throws {
        let e = try env()
        defer { e.server.stop(); try? FileManager.default.removeItem(at: e.root) }
        try e.store.savePreset(soloPreset())
        let params: [String: BridgeValue] = ["project": .string("demo"), "goal": .string("Write result.txt"), "preset": .string("Solo")]
        let preview = try call(e, "preview", params)
        XCTAssertTrue(try e.store.tasks().isEmpty, "Preview creates no task")
        let status = try GitWorkspaceService(managedRoot: e.root.appendingPathComponent("work"))
            .inspectProject(at: URL(fileURLWithPath: e.project.path))
        XCTAssertTrue(status.changes.isEmpty, "Preview leaves the project untouched")
        let steps = try XCTUnwrap(preview["steps"] as? [[String: Any]])
        XCTAssertEqual(steps.first?["writeScope"] as? [String], ["."])
        XCTAssertEqual(steps.first?["checks"] as? [String], ["/bin/test -f result.txt"])
        let digest = try XCTUnwrap(preview["digest"] as? String)

        // Changing a write scope changes the preview, shows up as a difference, and invalidates the old digest.
        try e.store.savePreset(soloPreset(scope: ["result.txt"]))
        let changed = try call(e, "preview", params)
        let decoder = JSONDecoder()
        let a = try decoder.decode(TaskPackPreview.self, from: JSONSerialization.data(withJSONObject: preview))
        let b = try decoder.decode(TaskPackPreview.self, from: JSONSerialization.data(withJSONObject: changed))
        XCTAssertEqual(b.changes(from: a), ["预设：Solo v1 → Solo v2", "写结果 写入范围：. → result.txt"])
        var stale = params
        stale["preview_digest"] = .string(digest)
        XCTAssertThrowsError(try call(e, "dispatch", stale)) { XCTAssertTrue($0.localizedDescription.contains("重新预览")) }
        XCTAssertTrue(try e.store.tasks().isEmpty)

        var fresh = params
        fresh["preview_digest"] = .string(b.digest)
        let dispatched = try call(e, "dispatch", fresh)
        let id = try XCTUnwrap(dispatched["taskID"] as? String)
        var done = try call(e, "wait", ["task_id": .string(id), "timeout_seconds": .number(90)])
        if done["finished"] as? Bool != true { done = try call(e, "wait", ["task_id": .string(id), "timeout_seconds": .number(90)]) }
        XCTAssertEqual(done["state"] as? String, "completed", "\(done)")
        // Field by field, the run used the previewed static configuration.
        let task = try e.store.task(id)
        let item = try XCTUnwrap(task.plan?.items.first)
        let step = try XCTUnwrap(b.steps.first)
        XCTAssertEqual(item.id, step.id)
        XCTAssertEqual(item.role, step.role)
        XCTAssertEqual(item.provider.displayName, step.provider)
        XCTAssertEqual(item.writeScope, step.writeScope)
        XCTAssertEqual(item.readScope, step.readScope)
        XCTAssertEqual(item.dependencies, step.dependencies)
        XCTAssertEqual(item.checks?.map { $0.joined(separator: " ") }, step.checks)
        let attempt = try XCTUnwrap(task.attempts.first { $0.itemID == item.id })
        XCTAssertEqual(attempt.model, step.model)
        XCTAssertEqual(attempt.effort, step.effort)
        XCTAssertEqual(task.preset?.version, b.presetVersion)
        XCTAssertTrue(task.verifications.contains { $0.actor == "step" && $0.state == .passed })
    }

    /// The MCP binary as a client would run it: JSON-RPC over stdio, forwarding to the bridge.
    func testMCPServerDispatchesAndWaitsThroughTheBridge() throws {
        let e = try env()
        defer { e.server.stop(); try? FileManager.default.removeItem(at: e.root) }
        let binary = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("AgentHubMCP")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: binary.path), "Build AgentHubMCP first")
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--data-dir", e.root.appendingPathComponent("db").path]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        defer { process.terminate() }
        var buffer = Data()
        func rpc(_ id: Int, _ method: String, _ params: [String: Any]) throws -> [String: Any] {
            var line = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params])
            line.append(0x0A)
            input.fileHandleForWriting.write(line)
            while true {
                if let nl = buffer.firstIndex(of: 0x0A) {
                    let message = buffer[buffer.startIndex..<nl]
                    buffer.removeSubrange(buffer.startIndex...nl)
                    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: message) as? [String: Any])
                    if object["id"] as? Int == id { return object }
                    continue
                }
                let chunk = output.fileHandleForReading.availableData
                guard !chunk.isEmpty else { throw HubStoreError.invalid("MCP server closed") }
                buffer.append(chunk)
            }
        }
        let initialized = try rpc(1, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "codex-mcp-client", "version": "1"]])
        XCTAssertEqual((initialized["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-06-18")
        let list = try rpc(2, "tools/list", [:])
        let names = ((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        XCTAssertTrue(names.contains("agenthub_dispatch_task") && names.contains("agenthub_wait_task"), "\(names)")

        func text(_ reply: [String: Any]) -> String {
            (((reply["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        }
        let dispatched = try rpc(3, "tools/call", ["name": "agenthub_dispatch_task",
                                                   "arguments": ["project": "demo", "goal": "Write result.txt with ready", "conversation": "s-1"]])
        let body = text(dispatched)
        let id = try XCTUnwrap(body.range(of: #"任务 ([0-9A-F-]{36})"#, options: .regularExpression).map { String(body[$0].dropFirst(3)) }, body)
        let duplicate = text(try rpc(4, "tools/call", ["name": "agenthub_dispatch_task",
                                                       "arguments": ["project": "demo", "goal": "Write result.txt with ready", "conversation": "s-1"]]))
        XCTAssertTrue(duplicate.contains(id) && duplicate.contains("重复请求"), duplicate)
        var waited = text(try rpc(5, "tools/call", ["name": "agenthub_wait_task", "arguments": ["task_id": id, "timeout_seconds": 60]]))
        if !waited.contains("\"finished\" : true") {
            waited = text(try rpc(6, "tools/call", ["name": "agenthub_wait_task", "arguments": ["task_id": id, "timeout_seconds": 60]]))
        }
        XCTAssertTrue(waited.contains("状态 completed") && waited.contains("结果：") && waited.contains("result.txt"), waited)
        XCTAssertEqual(try e.store.task(id).origin?.client, "codex-mcp-client")
        XCTAssertEqual(try e.store.tasks().count, 1)
    }
}

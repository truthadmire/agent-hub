import Foundation
@testable import HubProviders
import XCTest

/// Frames follow the shapes OpenAgents recorded from CodeBuddy Code 2.142.0 (openagents-org/openagents#654).
/// No WorkBuddy install was available when these were written.
final class WorkBuddyTests: XCTestCase {
    private let sid = "9f1c2b7e-1f2a-4c55-9d1e-6a0b3c4d5e6f"

    private func stream(_ frames: [[String: Any]]) throws -> Data {
        try frames.reduce(into: Data()) { data, frame in
            data += try JSONSerialization.data(withJSONObject: frame)
            data.append(10)
        }
    }

    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("workbuddy 测试 \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func script(_ url: URL, _ body: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    // MARK: Stream

    func testSuccessfulRunReportsSessionToolsFilesUsageAndTheResultAnswer() throws {
        var parser = ProviderStreamDecoder(.workbuddy)
        let events = parser.feed(try stream([
            ["type": "system", "subtype": "init", "session_id": sid, "model": "default-model", "permissionMode": "bypassPermissions"],
            ["type": "assistant", "message": ["id": "m1", "usage": ["input_tokens": 10, "cache_read_input_tokens": 90],
                                              "content": [["type": "text", "text": "  Looking at the config.  "],
                                                          ["type": "tool_use", "id": "t1", "name": "Read", "input": ["file_path": "src/app.js"]]]]],
            ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "…"]]]],
            ["type": "assistant", "message": ["id": "m2", "content": [["type": "tool_use", "id": "t2", "name": "Edit",
                                                                       "input": ["file_path": "src/app.js", "old_string": "a", "new_string": "b"]]]]],
            ["type": "system", "subtype": "status", "status": NSNull()],
            ["type": "result", "subtype": "success", "is_error": false, "result": "Done - fixed src/app.js.", "session_id": sid,
             "num_turns": 3, "usage": ["input_tokens": 120, "cache_read_input_tokens": 880, "output_tokens": 45]],
        ]))
        XCTAssertEqual(parser.sessionID, sid)
        XCTAssertEqual(events.filter { $0.kind == .tool }.map(\.text), ["Read · src/app.js", "Edit · src/app.js"])
        XCTAssertEqual(events.filter { $0.kind == .file }.map(\.text), ["src/app.js"])
        XCTAssertEqual(events.first { $0.kind == .context }?.contextTokens, 100)
        let usage = try XCTUnwrap(events.first { $0.kind == .usage })
        XCTAssertEqual([usage.inputTokens, usage.outputTokens], [1000, 45])
        XCTAssertEqual(parser.finalText, "Done - fixed src/app.js.")
        XCTAssertFalse(events.contains { $0.kind == .diagnostic }, "known frames are not reported as unrecognized")
        XCTAssertEqual(parser.finish(exitCode: 0).last?.kind, .completed)
        XCTAssertTrue(parser.succeeded)
    }

    func testAnEmptyResultKeepsTheLastAssistantText() throws {
        var parser = ProviderStreamDecoder(.workbuddy)
        _ = parser.feed(try stream([
            ["type": "assistant", "message": ["id": "m1", "content": [["type": "text", "text": "The answer is 42."]]]],
            ["type": "result", "subtype": "success", "is_error": false, "result": "", "session_id": sid],
        ]))
        _ = parser.finish(exitCode: 0)
        XCTAssertTrue(parser.succeeded)
        XCTAssertEqual(parser.finalText, "The answer is 42.")
    }

    /// A failed model call still exits 0; only the result frame says so, in the account's language.
    func testAFailedResultFailsTheRunEvenWithExitZero() throws {
        let cases: [(String, ProviderFailureKind)] = [("auth", .authentication), ("quota", .quota),
                                                      ("network", .network), ("model_service", .execution)]
        for (category, kind) in cases {
            var parser = ProviderStreamDecoder(.workbuddy)
            let events = parser.feed(try stream([
                ["type": "system", "subtype": "init", "session_id": sid],
                ["type": "result", "subtype": "error_during_execution", "is_error": true, "session_id": sid,
                 "errors": ["请求失败，请稍后重试"], "errors_info": [["status": 500, "category": category, "details": "请求失败"]]],
            ]))
            _ = parser.finish(exitCode: 0)
            XCTAssertEqual(parser.failure, kind, category)
            XCTAssertFalse(parser.succeeded, category)
            XCTAssertEqual(events.last?.text, "请求失败，请稍后重试", category)
        }
    }

    func testAModelTheAccountLacksIsReportedAsIncompatible() throws {
        var parser = ProviderStreamDecoder(.workbuddy)
        _ = parser.feed(try stream([["type": "result", "subtype": "error_during_execution", "is_error": true,
            "errors": ["400 model [default-model] service info not found. Currently supported models: glm-5, deepseek-v4"]]]))
        XCTAssertEqual(parser.failure, .incompatible)
    }

    /// A hard startup failure writes to stderr, sends no frame and still exits 0.
    func testAStartupFailureIsReadFromStderr() {
        var parser = ProviderStreamDecoder(.workbuddy)
        _ = parser.feed(Data("Error: Authentication required. Please use /login command to sign in\n".utf8), stderr: true)
        let events = parser.finish(exitCode: 0)
        XCTAssertEqual(parser.failure, .authentication)
        XCTAssertTrue(events.last?.text.contains("/login") == true)
    }

    // MARK: Command

    func testCommandPipesThePromptAndBypassesPromptsOnlyForWritingSteps() throws {
        let root = try folder()
        let app = root.appendingPathComponent("WorkBuddy.app").appendingPathComponent(WorkBuddyCLI.bundledCLI)
        let adapter = ProviderAdapter(.workbuddy, stateDirectory: root)
        let write = try adapter.command(executable: app, workspace: root, prompt: "修复 #142", model: "glm-5", sessionID: sid)
        XCTAssertEqual(String(decoding: write.stdin, as: UTF8.self), "修复 #142")
        XCTAssertEqual(Array(write.arguments.prefix(4)), ["-p", "--output-format", "stream-json", "--verbose"])
        XCTAssertTrue(write.arguments.contains("-y"))
        XCTAssertFalse(write.arguments.contains("--permission-mode"))
        XCTAssertEqual(write.arguments.firstIndex(of: "--resume").map { write.arguments[$0 + 1] }, sid)
        XCTAssertEqual(write.arguments.firstIndex(of: "--model").map { write.arguments[$0 + 1] }, "glm-5")
        let banned = try XCTUnwrap(write.arguments.firstIndex(of: "--disallowedTools"))
        XCTAssertEqual(Array(write.arguments[(banned + 1)...]), WorkBuddyCLI.disallowedTools, "variadic, so it comes last")
        XCTAssertTrue(WorkBuddyCLI.disallowedTools.contains("AskUserQuestion"))
        XCTAssertEqual(write.environment["CODEBUDDY_FORCE_LITE_WB_BUNDLE"], "1")
        XCTAssertEqual(write.environment["DISABLE_AUTOUPDATER"], "1")

        let read = try adapter.command(executable: URL(fileURLWithPath: "/opt/homebrew/bin/codebuddy"), workspace: root,
                                       prompt: "review", readOnly: true)
        XCTAssertEqual(read.arguments.firstIndex(of: "--permission-mode").map { read.arguments[$0 + 1] }, "plan")
        XCTAssertFalse(read.arguments.contains("-y"))
        XCTAssertNil(read.environment["CODEBUDDY_FORCE_LITE_WB_BUNDLE"], "only the copy inside WorkBuddy needs the lite bundle")
        XCTAssertThrowsError(try adapter.command(executable: app, workspace: root, prompt: "x", sessionID: "--last"))
    }

    func testOnlyTheCopyInsideAWorkBuddyAppCountsAsBundled() {
        XCTAssertTrue(WorkBuddyCLI.isBundled(URL(fileURLWithPath: "/Applications/WorkBuddy.app/" + WorkBuddyCLI.bundledCLI)))
        XCTAssertTrue(WorkBuddyCLI.isBundled(URL(fileURLWithPath: "/Users/x/Applications/WorkBuddy AI.app/" + WorkBuddyCLI.bundledCLI)))
        XCTAssertFalse(WorkBuddyCLI.isBundled(URL(fileURLWithPath: "/opt/homebrew/bin/codebuddy")))
        XCTAssertFalse(WorkBuddyCLI.isBundled(URL(fileURLWithPath: "/Applications/Other.app/" + WorkBuddyCLI.bundledCLI)))
    }

    // MARK: Detection

    private static let help = "echo 'Usage: codebuddy [options]  -p, --print  --output-format <format>  -r, --resume [id]  --permission-mode <mode>  --disallowedTools <tools...>'"

    func testTheCopyInsideWorkBuddyIsDetectedWithTheLiteBundleAndTheAppsAccount() async throws {
        let cli = try folder().appendingPathComponent("WorkBuddy.app").appendingPathComponent(WorkBuddyCLI.bundledCLI)
        try script(cli, """
        [ "$CODEBUDDY_FORCE_LITE_WB_BUNDLE" = 1 ] || exit 3
        case "$1" in
            --version) echo '2.142.0 (CodeBuddy Code)' ;;
            --help) \(Self.help) ;;
            *) exit 19 ;;
        esac
        """)
        let connection = await ProviderDiscovery.detect(.workbuddy, override: cli)
        XCTAssertEqual(connection.version, "2.142.0")
        XCTAssertTrue(connection.compatible, connection.detail)
        XCTAssertEqual(connection.auth, .subscription)
        XCTAssertTrue(connection.configured)
        XCTAssertTrue(connection.models.isEmpty, "the account's default model is used unless one is set")
    }

    func testAReleaseWithoutStreamJSONIsNotCompatible() async throws {
        let cli = try folder().appendingPathComponent("codebuddy")
        try script(cli, """
        case "$1" in
            --version) echo '1.9.4' ;;
            --help) \(Self.help) ;;
        esac
        """)
        let connection = await ProviderDiscovery.detect(.workbuddy, override: cli)
        XCTAssertFalse(connection.compatible)
        XCTAssertFalse(connection.configured)
    }

    func testASeparateCLIIsSignedInOnlyWhenItsLoginFileExists() throws {
        let home = try folder()
        XCTAssertFalse(WorkBuddyCLI.hasLoginFile(home: home))
        let auth = home.appendingPathComponent("Library/Application Support/CodeBuddyExtension/Data/Public/auth")
        try FileManager.default.createDirectory(at: auth, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: auth.appendingPathComponent(".DS_Store"))
        XCTAssertFalse(WorkBuddyCLI.hasLoginFile(home: home))
        try Data("{}".utf8).write(to: auth.appendingPathComponent("session.json"))
        XCTAssertTrue(WorkBuddyCLI.hasLoginFile(home: home))
    }

    func testVersionFloor() {
        XCTAssertEqual(WorkBuddyCLI.version("codebuddy 2.142.0\n"), "2.142.0")
        XCTAssertTrue(WorkBuddyCLI.supported("2.0.0"))
        XCTAssertTrue(WorkBuddyCLI.supported("10.1.0"))
        XCTAssertFalse(WorkBuddyCLI.supported("1.99.9"))
    }
}

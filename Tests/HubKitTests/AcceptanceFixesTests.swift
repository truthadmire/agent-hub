import Darwin
import Foundation
import XCTest
@testable import HubKit

/// Fixes from the real-workflow acceptance (docs/evaluation/real-acceptance.md).
final class AcceptanceFixesTests: XCTestCase {
    private func folder(_ files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("acceptance fixes " + UUID().uuidString)
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private static let paper = [
        "README.md": "Paper.", "paper/main.tex": "x", "paper/sections/a.tex": "x", "paper/sections/b.tex": "x",
        "paper/sections/c.tex": "x", "paper/refs.bib": "@x{a,}", "data/results.csv": "a,b", "data/params.csv": "a,b",
        "reviews/reviews.md": "R1.1", "tools/check_paper.py": "print('OK')",
    ]

    // MARK: Work mode

    func testPaperRepositoryWithBibliographyDataAndHelperScriptIsWriting() throws {
        XCTAssertEqual(HubWorkMode.detect(root: try folder(Self.paper)), .text)
    }

    func testBuildManifestOrMostlySourceIsCode() throws {
        var withManifest = Self.paper
        withManifest["pyproject.toml"] = "[project]"
        XCTAssertEqual(HubWorkMode.detect(root: try folder(withManifest)), .code)
        XCTAssertEqual(HubWorkMode.detect(root: try folder(["README.md": "x", "a.py": "", "b.py": ""])), .code)
        XCTAssertEqual(HubWorkMode.detect(root: try folder(["data.csv": "a", "fig.png": ""])), .code, "no prose at all")
        XCTAssertEqual(HubWorkMode.detect(root: try folder(["a.md": "x", "b.md": "x"])), .text)
    }

    func testChangedBibliographyWithProseIsWritingButAloneIsNot() {
        XCTAssertEqual(HubWorkMode.auto.resolved(changedFiles: ["paper/intro.tex", "paper/refs.bib", "response.md"]), .text)
        XCTAssertEqual(HubWorkMode.auto.resolved(changedFiles: ["paper/refs.bib"]), .code)
        XCTAssertEqual(HubWorkMode.auto.resolved(changedFiles: ["README.md", "package.json"]), .code)
    }

    // MARK: Documented checks

    func testCheckScriptNamedInReadmeBecomesACheck() throws {
        var files = Self.paper
        files["README.md"] = "Run `python3 tools/check_paper.py` before submitting; it must print `OK`."
        let checks = ProjectTools.detect(in: try folder(files)).checks
        XCTAssertEqual(checks.map(\.argv), [["python3", "tools/check_paper.py"]])
        XCTAssertEqual(checks.first?.name, "README.md · tools/check_paper.py")
    }

    func testServersMissingScriptsShellSyntaxAndOutsidePathsAreNotChecks() throws {
        let root = try folder([
            "serve.py": "", "tools/check.py": "", "tools/lint.sh": "",
            "README.md": """
            Start with `python3 serve.py`. Module `python3 -m ticketing.api`. Missing `python3 tools/test_gone.py`.
            Chained `python3 tools/check.py && rm -rf x`. Outside `python3 ../check.py`. Pipe `sh tools/lint.sh | tee log`.
            """,
            "CONTRIBUTING.md": "Lint with `sh tools/lint.sh`.",
        ])
        XCTAssertEqual(ProjectTools.documentedChecks(in: root).map(\.argv), [["sh", "tools/lint.sh"]])
    }

    // MARK: Task-pack preview

    private func autoTask(reasons: [String]) -> (HubTask, HubProject) {
        let project = HubProject(name: "paper", path: "/tmp/paper")
        var task = HubTask(projectID: project.id, title: "Revise", goal: "Revise the paper")
        let plan = HubStrategy(source: .auto, workMode: .text, skipsPlanning: true, authorProvider: .antigravity,
                               authorModel: "gemini-4-hydrogen-high", authorTier: .economy, reviewRounds: 0,
                               reviewerRevises: false, boundaryTests: false, escalationProvider: .codex,
                               escalationModel: "gpt-6.2-astra", summary: "Hydrogen High 写（Antigravity） · 不审查 · 跳过规划",
                               reasons: reasons, decidedAt: Date())
        StrategyRules.apply(plan, to: &task)
        return (task, project)
    }

    func testPreviewShowsTheAutomaticAuthorAndWhyInsteadOfAPlanner() {
        let (task, project) = autoTask(reasons: ["两家额度都有余量，作者用 Antigravity。"])
        let preview = TaskPackPreview.build(task: task, project: project, detectedChecks: ["python3 tools/check_paper.py"])
        XCTAssertNil(preview.planner, "the automatic plan skips planning")
        XCTAssertEqual(preview.stepsNote, "自动方案：Hydrogen High 写（Antigravity） · 不审查 · 跳过规划")
        XCTAssertEqual(preview.steps.map(\.provider), ["Antigravity"])
        XCTAssertEqual(preview.steps.first?.model, "gemini-4-hydrogen-high")
        XCTAssertEqual(preview.planReasons, ["两家额度都有余量，作者用 Antigravity。"])
        XCTAssertTrue(preview.finalReview.hasPrefix("不审查；"))
        XCTAssertTrue(preview.finalReview.contains("Codex gpt-6.2-astra"))
        XCTAssertTrue(preview.runtimeDecided.isEmpty)
    }

    func testChangingQuotaReasonsDoesNotStaleTheDigest() {
        let (a, project) = autoTask(reasons: ["Codex 剩 77%"])
        let (b, _) = autoTask(reasons: ["Codex 剩 76%"])
        XCTAssertEqual(TaskPackPreview.build(task: a, project: project, detectedChecks: []).digest,
                       TaskPackPreview.build(task: b, project: project, detectedChecks: []).digest)
    }

    // MARK: Bridge folder

    func testBridgeNarrowsAnOpenFolderItOwnsInsteadOfRefusing() throws {
        let data = URL(fileURLWithPath: "/tmp/hub-bridge-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        defer { try? FileManager.default.removeItem(at: data) }
        let server = HubBridgeServer(socketURL: data.appendingPathComponent("bridge.sock")) { request in
            BridgeResponse(id: request.id, result: .string("ok"))
        }
        try server.start()
        defer { server.stop() }
        var info = stat()
        XCTAssertEqual(lstat(data.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o700)
    }
}

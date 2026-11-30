import XCTest
import HubProviders
@testable import HubKit

final class PlanRulesTests: XCTestCase {
    private let routes: [String:ProviderID] = ["lead":.codex, "frontend":.antigravity, "backend":.codex]

    private func item(_ id: String, _ role: String, path: String, depends: [String] = []) -> WorkItem {
        var result = WorkItem(id: id, title: "Implement \(id)", role: role, provider: routes[role] ?? .codex)
        result.dependencies = depends
        result.writeScope = [path]
        result.deliverables = ["Source change"]
        return result
    }

    func testRejectsCyclesUnknownRolesMissingDependenciesDuplicatesAndAmbiguousOwnership() {
        let one = item("a","frontend",path:"Client")
        let invalid: [[WorkItem]] = [
            [one,one],
            [one,item("b","backend",path:"Server",depends:["missing"])],
            [item("a","frontend",path:"Client",depends:["b"]),item("b","backend",path:"Server",depends:["a"])],
            [one,item("b","test",path:"Tests")],
            [one,item("b","backend",path:"client/ui")],
            [item("a","frontend",path:"../outside")],
            [item("a","frontend",path:".git/hooks")]
        ]
        for items in invalid {
            let plan = PlanRevision(revision: 1, requirementRevision: 1, goal: "Improve project", items: items)
            XCTAssertThrowsError(try PlanRules.validate(plan, routes: routes))
        }
        let ordered = [one,item("b","backend",path:"Client/ui",depends:["a"]),item("c","backend",path:"Server",depends:["a"])]
        XCTAssertNoThrow(try PlanRules.validate(.init(revision: 1, requirementRevision: 1, goal: "Improve project", items: ordered), routes: routes))
    }

    func testMalformedSchemaDoesNotDispatch() {
        let task = HubTask(projectID:"p",title:"Build",goal:"Build")
        XCTAssertThrowsError(try PlanRules.decode(#"{"goal":"Do it","items":[]}"#,task:task,routes:routes))
        let question = #"{"goal":"Build","acceptance":[],"interfaces":[],"checks":[],"questions":["Which repository?"],"items":[]}"#
        XCTAssertEqual(try PlanRules.decode(question,task:task,routes:routes).questions, ["Which repository?"])
    }
    func testPaidFallbackRequiresSeparateConsentAndBudgetButDirectAssignmentWorks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hub-route-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = HubEngine(store: try HubStore(directory: directory), workspaceRoot: directory.appendingPathComponent("work"))
        let endpoint = EngineConnection(url: URL(fileURLWithPath:"/usr/bin/false"), paid:true)
        var config = HubConfiguration.balanced
        config.enabledRoles = ["lead","test"]
        config.paidProviders = [.dsh]
        var destinations = await engine.routes(config,[.dsh:endpoint])
        XCTAssertEqual(destinations["test"],.dsh)
        XCTAssertNil(destinations["lead"])
        config.allowedFallbacks = [.dsh]
        destinations = await engine.routes(config,[.dsh:endpoint])
        XCTAssertNil(destinations["lead"])
        config.maxCostUSD = 1
        destinations = await engine.routes(config,[.dsh:endpoint])
        XCTAssertEqual(destinations["lead"],.dsh)
        config.paidProviders = []
        destinations = await engine.routes(config,[.dsh:endpoint])
        XCTAssertNil(destinations["lead"])
    }

    func testIndependentFinalReviewerDiffersFromTheFinalChangesAuthor() {
        var task = HubTask(projectID: "p", title: "t", goal: "g", acceptance: [], overrides: HubConfiguration())
        task.finalReview = HubFinalReviewRule(required: true, independent: true)
        task.reviewRounds = 2
        var config = HubConfiguration()
        config.models = ["lead": "cheap", "review": "strong"]
        task.runtimeConfig = config
        var draft = WorkItem(id: "implementation", title: "d", role: "lead", provider: .codex)
        draft.writeScope = ["."]; draft.state = .integrated
        var review = WorkItem(id: "review-1", title: "r", role: "review", provider: .codex)
        review.state = .integrated
        var finalize = WorkItem(id: "revise-1", title: "f", role: "review", provider: .codex)
        finalize.writeScope = ["."]; finalize.state = .integrated
        task.plan = PlanRevision(revision: 1, requirementRevision: 1, goal: "g", items: [draft, review, finalize])
        func attempt(_ item: String, _ model: String) -> HubAttempt {
            var a = HubAttempt(itemID: item, provider: .codex, role: "x", requirementRevision: 1, planRevision: 1, generation: 1)
            a.model = model; a.integratedCommit = "c"
            return a
        }
        task.attempts = [attempt("implementation", "cheap"), attempt("revise-1", "strong")]
        task.reviews = [HubReview(round: 1, itemID: "review-1", attemptID: "a", requirementRevision: 1, snapshot: "s1",
                                  verdict: .revise, summary: "", fingerprint: "f", reviewerProvider: .codex)]
        XCTAssertEqual(HubEngine.changeAuthors(task).map(\.model), ["strong"])
        // Only Codex, and the configured review model wrote the final change: no independent reviewer.
        XCTAssertNil(HubEngine.nextReviewer(task, routes: ["lead": .codex, "review": .codex]))
        // Another connection can check it.
        let other = HubEngine.nextReviewer(task, routes: ["lead": .codex, "review": .codex, "frontend": .antigravity])
        XCTAssertEqual(other?.provider, .antigravity)
        // Without the independence rule the configured reviewer is kept.
        task.finalReview?.independent = false
        XCTAssertEqual(HubEngine.nextReviewer(task, routes: ["lead": .codex, "review": .codex])?.provider, .codex)
    }

    func testRevisionMayWriteEveryMustFixPathAcrossAuthors() {
        func author(_ id: String, _ role: String, _ scope: String) -> WorkItem {
            var item = WorkItem(id: id, title: id, role: role, provider: .codex)
            item.readScope = [scope]
            item.writeScope = [scope]
            item.state = .integrated
            return item
        }
        var task = HubTask(projectID: "p", title: "t", goal: "g", acceptance: [], overrides: HubConfiguration())
        let frontend = author("frontend", "frontend", "Sources/Frontend")
        let backend = author("backend", "backend", "Sources/Backend")
        task.plan = PlanRevision(revision: 1, requirementRevision: 1, goal: "g", items: [frontend, backend])
        func review(_ paths: [String?]) -> HubReview {
            var r = HubReview(round: 1, itemID: "review-1", attemptID: "a", requirementRevision: 1, snapshot: "s",
                              verdict: .revise, summary: "", fingerprint: "f", reviewerProvider: .antigravity)
            r.issues = paths.enumerated().map { index, path in
                var issue = HubReviewIssue(id: "R\(index)", severity: .must, problem: "p\(index)")
                issue.path = path
                return issue
            }
            return r
        }

        let split = HubEngine.revisionScope(task, review: review(["Sources/Frontend/View.swift", "Sources/Backend/API.swift"]), author: frontend)
        XCTAssertEqual(split.write, ["Sources/Backend/API.swift", "Sources/Frontend/View.swift"])
        XCTAssertEqual(split.read, ["Sources/Backend", "Sources/Frontend"])

        let one = HubEngine.revisionScope(task, review: review(["Sources/Backend/API.swift"]), author: backend)
        XCTAssertEqual(one.write, ["Sources/Backend/API.swift"])
        XCTAssertEqual(one.read, ["Sources/Backend"])

        // An issue without a path may need any author's files.
        let loose = HubEngine.revisionScope(task, review: review(["Sources/Backend/API.swift", nil]), author: backend)
        XCTAssertEqual(loose.write, ["Sources/Backend", "Sources/Backend/API.swift", "Sources/Frontend"])
    }

    func testReviewVerdictUsesLastObjectAndNormalizesSeverity() throws {
        let answer = """
        I first drafted {"verdict":"pass","summary":"draft"} but then looked closer.
        ```json
        {"verdict":"revise","summary":"Two problems","issues":[
          {"id":"R1-1","severity":"BLOCKER","path":"ch/01.md","anchor":"开头","problem":"事实错误 {年份}"},
          {"severity":"meh","problem":"段落顺序"},
          {"severity":"nit","problem":"  "},
          {"id":"R1-1","severity":"nit","path":"../x","problem":"标点"}
        ]}
        ```
        """
        let parsed = try ReviewRules.decode(answer, round: 1)
        XCTAssertEqual(parsed.verdict, .revise)
        XCTAssertEqual(parsed.issues.map(\.severity), [.must, .should, .nit])
        XCTAssertEqual(parsed.issues.map(\.id), ["R1-1", "R1-2", "R1-4"])
        XCTAssertEqual(parsed.issues[0].problem, "事实错误 {年份}")
        XCTAssertNil(parsed.issues[2].path)
    }

    func testReviewVerdictRejectsTruncatedOrUnknownVerdicts() {
        XCTAssertThrowsError(try ReviewRules.decode(#"Done. {"verdict":"revise","issues":[{"problem":"cut"#, round: 1))
        XCTAssertThrowsError(try ReviewRules.decode(#"{"verdict":"approve","issues":[]}"#, round: 1))
        XCTAssertThrowsError(try ReviewRules.decode("Looks good to me.", round: 1))
    }

    func testEffectiveVerdictAndFingerprintFollowMustIssues() throws {
        var must = HubReviewIssue(id: "a", severity: .must, problem: "Wrong date.")
        must.path = "a.md"
        var review = HubReview(round: 1, itemID: "review-1", attemptID: "x", requirementRevision: 1, snapshot: "s",
                               verdict: .pass, summary: "", fingerprint: "", reviewerProvider: .codex)
        review.issues = [must]
        XCTAssertEqual(review.effective, .revise)
        review.issues[0].dismissed = true
        XCTAssertEqual(review.effective, .pass)
        var reworded = must
        reworded.id = "b"
        reworded.problem = "wrong  date"
        XCTAssertEqual(ReviewRules.fingerprint([must]), ReviewRules.fingerprint([reworded]))
        XCTAssertEqual(ReviewRules.fingerprint([HubReviewIssue(id: "n", severity: .nit, problem: "x")]), "")
    }

    func testReviewerWorkOrderEmbedsTheChangeAndNeverAsksForCommands() {
        var task = HubTask(projectID: "p", title: "Write", goal: "Write the chapter")
        task.workspace = WorkspaceReference(path: "/tmp/w", branch: "b", baseCommit: String(repeating: "a", count: 40))
        let item = WorkItem(id: "review-2", title: "复审", role: "review", provider: .antigravity)
        var previous = HubReview(round: 1, itemID: "review-1", attemptID: "x", requirementRevision: 1,
                                 snapshot: String(repeating: "b", count: 40), verdict: .revise, summary: "", fingerprint: "f",
                                 reviewerProvider: .antigravity)
        previous.issues = [HubReviewIssue(id: "R1-1", severity: .must, problem: "Wrong year")]
        let diff = "diff --git a/ch.md b/ch.md\n--- a/ch.md\n+++ b/ch.md\n@@ -1 +1 @@\n-1997\n+1998"
        let prompt = ReviewRules.reviewerPrompt(task: task, item: item, round: 2, mode: .text, previous: previous,
                                                diff: diff, changed: FileDiffNames.paths(in: diff), correction: nil)
        XCTAssertTrue(prompt.contains("```diff\n" + diff))
        XCTAssertTrue(prompt.contains("Changed files: ch.md"))
        XCTAssertTrue(prompt.contains("R1-1"))
        XCTAssertFalse(prompt.contains("run `git"))
        XCTAssertFalse(prompt.contains(".patch"))
        let huge = String(repeating: "+line\n", count: 20_000)
        let cut = ReviewRules.reviewerPrompt(task: task, item: item, round: 2, mode: .text, previous: previous,
                                             diff: huge, changed: ["ch.md"], correction: nil)
        XCTAssertLessThan(cut.count, ReviewRules.embeddedDiffLimit + 6_000)
        XCTAssertTrue(cut.contains("too large"))
    }

    func testChangedPathsFromPatchHeadersIncludeDeletions() {
        let patch = "--- a/old.md\n+++ /dev/null\n--- a/a.md\n+++ b/a.md\n--- /dev/null\n+++ b/new.md\n"
        XCTAssertEqual(FileDiffNames.paths(in: patch), ["old.md", "a.md", "new.md"])
    }

    func testFirstReviewGetsFullTextWhenItIsShorterThanTheDiff() {
        let current = [(path: "ch.md", text: String(repeating: "雨", count: 100))]
        let rewrite = String(repeating: "-旧\n+新\n", count: 200)
        XCTAssertEqual(ReviewRules.Evidence.choose(diff: rewrite, current: current), .fullText(current))
        XCTAssertEqual(ReviewRules.Evidence.choose(diff: "-a\n+b", current: current), .diff("-a\n+b"))
        XCTAssertEqual(ReviewRules.Evidence.choose(diff: rewrite, current: nil), .diff(rewrite))
        let task = HubTask(projectID: "p", title: "Write", goal: "Write")
        let item = WorkItem(id: "review-1", title: "审查", role: "review", provider: .codex)
        let prompt = ReviewRules.reviewerPrompt(task: task, item: item, round: 1, mode: .text, previous: nil,
                                                evidence: .fullText(current), changed: ["ch.md"], correction: nil)
        XCTAssertTrue(prompt.contains("=== ch.md ===\n" + current[0].text))
        XCTAssertTrue(prompt.contains("do not reopen these files"))
        XCTAssertFalse(prompt.contains("```diff"))
    }

    func testStrongerModelOnTheAuthorsConnectionCountsAsCrossReview() {
        let routes: [String: ProviderID] = ["lead": .codex, "review": .codex]
        // A different model chosen for review keeps the same connection.
        XCTAssertEqual(HubEngine.reviewer(routes: routes, authors: [.codex], cross: true,
                                          reviewModel: "strong", authorModels: ["cheap"]), .codex)
        // Without a distinct model, another connection is preferred when one exists.
        let two: [String: ProviderID] = ["lead": .codex, "review": .codex, "backend": .antigravity]
        XCTAssertEqual(HubEngine.reviewer(routes: two, authors: [.codex], cross: true), .antigravity)
        XCTAssertEqual(HubEngine.reviewer(routes: two, authors: [.codex], cross: true,
                                          reviewModel: "strong", authorModels: ["cheap"]), .codex)
        var review = HubReview(round: 1, itemID: "review-1", attemptID: "a", requirementRevision: 1, snapshot: "s",
                               verdict: .pass, summary: "", fingerprint: "", reviewerProvider: .codex)
        review.authorProviders = [.codex]
        XCTAssertTrue(review.selfReview)
        review.reviewerModel = "strong"
        review.authorModels = ["cheap"]
        XCTAssertFalse(review.selfReview)
        review.authorModels = ["strong"]
        XCTAssertTrue(review.selfReview)
    }

    func testReviewerGetsTheSourcesTheTaskNames() {
        var task = HubTask(projectID: "p", title: "Write", goal: "按 brief.md 扩写 chapters/01.md，事实以 notes/interview.md 为准。")
        task.acceptance = ["与 notes/interview.md 一致"]
        let existing: Set<String> = ["brief.md", "notes/interview.md", "chapters/01.md"]
        let found = ReviewRules.referencePaths(in: task, exists: { existing.contains($0) }, excluding: ["chapters/01.md"])
        XCTAssertEqual(found, ["brief.md", "notes/interview.md"])
        let item = WorkItem(id: "review-1", title: "审查", role: "review", provider: .codex)
        let prompt = ReviewRules.reviewerPrompt(task: task, item: item, round: 1, mode: .text, previous: nil,
                                                evidence: .diff("+x"), changed: ["chapters/01.md"], correction: nil,
                                                sources: [("notes/interview.md", "老陈干了二十年")])
        XCTAssertTrue(prompt.contains("=== notes/interview.md (reference) ===\n老陈干了二十年"))
        XCTAssertTrue(prompt.contains("authoritative"))
    }
}


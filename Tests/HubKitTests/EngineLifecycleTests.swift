import Foundation
import XCTest
import HubGit
import HubProviders
@testable import HubKit

final class EngineLifecycleTests: XCTestCase {
    struct Fixture {
        var root: URL
        var source: URL
        var engine: HubEngine
        var store: HubStore
        var task: HubTask
    }

    private func fixture(script: String, configure: (inout HubConfiguration) -> Void = { _ in },
                         acceptance: [String] = [], reviewRounds: Int? = nil,
                         workMode: HubWorkMode? = nil, reviewer: String? = nil, reviewerRevises: Bool? = nil,
                         prepare: (inout HubTask) -> Void = { _ in }) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-engine-\(UUID())")
        let work = root.appendingPathComponent("work")
        let source = root.appendingPathComponent("original")
        let cli = root.appendingPathComponent("codex-fixture")
        let git = try GitWorkspaceService(managedRoot: work)
        _ = try git.initializeProject(at: source)
        let store = try HubStore(directory: root.appendingPathComponent("db"))
        var p = HubProject(name: "Fixture",path: source.path)
        p.workMode = workMode
        try store.saveProject(p)
        var cfg = HubConfiguration()
        cfg.verificationCommands = [["/bin/test","-f","result.txt"]]
        cfg.enabledRoles = ["lead"]
        configure(&cfg)
        var draft = HubTask(projectID:p.id,title:"Write result",goal:"Write result.txt.",acceptance:acceptance,overrides:cfg)
        draft.reviewRounds = reviewRounds
        draft.reviewerRevises = reviewerRevises
        prepare(&draft)
        let task = try store.createTask(draft)
        try Data(("#!/bin/sh\nset -eu\n" + script).utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions:0o700], ofItemAtPath: cli.path)
        var executables = ["codex": cli]
        if let reviewer {
            let agy = root.appendingPathComponent("agy-fixture")
            try Data(reviewer.utf8).write(to: agy)
            try FileManager.default.setAttributes([.posixPermissions:0o700], ofItemAtPath: agy.path)
            executables["antigravity"] = agy
        }
        return Fixture(root:root,source:source,engine:HubEngine(store:store,workspaceRoot:work,availableExecutables:executables),store:store,task:task)
    }

    private let writes = #"""
    prompt=$(cat)
    printf '%s\n' '{"type":"thread.started","thread_id":"ac013e45-bf70-40ee-b91a-1aaea3ee3dd1"}'
    sleep 0.35
    case "$prompt" in
      *FOLLOWUP_REQUEST*) printf 'amended\n' > result.txt ;;
      *) printf 'initial\n' > result.txt ;;
    esac
    printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Produced result.txt."}}' '{"type":"turn.completed","usage":{"input_tokens":4,"output_tokens":2}}'
    """#

    private func wait(_ f: Fixture, until predicate: (HubTask) -> Bool) async throws -> HubTask {
        let deadline = Date().addingTimeInterval(45)
        while Date() < deadline {
            let t = try f.store.task(f.task.id)
            if predicate(t) { return t }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        let last = try f.store.task(f.task.id)
        throw NSError(domain:"EngineTestTimeout", code:1, userInfo:[NSLocalizedDescriptionKey:"\(last.state) / \(last.phase) / \(last.attentionReason ?? "") / \(last.summary)"])
    }

    func testInputDuringOnlyAttemptGetsNewTurnBeforeCompletion() async throws {
        let f = try fixture(script:writes)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        _ = try await wait(f) { $0.attempts.first?.state == .running }
        let msg = HubMessage(taskID:f.task.id,sender:"user",recipient:"task",text:"FOLLOWUP_REQUEST",requirementRevision:1)
        try f.store.saveMessage(msg)
        let result = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(result.state,.completed,result.summary)
        XCTAssertEqual(result.attempts.count,2)
        let committedAnswers = try f.store.messages(taskID:f.task.id).filter { $0.sender == "lead" && $0.recipient == "user" }
        XCTAssertEqual(committedAnswers.compactMap(\.attemptID), result.attempts.map(\.id))
        XCTAssertTrue(committedAnswers.allSatisfy { $0.finalStreamGroup?.hasPrefix("text/") == true })
        XCTAssertTrue(try f.store.events(taskID:f.task.id).contains { $0.providerEventType == "item.completed" })
        XCTAssertEqual(try f.store.messages(taskID:f.task.id).first(where: { $0.id == msg.id })?.delivery,.processed)
        let taskPath = try XCTUnwrap(result.workspace?.path)
        XCTAssertEqual(try String(contentsOfFile:taskPath+"/result.txt"),"amended\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath:f.source.appendingPathComponent("result.txt").path))
        XCTAssertTrue(result.verifications.contains { $0.state == .passed && $0.snapshot == result.workspace?.snapshot })
    }

    func testRetriesUseOnePersistentBudgetAndNeverCompleteFromExitAlone() async throws {
        let script = #"""
        cat >/dev/null
        printf '%s\n' '{"type":"turn.failed","error":{"message":"network connection timeout"}}'
        exit 1
        """#
        let f = try fixture(script:script) { $0.maxRetries = 1 }
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let result = try await wait(f) { $0.state == .needsUser }
        XCTAssertEqual(result.retryCount,1)
        XCTAssertEqual(result.attempts.count,2,result.summary)
        XCTAssertFalse(result.attempts.contains { $0.state == .succeeded })
    }

    func testCancelLeavesPartialEvidenceAndDoesNotLaunchNextTurn() async throws {
        let f = try fixture(script:writes)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        _ = try await wait(f) { $0.attempts.first?.state == .running }
        _ = try await wait(f) { $0.attempts.first?.providerSessionID != nil }
        try await f.engine.cancel(f.task.id)
        let result = try f.store.task(f.task.id)
        XCTAssertEqual(result.state,.cancelled)
        XCTAssertEqual(result.attempts.count,1)
        XCTAssertEqual(result.attempts.first?.state,.cancelled)
        XCTAssertTrue(result.artifacts.isEmpty)
        try await f.engine.start(f.task.id)
        XCTAssertEqual(try f.store.task(f.task.id).state,.cancelled)
    }

    func testManualAcceptanceRequiresActualCurrentSnapshotAndEvidence() async throws {
        let f = try fixture(script:writes,acceptance:["Read and approve the output"])
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let waiting = try await wait(f) { $0.state == .needsUser }
        let check = try XCTUnwrap(waiting.verifications.first { $0.actor == "manual" })
        XCTAssertEqual(check.snapshot, waiting.workspace?.snapshot)
        try await f.engine.recordHumanCheck(f.task.id,verificationID:check.id,reason:"Reviewed result.txt")
        let done = try await wait(f) { $0.state == .completed }
        XCTAssertTrue(done.verifications.contains { $0.reason == "Reviewed result.txt" && $0.state == .passed })
        XCTAssertEqual(done.attempts.count,1)
    }
    func testRevisedRequirementRejectsLateAttemptAndPreservesOriginal() async throws {
        let script = #"""
        prompt=$(cat)
        case "$prompt" in
          *NEW_REQUIREMENT*) printf 'new\n' > result.txt ;;
          *) printf 'old\n' > obsolete.txt; sleep 15 ;;
        esac
        printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Saved."}}' '{"type":"turn.completed"}'
        """#
        let f = try fixture(script:script)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        _ = try await wait(f) { task in
            guard let path = task.attempts.first?.workspace?.path else { return false }
            return FileManager.default.fileExists(atPath:path+"/obsolete.txt")
        }
        try await f.engine.changeRequirements(f.task.id,goal:"NEW_REQUIREMENT: create result.txt",acceptance:[])
        let final = try await wait(f) { [.needsUser,.completed].contains($0.state) }
        XCTAssertEqual(final.state,.completed,final.summary)
        XCTAssertEqual(final.requirementRevision,2)
        XCTAssertEqual(final.attempts.first?.state,.interrupted)
        XCTAssertNil(final.attempts.first?.integratedCommit)
        let path = try XCTUnwrap(final.workspace?.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath:path+"/obsolete.txt"))
        XCTAssertEqual(try String(contentsOfFile:path+"/result.txt"),"new\n")
        XCTAssertEqual(try f.store.requirementHistory(taskID:f.task.id).count,2)
    }

    func testExplicitReverificationBindsChecksToEditedDeliveryCommit() async throws {
        let f = try fixture(script:writes)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let first = try await wait(f) { $0.state == .completed }
        let path = try XCTUnwrap(first.workspace?.path)
        try Data("user reviewed change".utf8).write(to:URL(fileURLWithPath:path+"/result.txt"))
        try await f.engine.reverify(f.task.id)
        let second = try await wait(f) { $0.state == .completed }
        XCTAssertNotEqual(first.workspace?.snapshot,second.workspace?.snapshot)
        XCTAssertTrue(second.verifications.contains { $0.state == .passed && $0.snapshot == second.workspace?.snapshot })
        XCTAssertTrue(second.verifications.contains { $0.state == .passed && $0.snapshot == first.workspace?.snapshot })
        XCTAssertEqual(second.attempts.count,1)
    }

    func testIdenticalFailedCheckAndUnchangedRepairStopEarly() async throws {
        let f = try fixture(script:writes,configure:{ $0.verificationCommands = [["/usr/bin/grep","wanted","result.txt"]] })
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let result = try await wait(f) { $0.state == .needsUser }
        XCTAssertEqual(result.attentionReason,"no_progress",result.summary)
        XCTAssertEqual(result.repairCount,1)
        XCTAssertEqual(result.attempts.count,2)
        XCTAssertEqual(result.verifications.filter { $0.required && $0.state == .failed }.count,2)
    }

    // MARK: Review loop

    /// The reviewer answers by round; `issue` is the must-fix problem text for a round.
    private func reviewer(round1: String, round2: String, round3: String = "", revise: String = "printf 'amended\\n' > result.txt") -> String {
        func verdict(_ body: String) -> String {
            body.isEmpty ? "" : #"printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Reviewed.\n\#(body)"}}' '{"type":"turn.completed"}'; exit 0"#
        }
        return #"""
        prompt=$(cat)
        printf '%s\n' '{"type":"thread.started","thread_id":"ac013e45-bf70-40ee-b91a-1aaea3ee3dd1"}'
        case "$prompt" in
          *"review gate, round 1."*) \#(verdict(round1)) ;;
          *"review gate, round 2."*) \#(verdict(round2)) ;;
          *"review gate, round 3."*) \#(verdict(round3)) ;;
          *"Agent Hub revision order"*) \#(revise) ;;
          *) printf 'initial\n' > result.txt ;;
        esac
        printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Done."}}' '{"type":"turn.completed"}'
        """#
    }

    private func revise(_ problem: String) -> String {
        #"{\"verdict\":\"revise\",\"summary\":\"Needs work\",\"issues\":[{\"id\":\"R1\",\"severity\":\"must\",\"path\":\"result.txt\",\"anchor\":\"initial\",\"problem\":\"\#(problem)\"}]}"#
    }
    private let pass = #"{\"verdict\":\"pass\",\"summary\":\"Good\",\"resolved\":[\"R1\"],\"issues\":[{\"severity\":\"nit\",\"problem\":\"Tiny wording\"}]}"#

    func testReviseThenPassEntersVerificationWithRecordedRounds() async throws {
        let f = try fixture(script: reviewer(round1: revise("Says initial instead of amended"), round2: pass), reviewRounds: 2)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        XCTAssertEqual(done.plan?.items.map(\.id), ["implementation","review-1","revise-1","review-2"])
        XCTAssertEqual(done.reviews?.map(\.verdict), [.revise,.pass])
        XCTAssertEqual(done.reviews?.first?.outcome, .revising)
        XCTAssertEqual(done.reviews?.last?.baseSnapshot, done.reviews?.first?.snapshot)
        XCTAssertTrue(done.verifications.contains { $0.name == "Review · Round 2" && $0.state == .passed && $0.snapshot == done.workspace?.snapshot })
        XCTAssertTrue(done.verifications.contains { $0.name == "Review · Round 1" && $0.state == .failed })
        XCTAssertEqual(done.repairCount, 0)
        XCTAssertEqual(try String(contentsOfFile: try XCTUnwrap(done.workspace?.path) + "/result.txt"), "amended\n")
        let reviewAttempt = try XCTUnwrap(done.attempts.first { $0.itemID == "review-1" })
        XCTAssertTrue(reviewAttempt.changedPaths.isEmpty)
    }

    func testSameMustIssuesTwiceStopsWithoutProgress() async throws {
        let same = revise("Still wrong")
        let f = try fixture(script: reviewer(round1: same, round2: same, revise: "printf 'edit %s\\n' $$ > result.txt"), reviewRounds: 3)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let result = try await wait(f) { $0.state == .needsUser }
        XCTAssertEqual(result.attentionReason, "review_no_progress", result.summary)
        XCTAssertEqual(result.reviews?.count, 2)
        XCTAssertEqual(result.reviews?.last?.outcome, .escalated)
        XCTAssertFalse(result.plan?.items.contains { $0.id == "review-3" } ?? true)
    }

    func testRoundLimitHandsOpenIssuesToUserAndResumeProceedsToVerification() async throws {
        let f = try fixture(script: reviewer(round1: revise("First problem"), round2: revise("Second problem")), reviewRounds: 2)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let stopped = try await wait(f) { $0.state == .needsUser }
        XCTAssertEqual(stopped.attentionReason, "review_budget", stopped.summary)
        XCTAssertTrue(stopped.summary.contains("Second problem"))
        XCTAssertNotNil(stopped.workspace?.snapshot)
        try await f.engine.resume(f.task.id)
        let done = try await wait(f) { $0.state == .completed || ($0.state == .needsUser && $0.attentionReason != "review_budget") }
        XCTAssertEqual(done.state, .completed, done.summary)
        XCTAssertEqual(done.reviews?.count, 2)
    }

    func testUnreadableVerdictRetriesOnceThenAsksUser() async throws {
        let f = try fixture(script: reviewer(round1: "Looks fine to me, no JSON here.", round2: ""), reviewRounds: 1)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let result = try await wait(f) { $0.state == .needsUser }
        XCTAssertEqual(result.attentionReason, "review_protocol", result.summary)
        XCTAssertEqual(result.attempts.filter { $0.itemID == "review-1" }.count, 2)
        XCTAssertNil(result.reviews)
        XCTAssertFalse(result.verifications.contains { $0.actor == "review" })
    }

    /// An Antigravity double: its read-only shell is refused, as in the real adapter, and it still answers.
    private let refusedReviewer = #"""
    #!/usr/bin/env python3
    import json, sys
    prompt = json.loads(sys.stdin.read())["message"]["content"]
    def emit(o): print(json.dumps(o, ensure_ascii=False), flush=True)
    emit({"event": "init", "conversation_id": "c-1"})
    emit({"event": "step_update", "step_update": {"step_type": "tool", "step_index": 1, "conversation_id": "c-1",
          "tool_name": "run_command", "state": "ERROR",
          "tool_info": {"error": {"type": "TOOL_ERROR", "message": "permission denied by policy command(*)"}}}})
    embedded = (("```diff" in prompt and "+initial" in prompt) or "=== result.txt ===\ninitial" in prompt) and "run `git" not in prompt
    verdict = {"verdict": "pass", "summary": "Reviewed the embedded change.", "issues": []} if embedded else \
              {"verdict": "blocked", "summary": "No change was provided.", "questions": ["Where is the diff?"], "issues": []}
    emit({"event": "result", "result": {"conversation_id": "c-1", "status": "SUCCESS",
          "response": "Done.\n" + json.dumps(verdict), "usage": {"input_tokens": 5, "output_tokens": 2}}})
    """#

    func testMistypedWorkspacePathsNeedTheWorktreeFolderAndAnOutsidePrefix() {
        let work = URL(fileURLWithPath: "/private/var/folders/hz/T/lab.abc/R1/managed/worktrees/07270aeb-3b73")
        let slip = "/private/var/folders/hz/R1/managed/worktrees/07270aeb-3b73/payroll/engine.py"
        XCTAssertEqual(HubEngine.mistypedWorkspacePaths([slip], workspace: work)?.map(\.intended), ["payroll/engine.py"])
        // Inside the workspace (either spelling of /var): a real refusal, not a slip.
        XCTAssertNil(HubEngine.mistypedWorkspacePaths([work.path + "/payroll/engine.py"], workspace: work))
        XCTAssertNil(HubEngine.mistypedWorkspacePaths(["/var/folders/hz/T/lab.abc/R1/managed/worktrees/07270aeb-3b73/a.py"], workspace: work))
        // No worktree folder, nothing after it, a climb, or one unrelated path among slips.
        XCTAssertNil(HubEngine.mistypedWorkspacePaths(["/etc/hosts"], workspace: work))
        XCTAssertNil(HubEngine.mistypedWorkspacePaths(["/tmp/07270aeb-3b73"], workspace: work))
        XCTAssertNil(HubEngine.mistypedWorkspacePaths(["/tmp/07270aeb-3b73/../../etc/passwd"], workspace: work))
        XCTAssertNil(HubEngine.mistypedWorkspacePaths([slip, "/Users/someone/.ssh/id_rsa"], workspace: work))
        XCTAssertNil(HubEngine.mistypedWorkspacePaths([], workspace: work))
    }

    /// An Antigravity author that writes half its work, then names the file with a mistyped workspace prefix,
    /// as Hydrogen did in the real run. Told the right path, it finishes on top of the kept half.
    private func slippingAuthor(wrongPath: String? = nil) -> String {
        #"""
        #!/usr/bin/env python3
        import json, os, sys
        prompt = json.loads(sys.stdin.read())["message"]["content"]
        def emit(o): print(json.dumps(o, ensure_ascii=False), flush=True)
        emit({"event": "init", "conversation_id": "c-1"})
        cwd = os.getcwd()
        if "Your previous turn on this assignment ended" in prompt:
            assert open("part.txt").read() == "first half\n", "the kept edits must carry over"
            assert ("The workspace is now " + os.path.realpath(cwd) + ";") in prompt, "the order names the resolved workspace"
            open("result.txt", "w").write("done\n")
            emit({"event": "result", "result": {"conversation_id": "c-1", "status": "SUCCESS", "response": "Finished.",
                  "usage": {"input_tokens": 5, "output_tokens": 2}}})
            sys.exit(0)
        open("part.txt", "w").write("first half\n")
        wrong = \#(wrongPath.map { "\"" + $0 + "\"" } ?? "\"/tmp/elsewhere/\" + os.path.basename(cwd) + \"/result.txt\"")
        emit({"event": "step_update", "step_update": {"step_type": "tool", "step_index": 1, "conversation_id": "c-1",
              "tool_name": "edit_file", "state": "ERROR", "tool_info": {"name": "edit_file", "parameters": {"Path": wrong},
              "error": {"type": "TOOL_ERROR", "message": "permission check failed: user denied permission for write_file(" + wrong + ")"}}}})
        emit({"event": "result", "result": {"conversation_id": "c-1", "status": "SUCCESS", "response": "",
              "usage": {"input_tokens": 5, "output_tokens": 2}, "denied_actions": [{"action": "write_file"}]}})
        """#
    }

    func testMistypedWorkspacePathContinuesTheAuthorWithKeptWork() async throws {
        let f = try fixture(script: writes, configure: {
            $0.roles = ["lead": .antigravity]
            $0.models = ["lead": "gemini-4-hydrogen-high"]
        }, workMode: .code, reviewer: slippingAuthor(), prepare: { task in
            task.plan = nil
        })
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        let authors = done.attempts.filter { $0.role == "lead" && $0.itemID != "@plan" }
        XCTAssertEqual(authors.map(\.failureKind), ["path_mistyped", nil])
        XCTAssertTrue(authors.first?.failure?.contains("应为工作区内的 result.txt") == true, authors.first?.failure ?? "")
        XCTAssertEqual(done.retryCount, 0, "a path slip does not spend the retry budget")
    }

    func testRefusedPathOutsideTheWorkspaceStillAsksTheUser() async throws {
        let f = try fixture(script: writes, configure: {
            $0.roles = ["lead": .antigravity]
            $0.models = ["lead": "gemini-4-hydrogen-high"]
        }, workMode: .code, reviewer: slippingAuthor(wrongPath: "/etc/hosts"))
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let stopped = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(stopped.state, .needsUser)
        XCTAssertEqual(stopped.attentionReason, "permission", stopped.summary)
    }

    func testAutomaticPlanSkipsPlanningWithTwoConnectionsAndUsesChosenModel() async throws {
        let f = try fixture(script: writes, configure: {
            $0.roles = ["lead": .codex, "frontend": .antigravity]
            $0.enabledRoles = ["lead", "frontend"]
        }, workMode: .code, reviewer: refusedReviewer, prepare: { task in
            let plan = StrategyRules.decide(.init(workMode: .code, hasChecks: true,
                                                  available: [.codex: ["gpt-6.2-sol"], .antigravity: ["gemini-4-hydrogen-high"]],
                                                  leadProvider: .codex))
            StrategyRules.apply(plan, to: &task)
        })
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        XCTAssertFalse(done.attempts.contains { $0.itemID == "@plan" }, "The automatic plan needs no planning call")
        XCTAssertEqual(done.plan?.items.map(\.id), ["implementation"])
        XCTAssertEqual(done.attempts.first?.provider, .codex)
        XCTAssertEqual(done.attempts.first?.model, "gpt-6.2-sol")
        XCTAssertTrue(done.plan?.items.first?.deliverables.contains { $0.contains("关键边界") } == true)
        XCTAssertNil(done.reviews)
        XCTAssertEqual(done.strategy?.source, .auto)
    }

    func testAutomaticPlanEscalatesOnceWhenRepairsRunOut() async throws {
        let script = #"""
        prompt=$(cat)
        printf '%s\n' '{"type":"thread.started","thread_id":"ac013e45-bf70-40ee-b91a-1aaea3ee3dd1"}'
        case "$prompt" in
          *"review gate, round 1."*"did not pass. The command is fixed"*) printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Reviewed.\n\#(revise("result.txt is missing"))"}}' '{"type":"turn.completed"}'; exit 0 ;;
          *"Agent Hub revision order"*) printf 'fixed\n' > result.txt ;;
          *) printf 'x = 1\n' > draft.py ;;
        esac
        printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Done."}}' '{"type":"turn.completed"}'
        """#
        let f = try fixture(script: script, configure: { $0.maxRepairs = 1 }, workMode: .code, prepare: { task in
            let plan = StrategyRules.decide(.init(workMode: .code, hasChecks: true,
                                                  available: [.codex: ["gpt-6.2-sol", "gpt-6.2-astra"]], leadProvider: .codex))
            XCTAssertEqual(plan.escalationModel, "gpt-6.2-astra")
            StrategyRules.apply(plan, to: &task)
        })
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        XCTAssertEqual(done.reviews?.count, 1)
        XCTAssertEqual(done.attempts.first { $0.itemID == "review-1" }?.model, "gpt-6.2-astra")
        XCTAssertEqual(done.attempts.first { $0.itemID == "revise-1" }?.model, "gpt-6.2-astra")
        XCTAssertEqual(done.attempts.first { $0.itemID == "implementation" }?.model, "gpt-6.2-sol")
        XCTAssertTrue(try f.store.events(taskID: f.task.id, limit: 2000).contains { $0.kind == "strategy.escalated" })
    }

    func testWritingReviewSkipsPlanningAndKeepsVerdictDespiteRefusedTool() async throws {
        let f = try fixture(script: writes, configure: {
            $0.roles = ["lead": .codex, "review": .antigravity]
            $0.enabledRoles = ["lead", "review"]
        }, reviewRounds: 2, workMode: .text, reviewer: refusedReviewer)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        XCTAssertFalse(done.attempts.contains { $0.itemID == "@plan" }, "A writing task with a review gate needs no planning call")
        XCTAssertEqual(done.plan?.items.map(\.id), ["implementation","review-1"])
        let review = try XCTUnwrap(done.reviews?.first)
        XCTAssertEqual(review.verdict, .pass)
        XCTAssertEqual(review.reviewerProvider, .antigravity)
        XCTAssertFalse(review.selfReview)
        XCTAssertTrue(try f.store.events(taskID:f.task.id).contains { $0.kind == "review.tool_denied" })
    }

    func testReviewerFinalizesMustFixIssuesWithoutAnotherRound() async throws {
        let f = try fixture(script: reviewer(round1: revise("Says initial instead of amended"), round2: pass),
                            configure: { $0.models = ["lead": "cheap", "review": "strong"] },
                            reviewRounds: 2, reviewerRevises: true)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        XCTAssertEqual(done.plan?.items.map(\.id), ["implementation","review-1","revise-1"])
        XCTAssertEqual(done.plan?.items.last?.role, "review")
        XCTAssertEqual(done.attempts.first { $0.itemID == "revise-1" }?.model, "strong")
        XCTAssertEqual(done.attempts.first { $0.itemID == "implementation" }?.model, "cheap")
        XCTAssertEqual(done.reviews?.count, 1)
        XCTAssertEqual(try String(contentsOfFile: try XCTUnwrap(done.workspace?.path) + "/result.txt"), "amended\n")
    }

    /// Code with command checks: the free checks and their repairs run before the paid review sees the work.
    func testCodeReviewWaitsForChecksAndCanReadUnchangedFiles() async throws {
        let script = #"""
        prompt=$(cat)
        printf '%s\n' '{"type":"thread.started","thread_id":"ac013e45-bf70-40ee-b91a-1aaea3ee3dd1"}'
        case "$prompt" in
          *"review gate, round 1."*)
            printf '%s' "$prompt" > "$(dirname "$0")/review-prompt.txt"
            printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Reviewed.\n{\"verdict\":\"pass\",\"summary\":\"Good\",\"issues\":[]}"}}' '{"type":"turn.completed"}'; exit 0 ;;
          *"失败的命令"*) printf 'wanted\n' > result.txt ;;
          *) printf 'initial\n' > result.txt ;;
        esac
        printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Done."}}' '{"type":"turn.completed"}'
        """#
        let f = try fixture(script: script, configure: { $0.verificationCommands = [["/usr/bin/grep","wanted","result.txt"]] },
                            reviewRounds: 1, workMode: .code)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        XCTAssertEqual(done.plan?.items.map(\.id), ["implementation","repair-1","review-1"])
        XCTAssertEqual(done.reviews?.first?.verdict, .pass)
        let prompt = try String(contentsOf: f.root.appendingPathComponent("review-prompt.txt"))
        XCTAssertTrue(prompt.contains("Project checks on this version"), prompt)
        XCTAssertTrue(prompt.contains("passed"), prompt)
        XCTAssertTrue(prompt.contains("open those files with your read tools"), prompt)
        XCTAssertFalse(prompt.contains("shell commands are refused"), prompt)
        XCTAssertTrue(done.verifications.contains { $0.name == "Review · Round 1" && $0.state == .passed && $0.snapshot == done.workspace?.snapshot })
    }

    /// A check that the reviewer's finalization broke is repaired by the author, not by the reviewer.
    func testCheckBrokenByReviewerFinalizationGoesBackToAuthor() async throws {
        let script = #"""
        prompt=$(cat)
        printf '%s\n' '{"type":"thread.started","thread_id":"ac013e45-bf70-40ee-b91a-1aaea3ee3dd1"}'
        case "$prompt" in
          *"review gate, round 1."*)
            printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Reviewed.\n{\"verdict\":\"revise\",\"summary\":\"Needs work\",\"issues\":[{\"id\":\"R1\",\"severity\":\"must\",\"path\":\"result.txt\",\"anchor\":\"wanted\",\"problem\":\"Rename it\"}]}"}}' '{"type":"turn.completed"}'; exit 0 ;;
          *"失败的命令"*) printf 'wanted again\n' > result.txt ;;
          *"Agent Hub revision order"*) printf 'broken\n' > result.txt ;;
          *) printf 'wanted\n' > result.txt ;;
        esac
        printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Done."}}' '{"type":"turn.completed"}'
        """#
        let f = try fixture(script: script, configure: {
            $0.verificationCommands = [["/usr/bin/grep","wanted","result.txt"]]
            $0.models = ["lead": "cheap", "review": "strong"]
        }, reviewRounds: 2, workMode: .code, reviewerRevises: true)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        XCTAssertEqual(done.plan?.items.map(\.id), ["implementation","review-1","revise-1","repair-1"])
        XCTAssertEqual(done.plan?.items.first { $0.id == "repair-1" }?.role, "lead")
        XCTAssertEqual(done.attempts.first { $0.itemID == "revise-1" }?.model, "strong")
        XCTAssertEqual(done.attempts.first { $0.itemID == "repair-1" }?.model, "cheap")
        XCTAssertEqual(done.reviews?.count, 1)
    }

    // MARK: Review round interrupted

    /// The first round-1 review streams a must-fix verdict, then hangs before its turn completes, so the
    /// verdict text already exists when the review is paused, cancelled or superseded. Any later round-1 review passes.
    private let streamedVerdictThenHang = #"""
    prompt=$(cat)
    dir=$(dirname "$0")
    printf '%s\n' '{"type":"thread.started","thread_id":"ac013e45-bf70-40ee-b91a-1aaea3ee3dd1"}'
    case "$prompt" in
      *"review gate, round 1."*)
        if [ ! -f "$dir/reviewed-once" ]; then
          : > "$dir/reviewed-once"
          printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Reviewed.\n{\"verdict\":\"revise\",\"summary\":\"Needs work\",\"issues\":[{\"id\":\"R1\",\"severity\":\"must\",\"path\":\"result.txt\",\"anchor\":\"initial\",\"problem\":\"Stale verdict\"}]}"}}'
          : > "$dir/verdict-streamed"
          sleep 15
        else
          printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Reviewed.\n{\"verdict\":\"pass\",\"summary\":\"Good\",\"issues\":[]}"}}'
        fi
        printf '%s\n' '{"type":"turn.completed"}'; exit 0 ;;
      *"Agent Hub revision order"*) printf 'amended\n' > result.txt ;;
      *NEW_REQUIREMENT*) printf 'new\n' > result.txt ;;
      *) printf 'initial\n' > result.txt ;;
    esac
    printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Done."}}' '{"type":"turn.completed"}'
    """#

    private func waitForStreamedVerdict(_ f: Fixture) async throws {
        let marker = f.root.appendingPathComponent("verdict-streamed").path
        _ = try await wait(f) { task in
            FileManager.default.fileExists(atPath: marker) &&
                task.attempts.contains { $0.itemID == "review-1" && $0.state == .running }
        }
    }

    func testPausedReviewDiscardsItsStreamedVerdictAndReviewsAgainOnResume() async throws {
        let f = try fixture(script: streamedVerdictThenHang, reviewRounds: 2)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        try await waitForStreamedVerdict(f)
        try await f.engine.pause(f.task.id)
        let paused = try f.store.task(f.task.id)
        XCTAssertEqual(paused.state, .paused, paused.summary)
        XCTAssertEqual(paused.attempts.first { $0.itemID == "review-1" }?.state, .interrupted)
        XCTAssertNil(paused.reviews, "A verdict from an interrupted review must not be recorded")
        XCTAssertFalse(paused.plan?.items.contains { $0.id == "revise-1" } ?? true)
        XCTAssertFalse(paused.verifications.contains { $0.actor == "review" })

        try await f.engine.resume(f.task.id)
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        XCTAssertEqual(done.plan?.items.map(\.id), ["implementation","review-1"])
        XCTAssertEqual(done.reviews?.map(\.verdict), [.pass])
        XCTAssertEqual(done.attempts.filter { $0.itemID == "review-1" }.map(\.state), [.interrupted, .succeeded])
        XCTAssertEqual(done.reviews?.first?.attemptID, done.attempts.last { $0.itemID == "review-1" }?.id)
        XCTAssertTrue(done.verifications.contains { $0.name == "Review · Round 1" && $0.state == .passed && $0.snapshot == done.workspace?.snapshot })
        XCTAssertEqual(try String(contentsOfFile: try XCTUnwrap(done.workspace?.path) + "/result.txt"), "initial\n")
    }

    func testCancelledReviewSchedulesNoRevisionAndStaysCancelled() async throws {
        let f = try fixture(script: streamedVerdictThenHang, reviewRounds: 2)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        try await waitForStreamedVerdict(f)
        try await f.engine.cancel(f.task.id)
        try await f.engine.start(f.task.id)
        try await Task.sleep(nanoseconds: 500_000_000)
        let result = try f.store.task(f.task.id)
        XCTAssertEqual(result.state, .cancelled)
        XCTAssertEqual(result.attempts.filter { $0.itemID == "review-1" }.map(\.state), [.cancelled])
        XCTAssertNil(result.reviews)
        XCTAssertFalse(result.plan?.items.contains { $0.id == "revise-1" } ?? true)
        XCTAssertFalse(result.verifications.contains { $0.actor == "review" })
        XCTAssertFalse(try f.store.events(taskID: f.task.id, limit: 2000).contains { $0.kind == "review.revision_scheduled" },
                       "A cancelled review's verdict must not schedule a revision")
    }

    /// A user follow-up queued during a passing review edits the reviewed work, so it is reviewed again.
    func testFollowUpAfterPassingReviewIsReviewedAgain() async throws {
        let script = #"""
        prompt=$(cat)
        dir=$(dirname "$0")
        printf '%s\n' '{"type":"thread.started","thread_id":"ac013e45-bf70-40ee-b91a-1aaea3ee3dd1"}'
        case "$prompt" in
          *"review gate, round "*)
            : > "$dir/review-running"
            sleep 1
            printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Reviewed.\n{\"verdict\":\"pass\",\"summary\":\"Good\",\"issues\":[]}"}}' '{"type":"turn.completed"}'; exit 0 ;;
          *FOLLOWUP_REQUEST*) printf 'amended\n' > result.txt ;;
          *) printf 'initial\n' > result.txt ;;
        esac
        printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Done."}}' '{"type":"turn.completed"}'
        """#
        let f = try fixture(script: script, reviewRounds: 2)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let marker = f.root.appendingPathComponent("review-running").path
        _ = try await wait(f) { _ in FileManager.default.fileExists(atPath: marker) }
        try f.store.saveMessage(HubMessage(taskID:f.task.id,sender:"user",recipient:"task",text:"FOLLOWUP_REQUEST",requirementRevision:1))
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        let ids = done.plan?.items.map(\.id) ?? []
        XCTAssertEqual(ids.first, "implementation")
        XCTAssertEqual(ids.last, "review-2", "\(ids)")
        XCTAssertTrue(ids.contains { $0.hasPrefix("followup-") }, "\(ids)")
        XCTAssertEqual(done.reviews?.map(\.verdict), [.pass, .pass])
        XCTAssertEqual(done.reviews?.last?.snapshot, done.workspace?.snapshot)
        XCTAssertEqual(try String(contentsOfFile: try XCTUnwrap(done.workspace?.path) + "/result.txt"), "amended\n")
    }

    // MARK: Workflow presets and step acceptance

    /// Planner, backend, frontend and integration doubles keyed on the work order. The backend first returns
    /// the wrong message; once its step check sends it back, it returns "ready".
    private let fullstackDouble = #"""
    prompt=$(cat)
    dir=$(dirname "$0")
    printf '%s\n' '{"type":"thread.started","thread_id":"ac013e45-bf70-40ee-b91a-1aaea3ee3dd1"}'
    say() { printf '%s\n' "{\"type\":\"item.completed\",\"item\":{\"id\":\"m\",\"type\":\"agent_message\",\"text\":\"$1\"}}" '{"type":"turn.completed"}'; }
    case "$prompt" in
      *"You are the planning lead"*)
        printf '%s' "$prompt" > "$dir/planner-prompt.txt"
        printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"{\"goal\":\"Serve and show ready\",\"acceptance\":[],\"interfaces\":[\"GET /api/message returns {\\\"message\\\":\\\"ready\\\"}\"],\"checks\":[],\"questions\":[],\"items\":[{\"id\":\"backend\",\"title\":\"实现 GET /api/message\",\"role\":\"backend\",\"dependencies\":[],\"inputs\":[\"返回 JSON\"],\"deliverables\":[\"server/message.json\"],\"readScope\":[\".\"],\"writeScope\":[\"server\"]},{\"id\":\"frontend\",\"title\":\"页面显示 message\",\"role\":\"frontend\",\"dependencies\":[],\"inputs\":[],\"deliverables\":[\"web/index.html\"],\"readScope\":[\".\"],\"writeScope\":[\"web\"]},{\"id\":\"integration\",\"title\":\"联调\",\"role\":\"backend\",\"dependencies\":[\"backend\",\"frontend\"],\"inputs\":[],\"deliverables\":[\"web/app.js\"],\"readScope\":[\".\"],\"writeScope\":[\"server\",\"web\"]}]}"}}' '{"type":"turn.completed"}'; exit 0 ;;
      *"review gate, round "*)
        printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Reviewed.\n{\"verdict\":\"pass\",\"summary\":\"Matches the interface\",\"issues\":[]}"}}' '{"type":"turn.completed"}'; exit 0 ;;
      *"Assignment: 实现 GET /api/message"*)
        mkdir -p server
        case "$prompt" in
          *"的验收未通过"*) printf '{"message":"ready"}\n' > server/message.json ;;
          *) printf '{"message":"wrong"}\n' > server/message.json ;;
        esac
        ;;
      *"Assignment: 页面显示 message"*) mkdir -p web; printf '<p id="m"></p>\n' > web/index.html ;;
      *"Assignment: 联调"*)
        test -f server/message.json && grep -q ready server/message.json || exit 3
        mkdir -p web; printf 'fetch("/api/message")\n' > web/app.js ;;
    esac
    say "Done."
    """#

    private var fullstackPreset: HubWorkflowPreset {
        var preset = HubWorkflowPreset(id: "fs-test", name: "Web Fullstack Test")
        preset.planner = HubPresetAgent(provider: .codex, model: "planner-model", effort: "medium")
        var backend = HubPresetStage(id: "backend", title: "后端接口", role: "backend")
        backend.provider = .codex; backend.model = "author-model"; backend.writeScope = ["server"]
        backend.checks = [["/usr/bin/grep", "-q", "\"message\":\"ready\"", "server/message.json"]]
        var frontend = HubPresetStage(id: "frontend", title: "前端页面", role: "frontend")
        frontend.provider = .codex; frontend.model = "author-model"; frontend.writeScope = ["web"]
        var integration = HubPresetStage(id: "integration", title: "联调", role: "backend")
        integration.provider = .codex; integration.model = "author-model"
        integration.dependencies = ["backend", "frontend"]; integration.writeScope = ["server", "web"]
        preset.stages = [backend, frontend, integration]
        preset.reviewer = HubPresetAgent(provider: .codex, model: "review-model", effort: "high")
        preset.reviewRounds = 1
        preset.independentReview = true
        return preset
    }

    func testPresetRunsPlannerParallelStepsAndHoldsIntegrationUntilTheBackendCheckPasses() async throws {
        let preset = fullstackPreset
        try preset.validate()
        let f = try fixture(script: fullstackDouble, configure: {
            $0.verificationCommands = [["/bin/test", "-f", "web/app.js"]]
            $0.maxConcurrent = 2
        }, prepare: { PresetRules.apply(preset, to: &$0) })
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        XCTAssertEqual(done.preset?.name, "Web Fullstack Test")
        XCTAssertEqual(done.plan?.items.map(\.id), ["backend","frontend","integration","review-1"])
        XCTAssertEqual(done.plan?.items.first?.title, "实现 GET /api/message", "The planner refined the step title")
        XCTAssertEqual(done.plan?.items.first?.writeScope, ["server"], "Scopes stay as the preset wrote them")
        XCTAssertEqual(done.attempts.first { $0.itemID == "@plan" }?.model, "planner-model")
        XCTAssertEqual(done.attempts.first { $0.itemID == "@plan" }?.effort, "medium")
        let prompt = try String(contentsOf: f.root.appendingPathComponent("planner-prompt.txt"))
        XCTAssertTrue(prompt.contains("workflow preset \"Web Fullstack Test\""), prompt)

        // The backend failed its step check, went back to the backend, and passed on a new commit.
        let backend = done.attempts.filter { $0.itemID == "backend" }
        XCTAssertEqual(backend.map(\.state), [.failed, .succeeded], backend.map { "\($0.failureKind ?? "-") \($0.failure ?? "") \($0.workspace?.snapshot ?? "")" }.joined(separator: "\n"))
        XCTAssertEqual(backend.first?.failureKind, "step_check")
        let steps = done.verifications.filter { $0.actor == "step" }
        XCTAssertEqual(steps.map(\.state), [.failed, .passed])
        XCTAssertEqual(steps.first?.exitCode, 1)
        XCTAssertEqual(steps.first?.snapshot, backend.first?.workspace?.snapshot)
        XCTAssertEqual(steps.last?.snapshot, backend.last?.workspace?.snapshot)
        XCTAssertNotEqual(steps.first?.snapshot, steps.last?.snapshot)
        // Integration started only after the passing check; the frontend's work was kept, not redone.
        let integration = try XCTUnwrap(done.attempts.first { $0.itemID == "integration" })
        XCTAssertGreaterThanOrEqual(integration.startedAt, try XCTUnwrap(steps.last?.endedAt))
        XCTAssertEqual(done.attempts.filter { $0.itemID == "frontend" }.count, 1)
        XCTAssertEqual(done.attempts.first { $0.itemID == "integration" }?.state, .succeeded)
        // Independent final review on a model that wrote none of the steps.
        XCTAssertEqual(done.reviews?.first?.snapshot, done.workspace?.snapshot)
        XCTAssertEqual(done.attempts.first { $0.itemID == "review-1" }?.model, "review-model")
        XCTAssertEqual(done.attempts.first { $0.itemID == "review-1" }?.effort, "high")
        let path = try XCTUnwrap(done.workspace?.path)
        XCTAssertEqual(try String(contentsOfFile: path + "/server/message.json"), "{\"message\":\"ready\"}\n")
    }

    // MARK: Slim handoffs

    private let sameFileDouble = #"""
    prompt=$(cat)
    dir=$(dirname "$0")
    printf '%s\n' '{"type":"thread.started","thread_id":"ac013e45-bf70-40ee-b91a-1aaea3ee3dd1"}'
    case "$prompt" in
      *"Assignment: 第一稿"*) printf '%s' "$prompt" > "$dir/order-first.txt"; printf 'first\n' > shared.txt ;;
      *"Assignment: 第二稿"*) printf '%s' "$prompt" > "$dir/order-second.txt"; printf 'second\n' >> shared.txt ;;
    esac
    printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Done. Handled the numbered follow-up."}}' '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}'
    """#

    private func sameFilePreset() -> HubWorkflowPreset {
        var preset = HubWorkflowPreset(id: "same-file", name: "Same file")
        var first = HubPresetStage(id: "first", title: "第一稿", role: "backend")
        first.provider = .codex; first.writeScope = ["shared.txt"]
        var second = HubPresetStage(id: "second", title: "第二稿", role: "frontend")
        second.provider = .codex; second.writeScope = ["shared.txt"]; second.dependencies = ["first"]
        preset.stages = [first, second]
        preset.reviewRounds = 0
        return preset
    }

    func testEachWorkOrderCarriesOnlyItsStepsFollowUpsAndUpstreamReferences() async throws {
        let preset = sameFilePreset()
        let f = try fixture(script: sameFileDouble, configure: { $0.verificationCommands = [["/usr/bin/grep", "second", "shared.txt"]] },
                            prepare: { PresetRules.apply(preset, to: &$0) })
        defer { try? FileManager.default.removeItem(at:f.root) }
        try f.store.saveMessage(HubMessage(taskID: f.task.id, sender: "user", recipient: "backend", text: "BACKEND_NOTE keep it short", requirementRevision: 1))
        try f.store.saveMessage(HubMessage(taskID: f.task.id, sender: "user", recipient: "frontend", text: "FRONTEND_NOTE add a heading", requirementRevision: 1))
        try await f.engine.start(f.task.id)
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        let first = try String(contentsOf: f.root.appendingPathComponent("order-first.txt"))
        let second = try String(contentsOf: f.root.appendingPathComponent("order-second.txt"))
        XCTAssertTrue(first.contains("BACKEND_NOTE") && !first.contains("FRONTEND_NOTE"), first)
        XCTAssertTrue(second.contains("FRONTEND_NOTE") && !second.contains("BACKEND_NOTE"), second)
        XCTAssertTrue(second.contains("→ 前端:") || second.contains("→ frontend:"), second)
        // The receiver can find the authoritative task, revision and the upstream delivery it builds on.
        let upstream = try XCTUnwrap(done.attempts.first { $0.itemID == "first" }?.integratedCommit)
        XCTAssertTrue(second.contains("Task \(f.task.id)") && second.contains("Requirement revision 1"), second)
        XCTAssertTrue(second.contains("first (第一稿) at \(upstream.prefix(12)): shared.txt"), second)
        XCTAssertFalse(second.contains("Verification evidence:"), "Evidence dumps are left out by default")
        // Every follow-up was handled.
        let messages = try f.store.messages(taskID: f.task.id, after: 0, limit: 50).filter { $0.sender == "user" }
        XCTAssertEqual(messages.map(\.delivery), [.processed, .processed])
        XCTAssertEqual(try String(contentsOfFile: try XCTUnwrap(done.workspace?.path) + "/shared.txt"), "first\nsecond\n")
        // The recorded size is the size actually sent; the earlier full order for the same step is larger.
        let sent = try XCTUnwrap(done.attempts.first { $0.itemID == "second" }?.promptBytes)
        XCTAssertEqual(sent, second.utf8.count)
    }

    func testFullHandoffStaysAvailableForComparison() async throws {
        let preset = sameFilePreset()
        let f = try fixture(script: sameFileDouble, configure: { $0.verificationCommands = [["/usr/bin/grep", "second", "shared.txt"]] },
                            prepare: { PresetRules.apply(preset, to: &$0); $0.fullHandoff = true })
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        let second = try String(contentsOf: f.root.appendingPathComponent("order-second.txt"))
        XCTAssertTrue(second.contains("Verification evidence:") && second.contains("Saved artifact references:"), second)
    }

    // MARK: Final review bound to the delivered snapshot

    /// Reviews pass after a short wait; a FOLLOWUP_REQUEST rewrites the draft; a repair writes "wanted".
    private let passingReviewerWithFollowUp = #"""
    prompt=$(cat)
    dir=$(dirname "$0")
    printf '%s\n' '{"type":"thread.started","thread_id":"ac013e45-bf70-40ee-b91a-1aaea3ee3dd1"}'
    case "$prompt" in
      *"review gate, round "*)
        : > "$dir/review-running"
        sleep 1
        printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Reviewed.\n{\"verdict\":\"pass\",\"summary\":\"Good\",\"issues\":[]}"}}' '{"type":"turn.completed"}'; exit 0 ;;
      *FOLLOWUP_REQUEST*) printf 'amended\n' > result.txt ;;
      *"失败的命令"*) printf 'wanted\n' > result.txt ;;
      *) printf 'initial\n' > result.txt ;;
    esac
    printf '%s\n' '{"type":"item.completed","item":{"id":"m","type":"agent_message","text":"Done."}}' '{"type":"turn.completed"}'
    """#

    private func runFollowUpDuringFirstReview(rounds: Int) async throws -> (Fixture, HubTask) {
        let f = try fixture(script: passingReviewerWithFollowUp, reviewRounds: rounds, prepare: { $0.finalReview = HubFinalReviewRule() })
        try await f.engine.start(f.task.id)
        let marker = f.root.appendingPathComponent("review-running").path
        _ = try await wait(f) { _ in FileManager.default.fileExists(atPath: marker) }
        try f.store.saveMessage(HubMessage(taskID:f.task.id,sender:"user",recipient:"task",text:"FOLLOWUP_REQUEST",requirementRevision:1))
        return (f, try await wait(f) { [.completed,.needsUser].contains($0.state) })
    }

    func testFinalReviewWithRoundsLeftReviewsTheLastCommit() async throws {
        let (f, done) = try await runFollowUpDuringFirstReview(rounds: 2)
        defer { try? FileManager.default.removeItem(at:f.root) }
        XCTAssertEqual(done.state, .completed, done.summary)
        XCTAssertEqual(done.reviews?.map(\.verdict), [.pass, .pass])
        XCTAssertNotEqual(done.reviews?.first?.snapshot, done.workspace?.snapshot, "Round 1 passed the old draft")
        XCTAssertEqual(done.reviews?.last?.snapshot, done.workspace?.snapshot, "Round 2 must review the final commit")
        XCTAssertFalse(done.verifications.contains { $0.name == "Human · 终稿确认" })
        XCTAssertEqual(try String(contentsOfFile: try XCTUnwrap(done.workspace?.path) + "/result.txt"), "amended\n")
    }

    func testFinalReviewOutOfRoundsWaitsForConfirmationOnTheNewSnapshot() async throws {
        let (f, stopped) = try await runFollowUpDuringFirstReview(rounds: 1)
        defer { try? FileManager.default.removeItem(at:f.root) }
        XCTAssertEqual(stopped.state, .needsUser, stopped.summary)
        XCTAssertEqual(stopped.attentionReason, "final_review_unconfirmed", stopped.summary)
        XCTAssertTrue(stopped.summary.hasPrefix("终稿待确认"), stopped.summary)
        let review = try XCTUnwrap(stopped.reviews?.first)
        XCTAssertEqual(stopped.reviews?.count, 1)
        XCTAssertNotEqual(review.snapshot, stopped.workspace?.snapshot)
        let confirm = try XCTUnwrap(stopped.verifications.first { $0.name == "Human · 终稿确认" })
        XCTAssertEqual(confirm.snapshot, stopped.workspace?.snapshot)
        XCTAssertTrue(confirm.reason?.contains(String(review.snapshot.prefix(12))) == true, confirm.reason ?? "")

        try await f.engine.recordHumanCheck(f.task.id, verificationID: confirm.id, reason: "Read the amended result")
        let done = try await wait(f) { $0.state == .completed || ($0.state == .needsUser && $0.verifications.contains { $0.name == "Human · 终稿确认" && $0.state == .passed }) }
        XCTAssertEqual(done.state, .completed, done.summary)
        XCTAssertTrue(done.verifications.contains { $0.name == "Human · 终稿确认" && $0.state == .passed && $0.snapshot == done.workspace?.snapshot })
        XCTAssertEqual(done.reviews?.count, 1, "No extra review beyond the configured round")
    }

    func testCheckRepairAfterAPassingFinalReviewIsReviewedAgain() async throws {
        let f = try fixture(script: passingReviewerWithFollowUp,
                            configure: { $0.verificationCommands = [["/usr/bin/grep","wanted","result.txt"]] },
                            reviewRounds: 2, workMode: .text, prepare: { $0.finalReview = HubFinalReviewRule() })
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        let ids = done.plan?.items.map(\.id) ?? []
        XCTAssertEqual(ids, ["implementation","review-1","repair-1","review-2"], "\(ids)")
        XCTAssertEqual(done.reviews?.last?.snapshot, done.workspace?.snapshot)
    }

    func testUnchangedDeliveryAfterAPassingFinalReviewCompletesDirectly() async throws {
        let f = try fixture(script: passingReviewerWithFollowUp, reviewRounds: 1, prepare: { $0.finalReview = HubFinalReviewRule() })
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) }
        XCTAssertEqual(done.state, .completed, done.summary)
        XCTAssertEqual(done.plan?.items.map(\.id), ["implementation","review-1"])
        XCTAssertEqual(done.reviews?.first?.snapshot, done.workspace?.snapshot)
        XCTAssertFalse(done.verifications.contains { $0.name == "Human · 终稿确认" })
    }

    func testRequirementChangeDuringReviewDropsTheOldVerdict() async throws {
        let f = try fixture(script: streamedVerdictThenHang, reviewRounds: 2)
        defer { try? FileManager.default.removeItem(at:f.root) }
        try await f.engine.start(f.task.id)
        try await waitForStreamedVerdict(f)
        try await f.engine.changeRequirements(f.task.id, goal: "NEW_REQUIREMENT: write result.txt", acceptance: [])
        let done = try await wait(f) { [.completed,.needsUser].contains($0.state) && $0.requirementRevision == 2 }
        XCTAssertEqual(done.state, .completed, done.summary)
        XCTAssertEqual(done.attempts.first { $0.itemID == "review-1" }?.state, .interrupted)
        XCTAssertEqual(done.reviews?.map(\.verdict), [.pass])
        XCTAssertEqual(done.reviews?.map(\.requirementRevision), [2])
        XCTAssertFalse(done.plan?.items.contains { $0.id == "revise-1" } ?? true)
        XCTAssertFalse(done.verifications.contains { $0.actor == "review" && $0.requirementRevision == 1 })
        XCTAssertEqual(try String(contentsOfFile: try XCTUnwrap(done.workspace?.path) + "/result.txt"), "new\n")
    }
}


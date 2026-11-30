import Foundation
import HubGit
import HubProcess
import HubProviders

private struct AttemptProblem: LocalizedError {
    var kind: String
    var detail: String
    var errorDescription: String? { detail }
}

/// The process runner serializes callbacks and drains both streams before returning.
private final class AttemptJournal: @unchecked Sendable {
    let store: HubStore
    let taskID: String
    let attempt: HubAttempt
    var decoder: ProviderStreamDecoder
    var inputTokens: Int?
    var outputTokens: Int?
    var context: ContextUse?
    var lastFailure: String?
    var journalError: Error?
    var lastTextAt = Date.distantPast
    var latestTextGroup: String?
    var diagnostics = 0

    init(store: HubStore, taskID: String, attempt: HubAttempt, secrets: [String]) {
        self.store = store
        self.taskID = taskID
        self.attempt = attempt
        decoder = ProviderStreamDecoder(attempt.provider, sensitiveValues: secrets)
    }

    func consume(_ events: [ProviderEvent]) {
        for event in events {
            var detail = event.text
            switch event.kind {
            case .usage:
                inputTokens = event.inputTokens
                outputTokens = event.outputTokens
                detail = "Token 用量：输入 \(inputTokens.map(String.init) ?? "?")，输出 \(outputTokens.map(String.init) ?? "?")"
            case .context:
                guard let held = event.contextTokens else { continue }
                context = ContextUse(usedTokens: held)
                let snapshot = context
                do {
                    try store.updateTask(taskID, kind: "attempt.metadata") { task in
                        guard let ix = task.attempts.firstIndex(where: { $0.id == attempt.id }) else { return }
                        task.attempts[ix].context = snapshot
                    }
                } catch { journalError = error }
                continue
            case .failure: lastFailure = detail
            case .text:
                // Snapshots replace one another. Preserve the authoritative final answer separately.
                let key = Data((event.itemID ?? "message").utf8.prefix(128)).base64EncodedString()
                let group = "text/" + attempt.id + "/" + key
                let firstInGroup = latestTextGroup != group
                latestTextGroup = group
                guard firstInGroup || Date().timeIntervalSince(lastTextAt) >= 0.2 else { continue }
                lastTextAt = Date()
                detail = String(detail.suffix(5000))
            case .diagnostic:
                diagnostics += 1
                if diagnostics > 100, diagnostics % 50 != 0 { continue }
            default: break
            }
            var eventID = UUID().uuidString
            if event.kind == .text, let group = latestTextGroup { eventID = group + "/" + eventID }
            if event.kind == .permission { lastFailure = detail }
            if event.kind == .session || event.kind == .usage {
                do {
                    try store.updateTask(taskID, kind: "attempt.metadata") { task in
                        guard let ix = task.attempts.firstIndex(where: { $0.id == attempt.id }) else { return }
                        if event.kind == .session {
                            task.attempts[ix].providerSessionID = event.text
                            if !(task.receipts ?? []).contains(where: { $0.kind == .ack && $0.attemptID == attempt.id }) {
                                let a = task.attempts[ix]
                                task.addReceipt(HubReceipt(kind: .ack, sender: "\(HubPresentation.roleTitle(a.role)) · \(a.provider.displayName)",
                                                           receiver: "Hub", stepID: a.itemID,
                                                           correlationID: "\(task.id)/\(a.itemID)/r\(a.requirementRevision)", attemptID: a.id,
                                                           reason: "CLI 已开始会话 \(event.text.prefix(12))"))
                            }
                        }
                        if event.kind == .usage {
                            task.attempts[ix].inputTokens = inputTokens
                            task.attempts[ix].outputTokens = outputTokens
                            task.attempts[ix].usageObservedAt = Date()
                            task.attempts[ix].usageSource = "CLI"
                        }
                    }
                } catch { journalError = error }
            }
            do { try store.appendEvent(taskID: taskID, kind: "provider." + event.kind.rawValue, detail: detail, attemptID: attempt.id, eventID: eventID, providerEventType: event.rawType) }
            catch { journalError = error }
        }
    }

    func feed(_ stream: ProcessStream, _ bytes: Data) { consume(decoder.feed(bytes, stderr: stream == .stderr)) }
    func finish(_ code: Int32) { consume(decoder.finish(exitCode: code)) }
}

extension HubEngine {
    func runAttempt(_ t: HubTask, item: WorkItem, attempt: HubAttempt, work: GitWorkspace, connection: EngineConnection,
                    routes: [String:ProviderID], prompt: String, messages: [HubMessage]) async throws {
        let id = attempt.id
        var journal: AttemptJournal?
        var problem: AttemptProblem?
        var plan: PlanRevision?
        var verdict: ReviewRules.Parsed?
        let store = self.store
        do {
            try Task.checkCancellation()
            guard try same(t) else { throw CancellationError() }
            let adapter: ProviderAdapter
            if fixtures != nil {
                adapter = ProviderAdapter(attempt.provider, stateDirectory: root.appendingPathComponent("fixture-provider-state"), antigravitySettings: Data("{}".utf8), deepSeekKey: { "fixture-only" })
            } else {
                adapter = ProviderAdapter(attempt.provider, stateDirectory: store.directory.appendingPathComponent("Providers", isDirectory: true))
            }
            let cmd = try adapter.command(executable: connection.url, workspace: work.path, prompt: prompt, model: attempt.model, readOnly: item.writeScope.isEmpty,
                                          effort: adapter.id == .codex ? attempt.effort : nil)
            let sink = AttemptJournal(store: store, taskID: t.id, attempt: attempt, secrets: [cmd.environment["DEEPSEEK_API_KEY"]].compactMap { $0 })
            journal = sink
            let timeout = max(1, Double(t.runtimeConfig?.maxSeconds ?? 3600) - Self.elapsed(t))
            let request = ProcessRequest(executable: cmd.executable, arguments: cmd.arguments, workingDirectory: cmd.workingDirectory,
                                         environment: cmd.environment, stdin: cmd.stdin, timeout: timeout, inactivityWarningAfter: 90)
            let result = try await ProcessRunner.run(request, onStart: { identity in
                try store.updateTask(t.id, kind: "attempt.started", detail: "\(HubPresentation.roleTitle(attempt.role)) · PID \(identity.pid)") { task in
                    guard task.state == .running, task.generation == t.generation, task.requirementRevision == t.requirementRevision,
                          task.planRevision == t.planRevision, let ix = task.attempts.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
                    task.attempts[ix].state = .running
                    task.attempts[ix].pid = identity.pid
                    task.attempts[ix].processGroup = identity.processGroup
                    task.attempts[ix].executable = identity.executablePath
                    task.attempts[ix].processStartedAt = Date(timeIntervalSince1970: Double(identity.startSeconds) + Double(identity.startMicroseconds) / 1_000_000)
                    task.attempts[ix].processIdentity = try JSONEncoder().encode(identity)
                }
                for m in messages { try store.setDelivery(messageID: m.id, to: .delivered) }
            }, onInactivity: { seconds in
                try? store.appendEvent(taskID: t.id, kind: "process.quiet", detail: "进程仍在运行，已连续 \(Int(seconds)) 秒没有输出。", attemptID: id)
            }, onOutput: { sink.feed($0, $1) })
            sink.finish(result.exitCode ?? -1)
            if let error = sink.journalError { throw error }
            if result.cancelled || Task.isCancelled { throw CancellationError() }
            if result.timedOut { throw AttemptProblem(kind: "time_budget", detail: "本次执行已用完任务的剩余时间。") }
            if result.outputDrainIncomplete { throw AttemptProblem(kind: "process_incomplete", detail: "子进程仍占用输出通道，本次输出可能不完整。请检查执行记录。") }
            // A read-only reviewer may try a refused tool and still deliver a full verdict. Keep the verdict.
            let reviewRound = item.id.hasPrefix("review-") ? Int(item.id.dropFirst("review-".count)) ?? 1 : nil
            if !sink.decoder.succeeded, let reviewRound, item.writeScope.isEmpty, sink.decoder.failure == .permission,
               sink.decoder.answered, result.exitCode == 0,
               let parsed = try? ReviewRules.decode(sink.decoder.finalText, round: reviewRound) {
                verdict = parsed
                try? store.appendEvent(taskID: t.id, kind: "review.tool_denied",
                                       detail: "审查者的部分工具调用被拒绝（只读审查），已采用其完整结论。\n" + (sink.lastFailure ?? ""), attemptID: id)
            } else if !sink.decoder.succeeded {
                // Antigravity ends the whole turn on one refused tool call. When every refused path is this
                // workspace's path with part of the prefix mistyped, the author meant a file here: continue it.
                if attempt.provider == .antigravity, sink.decoder.failure == .permission,
                   let slips = Self.mistypedWorkspacePaths(sink.decoder.deniedPaths, workspace: work.path) {
                    throw AttemptProblem(kind: "path_mistyped", detail: Self.pathSlipDetail(slips))
                }
                throw AttemptProblem(kind: sink.decoder.failure?.rawValue ?? "execution", detail: sink.lastFailure ?? "CLI 已退出，但未返回成功结束事件。")
            }
            if item.id == "@plan" {
                do {
                    plan = try t.preset.map { try PresetRules.decode(sink.decoder.finalText, task: t, preset: $0, routes: routes) }
                        ?? PlanRules.decode(sink.decoder.finalText, task: t, routes: routes)
                }
                catch { throw AttemptProblem(kind: "invalid_plan", detail: error.localizedDescription) }
            }
            if item.id.hasPrefix("review-") {
                let round = Int(item.id.dropFirst("review-".count)) ?? 1
                do { verdict = try ReviewRules.decode(sink.decoder.finalText, round: round) }
                catch { throw AttemptProblem(kind: "review_protocol", detail: error.localizedDescription) }
            }
        } catch is CancellationError {
            problem = AttemptProblem(kind: "interrupted", detail: "执行已中断。可以在新会话中从保存的检查点继续。")
        } catch let failure as AttemptProblem { problem = failure }
        catch { problem = AttemptProblem(kind: "execution", detail: error.localizedDescription) }

        var paths: [String] = []
        var ref = attempt.workspace
        do {
            let git = try service()
            _ = try git.checkpoint(work, message: "Agent Hub · " + item.title)
            ref = try reference(work)
            paths = try git.changedPaths(of: work, expectedHead: ref?.snapshot)
            // A checkpoint brought forward from a prior attempt is held to the same work order.
            let previous = t.attempts.filter { $0.itemID == item.id && $0.requirementRevision == t.requirementRevision && $0.planRevision == t.planRevision }
            let allPaths = Set(paths + previous.flatMap(\.changedPaths))
            let outside = allPaths.filter { p in !item.writeScope.contains(where: { PlanRules.covers($0, p) }) }
            if !outside.isEmpty { throw AttemptProblem(kind: "write_scope", detail: "以下更改超出了分配的写入范围：" + outside.sorted().joined(separator: ", ")) }
        } catch {
            problem = AttemptProblem(kind: (error as? AttemptProblem)?.kind ?? "checkpoint", detail: error.localizedDescription)
        }

        let answer = String((journal?.decoder.finalText ?? "").prefix(64000))
        let failure = problem
        // Codex keeps context size and account rate limits in its own session log, not in the exec stream.
        let sessionLog = attempt.provider == .codex && fixtures == nil
            ? journal?.decoder.sessionID.flatMap { CodexSessionLog.snapshot(threadID: $0) } : nil
        // Antigravity answers a read-only usage query; reading it after each attempt shows what the attempt spent.
        let agyQuota = attempt.provider == .antigravity && fixtures == nil && journal != nil
            ? await AntigravityUsage.read(executable: connection.url) : nil
        let fresh = try store.updateTask(t.id, kind: "attempt.finished", detail: failure?.detail ?? "已记录本轮执行结果和检查点。") { current in
            guard let ix = current.attempts.firstIndex(where: { $0.id == id }) else { throw EngineError("找不到本次尝试的记录。") }
            let valid = current.generation == t.generation && current.requirementRevision == t.requirementRevision && current.planRevision == t.planRevision
            let cancelled = current.state == .cancelled
            let interrupt = !valid || cancelled || current.state == .pausing || failure?.kind == "interrupted"
            // Simultaneous siblings can finish while another asks for input. Retain valid independent deliveries.
            current.attempts[ix].state = cancelled ? .cancelled : (interrupt ? .interrupted : (failure == nil ? .succeeded : .failed))
            current.attempts[ix].endedAt = Date()
            current.attempts[ix].workspace = ref
            current.attempts[ix].changedPaths = paths
            current.attempts[ix].summary = answer.isEmpty ? nil : answer
            current.attempts[ix].failureKind = interrupt ? "interrupted" : failure?.kind
            current.attempts[ix].failure = failure?.detail ?? (interrupt ? "本次执行已被后续操作取代，检查点已保留。" : nil)
            current.attempts[ix].providerSessionID = journal?.decoder.sessionID
            current.attempts[ix].inputTokens = journal?.inputTokens
            current.attempts[ix].outputTokens = journal?.outputTokens
            if journal?.inputTokens != nil || journal?.outputTokens != nil {
                current.attempts[ix].usageSource = "CLI 报告的 Token 用量"
                current.attempts[ix].usageObservedAt = Date()
            }
            if let context = sessionLog?.context ?? journal?.context { current.attempts[ix].context = context }
            if let quota = sessionLog?.quota ?? agyQuota { current.attempts[ix].quota = quota }
            let finished = current.attempts[ix]
            let party = "\(HubPresentation.roleTitle(finished.role)) · \(finished.provider.displayName)"
            let correlation = "\(current.id)/\(finished.itemID)/r\(finished.requirementRevision)"
            if finished.state == .succeeded {
                current.addReceipt(HubReceipt(kind: .done, sender: party, receiver: "Hub", stepID: finished.itemID, correlationID: correlation,
                                              attemptID: finished.id, reason: finished.changedPaths.isEmpty ? "已交付，无文件改动" : "已交付 \(finished.changedPaths.count) 个文件"))
            } else if let reason = Self.nackReason(kind: finished.failureKind, detail: finished.failure) {
                current.addReceipt(HubReceipt(kind: .nack, sender: party, receiver: "Hub", stepID: finished.itemID, correlationID: correlation,
                                              attemptID: finished.id, reason: reason))
            }
            guard valid, !cancelled else { return }
            if let wi = current.plan?.items.firstIndex(where: { $0.id == item.id }) {
                current.plan?.items[wi].state = (failure == nil && !interrupt) ? .delivered : .pending
                current.plan?.items[wi].workspace = ref
            }
            if let plan, !interrupt && failure == nil { current.plan = plan; current.phase = .implementing }
            if let verdict, !interrupt && failure == nil, let (review, check) = Self.record(verdict, task: current, item: item, attempt: current.attempts[ix]) {
                current.reviews = (current.reviews ?? []) + [review]
                current.verifications.append(check)
            }
        }
        if !answer.isEmpty {
            var message = HubMessage(taskID: t.id, sender: item.role, recipient: "user", text: answer, requirementRevision: t.requirementRevision)
            message.attemptID = attempt.id
            message.finalStreamGroup = journal?.latestTextGroup
            message.itemID = item.id
            message.sessionID = journal?.decoder.sessionID
            message.delivery = .processed
            try store.saveMessage(message)
        }
        guard fresh.generation == t.generation && fresh.requirementRevision == t.requirementRevision &&
                fresh.planRevision == t.planRevision && fresh.state == .running && !Task.isCancelled else { return }
        if let problem {
            try handleFailure(fresh, item: item, attemptID: id, failureKind: problem.kind, detail: problem.detail)
        } else {
            for m in messages { try store.setDelivery(messageID: m.id, to: .processed) }
        }
    }

    func handleFailure(_ t: HubTask, item: WorkItem, attemptID: String, failureKind: String, detail: String) throws {
        let cfg = t.runtimeConfig ?? .balanced
        let global = HubConfiguration.balanced.overriding(with: try store.globalConfiguration())
        let retryable = ["network","quota","invalid_plan"].contains(failureKind)
        // An unreadable review verdict is retried once with the parse error, outside the retry budget.
        let protocolRetry = failureKind == "review_protocol" &&
            t.attempts.filter { $0.itemID == item.id && $0.failureKind == "review_protocol" && $0.requirementRevision == t.requirementRevision }.count <= 1
        // A mistyped workspace path is the author's slip, not a setting the user can fix: continue from the
        // checkpoint, at most twice per work item, outside the retry budget.
        let pathRetry = failureKind == "path_mistyped" &&
            t.attempts.filter { $0.itemID == item.id && $0.failureKind == "path_mistyped" && $0.requirementRevision == t.requirementRevision }.count <= Self.pathSlipContinuations
        if pathRetry {
            try store.updateTask(t.id, kind: "retry.scheduled", detail: "\(detail)\n将保留已完成的修改，带上正确路径让作者继续。") { task in
                guard let ix = task.attempts.firstIndex(where: { $0.id == attemptID }) else { return }
                task.attempts[ix].retryAfter = Date()
            }
        } else if protocolRetry {
            try store.updateTask(t.id, kind: "retry.scheduled", detail: "\(detail)\n将带上错误说明重新审查一次。") { task in
                guard let ix = task.attempts.firstIndex(where: { $0.id == attemptID }) else { return }
                task.attempts[ix].retryAfter = Date()
            }
        } else if retryable && t.retryCount < min(cfg.maxRetries ?? 2, global.maxRetries ?? 2) {
            let delay = failureKind == "invalid_plan" ? 0 : min(60, pow(2.0,Double(t.retryCount+1)))
            let when = Date().addingTimeInterval(delay)
            try store.updateTask(t.id, kind: "retry.scheduled", detail: "\(detail)\n将在 \(Int(delay)) 秒后重试。") { task in
                guard let ix = task.attempts.firstIndex(where: { $0.id == attemptID }) else { return }
                task.attempts[ix].retryAfter = when
                task.retryCount += 1
            }
        } else if ["network","quota"].contains(failureKind), !(cfg.allowedFallbacks ?? []).isEmpty {
            try store.updateTask(t.id, kind: "handoff.requested", detail: detail) { task in
                guard let ix = task.attempts.firstIndex(where: { $0.id == attemptID }) else { return }
                task.attempts[ix].failureKind = "switch"
                task.handoffs.append(Self.handoff(task, from: task.attempts[ix], next: "使用已授权的备用连接继续“\(item.title)”。"))
            }
        } else {
            try attention(t.id, code: failureKind, detail: "\(item.title)：\(detail)\n本次尝试的工作树已保留。请查看执行记录，处理问题后继续。连接有误时可修复连接或重新分配角色。")
        }
    }

    func integrate(_ t: HubTask, item: WorkItem, work: GitWorkspace) throws {
        guard try same(t), let attempt = t.attempts.last(where: {
            $0.itemID == item.id && $0.state == .succeeded && $0.requirementRevision == t.requirementRevision &&
                $0.planRevision == t.planRevision && ($0.generation == t.generation || $0.revalidatedGeneration == t.generation)
        }), let expected = attempt.workspace?.snapshot, let taskHead = t.workspace?.snapshot else {
            throw EngineError("保存的交付结果与当前计划、执行轮次或工作区不符。")
        }
        let git = try service()
        let worker = try attemptWorkspace(attempt, task: t)
        guard worker.baseline == attempt.workspace?.baseCommit, work.id.uuidString == t.workspace?.id else { throw EngineError("工作区的基线或身份已变化。") }
        try store.updateTask(t.id, kind: "integration.started", detail: "\(item.id) · \(expected) → \(taskHead)") { $0.phase = .integrating }
        if try git.head(of: work) != taskHead,
           try git.hasIntegrated(attempt: worker, into: work, expectedAttemptHead: expected, previousTaskHead: taskHead) {
            try markIntegrated(t, item: item, attempt: attempt, work: work, head: git.head(of: work))
            return
        }
        let result = try git.integrate(attempt: worker, into: work, expectedAttemptHead: expected, expectedTaskHead: taskHead)
        switch result {
        case .conflict(let paths):
            try attention(t.id, code: "merge_conflict", detail: "请在任务工作树中解决合并冲突并暂存更改，然后继续。冲突文件：" + paths.joined(separator: ", "))
        case .integrated(let head): try markIntegrated(t, item: item, attempt: attempt, work: work, head: head)
        }
    }

    func markIntegrated(_ t: HubTask, item: WorkItem, attempt: HubAttempt, work: GitWorkspace, head: String) throws {
        let git = try service()
        let paths = try git.changedPaths(of: work, expectedHead: head)
        let patchDir = root.appendingPathComponent("results/" + work.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: patchDir, withIntermediateDirectories: true)
        let patch = patchDir.appendingPathComponent(head + ".patch")
        if !FileManager.default.fileExists(atPath: patch.path) { try git.exportPatch(of: work, to: patch, expectedHead: head) }
        var artifact = HubArtifact(kind: "patch", title: "整合差异 · \(paths.count) 个文件", path: patch.path)
        artifact.snapshot = head
        try store.updateTask(t.id, kind: "integration.finished", detail: paths.joined(separator: "\n")) { task in
            guard task.generation == t.generation && task.requirementRevision == t.requirementRevision && task.planRevision == t.planRevision,
                  task.state == .running, let i = task.plan?.items.firstIndex(where: { $0.id == item.id }),
                  let a = task.attempts.firstIndex(where: { $0.id == attempt.id }) else { throw CancellationError() }
            task.plan?.items[i].state = .integrated
            task.attempts[a].integratedCommit = head
            task.workspace?.snapshot = head
            if !task.artifacts.contains(where: { $0.kind == "patch" && $0.snapshot == head }) { task.artifacts.append(artifact) }
            task.handoffs.append(Self.handoff(task, from: task.attempts[a], next: "执行后续依赖项，或验证已整合的结果。"))
        }
    }
}

extension HubEngine {
    static let pathSlipContinuations = 2

    /// For each refused path: the workspace-relative file it most likely meant. Nil unless every refused path
    /// lies outside the workspace yet names this worktree's own folder, with a plain relative tail after it.
    static func mistypedWorkspacePaths(_ denied: [String], workspace: URL) -> [(denied: String, intended: String)]? {
        guard !denied.isEmpty else { return nil }
        let root = workspace.standardizedFileURL.path
        var roots = [root]
        if root.hasPrefix("/private/var/") { roots.append(String(root.dropFirst("/private".count))) }
        if root.hasPrefix("/var/") { roots.append("/private" + root) }
        let folder = workspace.lastPathComponent
        var slips: [(denied: String, intended: String)] = []
        for path in denied {
            let parts = path.split(separator: "/").map(String.init)
            guard !parts.contains(".."), !parts.contains("."),
                  !roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }),
                  let index = parts.lastIndex(of: folder), index < parts.count - 1 else { return nil }
            slips.append((path, parts[(index + 1)...].joined(separator: "/")))
        }
        return slips
    }

    static func pathSlipDetail(_ slips: [(denied: String, intended: String)]) -> String {
        let named = slips.map { "\($0.denied)（应为工作区内的 \($0.intended)）" }
        return "Antigravity 拒绝了工作区以外的路径，这一轮随之结束：" + named.joined(separator: "；")
            + "。路径的其余部分与工作区一致，是作者抄错了工作区路径，权限设置没有问题。"
    }

    /// Added to the next work order after a path slip, with this attempt's own workspace path.
    static func pathSlipCorrection(_ previous: HubAttempt?, work: GitWorkspace) -> String {
        guard previous?.failureKind == "path_mistyped" else { return "" }
        // Give the spelling the author's tools report (/private/var on macOS), not Foundation's /var.
        let path = realpath(work.path.path, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) } ?? work.path.path
        return """

        Your previous turn on this assignment ended because a tool call named a path outside the workspace (see Last failure): part of the workspace path was mistyped. The edits made before that are kept in this workspace. Re-read the files you already changed, then finish the remaining work. The workspace is now \(path); copy that prefix exactly for every absolute path, or use paths relative to it.
        """
    }
}

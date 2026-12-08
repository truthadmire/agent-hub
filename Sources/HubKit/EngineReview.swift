import Foundation
import HubGit
import HubProviders

/// The review gate: once every work item is integrated, a read-only reviewer judges the
/// integrated snapshot. A `revise` verdict schedules a targeted revision by the original
/// author and another review, within a bounded number of rounds.
extension HubEngine {
    static let reviewRoundCap = 4

    static func reviewLimit(_ t: HubTask) -> Int { min(reviewRoundCap, max(0, t.reviewRounds ?? 0)) }

    static func currentReviews(_ t: HubTask) -> [HubReview] {
        (t.reviews ?? []).filter { $0.requirementRevision == t.requirementRevision }
    }

    /// Returns true when it changed the plan or handed the task to the user.
    func addReviewRoundIfNeeded(_ t: HubTask, routes: [String:ProviderID]) throws -> Bool {
        let limit = Self.reviewLimit(t)
        guard limit > 0, let snapshot = t.workspace?.snapshot, let plan = t.plan, !plan.items.isEmpty else { return false }
        let reviews = Self.currentReviews(t)
        if let latest = reviews.last, latest.snapshot == snapshot {
            switch latest.outcome {
            case .escalated: return false
            case .revising:
                // The revision was integrated without changing anything the reviewer saw.
                try escalate(t, review: latest, code: "review_no_progress",
                             detail: "第 \(latest.round) 轮审查后的修改没有产生改动。未结问题：\n" + Self.issueList(latest.openMust))
                return true
            case nil: return try decide(t, review: latest, previous: reviews.dropLast().last, limit: limit, routes: routes)
            }
        }
        // A task that requires a final review re-checks every changed delivery; the shortcuts below are the
        // earlier behaviour for tasks without that rule.
        let binding = t.finalReview?.required == true
        if !binding {
            // A passed review stays valid across command-check repairs; those are judged by the checks.
            // Other later edits, such as a user follow-up, are reviewed again while rounds remain.
            if let latest = reviews.last, latest.effective == .pass, Self.onlyRepairsSince(t, itemID: latest.itemID) { return false }
            // The reviewer finalized the text itself; re-reviewing its own edit would be self-review.
            if t.reviewerRevises == true, let latest = reviews.last, latest.outcome == .revising,
               t.plan?.items.contains(where: { $0.id == "revise-\(latest.round)" && $0.state == .integrated }) == true,
               Self.onlyRepairsSince(t, itemID: "revise-\(latest.round)") { return false }
        } else if let latest = reviews.last, latest.outcome == .escalated {
            // The user already has this verdict; completion asks them to confirm the final version.
            return false
        }
        guard reviews.count < limit else { return false }
        let round = reviews.count + 1
        let id = "review-\(round)"
        guard !plan.items.contains(where: { $0.id == id }) else { throw EngineError("第 \(round) 轮审查已安排，但没有找到它的结论记录。") }
        let authors = Self.authorProviders(t)
        let config = t.runtimeConfig ?? .balanced
        guard let choice = Self.nextReviewer(t, routes: routes) else {
            if binding, t.finalReview?.independent == true { return false }
            throw EngineError("没有可以执行审查的连接。")
        }
        let reviewer = choice.provider
        var item = WorkItem(id: id, title: round == 1 ? "审查成果" : "第 \(round) 轮复审", role: "review", provider: reviewer)
        item.model = choice.model
        // A preset's reviewer effort applies when the review runs on the preset's reviewer connection.
        if let agent = t.preset?.reviewer, agent.provider == reviewer { item.effort = agent.effort }
        item.dependencies = plan.items.map(\.id)
        item.readScope = ["."]
        item.writeScope = []
        item.deliverables = ["按审查协议给出结论与问题清单。"]
        let reviewModel = choice.model.map { $0.isEmpty ? nil : $0 } ?? config.models["review"]
        let differentModel = reviewModel.map { !Self.authorModels(t).contains($0) } ?? false
        let note = authors.contains(reviewer) ? (differentModel ? "（同一连接，换用 \(reviewModel ?? "")）" : "（同一连接自审）") : ""
        try store.updateTask(t.id, kind: "review.scheduled", detail: "\(item.title) · \(reviewer.displayName)\(note)") { task in
            guard task.generation == t.generation, task.planRevision == t.planRevision,
                  task.requirementRevision == t.requirementRevision else { throw CancellationError() }
            task.planRevision += 1
            task.plan?.revision = task.planRevision
            task.plan?.items.append(item)
        }
        return true
    }

    private func decide(_ t: HubTask, review: HubReview, previous: HubReview?, limit: Int, routes: [String:ProviderID]) throws -> Bool {
        switch review.effective {
        case .pass: return false
        case .blocked:
            let questions = review.questions.isEmpty ? review.summary : review.questions.map { "• " + $0 }.joined(separator: "\n")
            try escalate(t, review: review, code: "review_blocked", detail: "审查者需要你补充信息才能判断：\n" + questions)
            return true
        case .revise:
            if let previous, !previous.fingerprint.isEmpty, previous.fingerprint == review.fingerprint {
                try escalate(t, review: review, code: "review_no_progress",
                             detail: "第 \(review.round) 轮审查提出的必改问题与上一轮相同。未结问题：\n" + Self.issueList(review.openMust))
                return true
            }
            // A reviewer who finalizes needs no further round, so the last round may still end in its edit.
            if review.round >= limit && t.reviewerRevises != true {
                try escalate(t, review: review, code: "review_budget",
                             detail: "已完成 \(review.round) 轮审查，仍有 \(review.openMust.count) 个必改问题：\n" + Self.issueList(review.openMust))
                return true
            }
            guard let author = Self.author(t, for: review) else { throw EngineError("找不到可以按审查意见修改的原作者。") }
            // Either the author revises, or the reviewer finalizes the text on its own connection and model.
            let finalizes = t.reviewerRevises == true
            let role = finalizes ? "review" : author.role
            let provider = finalizes ? review.reviewerProvider : (routes[author.role] ?? author.provider)
            var item = WorkItem(id: "revise-\(review.round)",
                                title: finalizes ? "审查者按第 \(review.round) 轮意见改定" : "按第 \(review.round) 轮审查意见修改",
                                role: role, provider: provider)
            item.dependencies = t.plan?.items.map(\.id) ?? []
            let scope = Self.revisionScope(t, review: review, author: author)
            item.readScope = scope.read
            item.writeScope = scope.write
            item.inputs = review.openMust.map(ReviewRules.describe)
            item.deliverables = ["逐条处理第 \(review.round) 轮审查的必改问题，并按问题 ID 说明处理方式。"]
            try store.updateTask(t.id, kind: "review.revision_scheduled", detail: "\(item.id) · \(review.openMust.count) 个必改问题") { task in
                guard task.generation == t.generation, task.planRevision == t.planRevision,
                      task.requirementRevision == t.requirementRevision,
                      let index = task.reviews?.firstIndex(where: { $0.id == review.id }) else { throw CancellationError() }
                task.reviews?[index].outcome = .revising
                task.planRevision += 1
                task.plan?.revision = task.planRevision
                task.plan?.items.append(item)
            }
            return true
        }
    }

    private func escalate(_ t: HubTask, review: HubReview, code: String, detail: String) throws {
        try store.updateTask(t.id, kind: "task.needs_user", detail: detail) { task in
            guard task.state == .running, let index = task.reviews?.firstIndex(where: { $0.id == review.id }) else { return }
            task.reviews?[index].outcome = .escalated
            Self.transition(&task, to: .needsUser)
            task.attentionReason = code
            task.summary = detail
        }
    }

    static func issueList(_ issues: [HubReviewIssue]) -> String {
        issues.prefix(12).map { "• " + ($0.path.map { $0 + "：" } ?? "") + $0.problem }.joined(separator: "\n")
    }

    /// Items that wrote the reviewed content, excluding the review gate itself.
    static func authorItems(_ t: HubTask) -> [WorkItem] {
        (t.plan?.items ?? []).filter { !$0.id.hasPrefix("review-") && !$0.writeScope.isEmpty && $0.state == .integrated }
    }

    static func authorProviders(_ t: HubTask) -> Set<ProviderID> {
        let ids = Set(authorItems(t).map(\.id))
        let used = t.attempts.filter { ids.contains($0.itemID) && $0.integratedCommit != nil }.map(\.provider)
        return Set(used.isEmpty ? authorItems(t).map(\.provider) : used)
    }

    static func authorModels(_ t: HubTask) -> Set<String> {
        let ids = Set(authorItems(t).map(\.id))
        return Set(t.attempts.filter { ids.contains($0.itemID) && $0.integratedCommit != nil }.compactMap(\.model))
    }

    /// The configured reviewer, unless it would review its own work: then another connection if there is one.
    /// A different model on the author's connection, set on purpose for the review role, is already a cross check.
    static func reviewer(routes: [String:ProviderID], authors: Set<ProviderID>, cross: Bool,
                         reviewModel: String? = nil, authorModels: Set<String> = []) -> ProviderID? {
        guard let preferred = routes["review"] ?? routes["lead"] ?? routes.values.sorted(by: { $0.rawValue < $1.rawValue }).first else { return nil }
        guard cross, authors.contains(preferred) else { return preferred }
        if routes["review"] == preferred, let reviewModel, !authorModels.contains(reviewModel) { return preferred }
        let others = Set(routes.values).subtracting(authors).sorted { $0.rawValue < $1.rawValue }
        return others.first ?? preferred
    }

    /// The author whose write scope covers most of the must-fix paths; the latest author otherwise.
    static func author(_ t: HubTask, for review: HubReview) -> WorkItem? {
        let candidates = authorItems(t)
        let paths = review.openMust.compactMap(\.path)
        let scored = candidates.enumerated().map { offset, item in
            (item, paths.filter { path in item.writeScope.contains { PlanRules.covers($0, path) } }.count, offset)
        }
        return scored.max { ($0.1, $0.2) < ($1.1, $1.2) }?.0
    }

    /// The connection and model that wrote what the next review will see: every integrated writer since the
    /// latest review (all writers before the first one). A model of nil means the CLI default.
    static func changeAuthors(_ t: HubTask) -> [(provider: ProviderID, model: String?)] {
        let items = t.plan?.items ?? []
        let start = currentReviews(t).last.flatMap { review in items.firstIndex { $0.id == review.itemID } }.map { $0 + 1 } ?? 0
        let ids = Set(items[min(start, items.count)...].filter { !$0.id.hasPrefix("review-") && !$0.writeScope.isEmpty }.map(\.id))
        var result: [(provider: ProviderID, model: String?)] = []
        for attempt in t.attempts where ids.contains(attempt.itemID) && attempt.integratedCommit != nil
            && attempt.requirementRevision == t.requirementRevision {
            if !result.contains(where: { $0.provider == attempt.provider && $0.model == attempt.model }) {
                result.append((attempt.provider, attempt.model))
            }
        }
        return result
    }

    /// The reviewer for the next round. A required independent final review must not share both connection and
    /// model with any author of the change it reviews; nil then means no such reviewer is available.
    /// Otherwise the configured reviewer is used, moved to another connection when it would review its own work.
    /// `model` is set only when the choice leaves the configured review connection ("" = that CLI's default).
    static func nextReviewer(_ t: HubTask, routes: [String:ProviderID]) -> (provider: ProviderID, model: String?)? {
        let config = t.runtimeConfig ?? .balanced
        let authors = authorProviders(t)
        guard let preferred = reviewer(routes: routes, authors: authors, cross: t.crossReview ?? true,
                                       reviewModel: config.models["review"], authorModels: authorModels(t)) else { return nil }
        let configured = routes["review"] ?? routes["lead"]
        let modelFor: (ProviderID) -> String? = { provider in
            provider == configured ? config.models["review"] : (config.models[provider.rawValue] ?? "")
        }
        let override: (ProviderID) -> String? = { provider in provider == configured ? nil : (config.models[provider.rawValue] ?? "") }
        guard t.finalReview?.required == true, t.finalReview?.independent == true else { return (preferred, override(preferred)) }
        let writers = changeAuthors(t)
        func independent(_ provider: ProviderID) -> Bool {
            let model = modelFor(provider).flatMap { $0.isEmpty ? nil : $0 }
            return !writers.contains { $0.provider == provider && ($0.model == model || $0.model == nil || model == nil) }
        }
        if independent(preferred) { return (preferred, override(preferred)) }
        let others = Set(routes.values).sorted { $0.rawValue < $1.rawValue }
        guard let other = others.first(where: independent) else { return nil }
        return (other, override(other))
    }

    /// True when a passing review covers exactly this snapshot of the current requirement.
    static func reviewBound(_ t: HubTask, snapshot: String) -> Bool {
        currentReviews(t).contains { $0.snapshot == snapshot && $0.effective == .pass }
    }

    /// The revision is assigned every open must-fix issue, so it may write wherever one of them lies within an
    /// author's scope, even when the issues span several authors. Issues without a path, or outside every
    /// author's scope, fall back to the union of the authors' scopes.
    static func revisionScope(_ t: HubTask, review: HubReview, author: WorkItem) -> (read: [String], write: [String]) {
        let authors = authorItems(t)
        var write = Set<String>(), owners = [WorkItem](), broad = false
        for issue in review.openMust {
            guard let path = issue.path,
                  let owner = authors.first(where: { $0.writeScope.contains { PlanRules.covers($0, path) } }) else { broad = true; continue }
            write.insert(path)
            if !owners.contains(where: { $0.id == owner.id }) { owners.append(owner) }
        }
        if broad || write.isEmpty {
            owners = authors.isEmpty ? [author] : authors
            write.formUnion(owners.flatMap(\.writeScope))
        }
        if owners.isEmpty { owners = [author] }
        let read = Set(owners.flatMap(\.readScope))
        return (read.isEmpty ? ["."] : read.sorted(), write.sorted())
    }

    /// True when every item added after `itemID` is a command-check repair. Those are judged by the checks;
    /// any other later edit, such as a user follow-up, changes the reviewed work and needs another review.
    static func onlyRepairsSince(_ t: HubTask, itemID: String) -> Bool {
        guard let items = t.plan?.items, let index = items.firstIndex(where: { $0.id == itemID }) else { return false }
        return items[(index + 1)...].allSatisfy { $0.id.hasPrefix("repair-") }
    }

    /// Code with command checks runs them before the review: a reviewer should not spend tokens on what a test already catches.
    func reviewFollowsChecks(_ t: HubTask) -> Bool {
        guard Self.reviewLimit(t) > 0 else { return false }
        let commands = t.runtimeConfig?.verificationCommands?.isEmpty == false
            || t.verifications.contains { $0.name.hasPrefix("Baseline · ") && !$0.command.isEmpty }
        return commands && workMode(t, changed: Array(Set(t.attempts.flatMap(\.changedPaths)))) == .code
    }

    /// True while the current snapshot has no passing set of command checks yet.
    func reviewWaitsForChecks(_ t: HubTask) -> Bool {
        guard reviewFollowsChecks(t), let snapshot = t.workspace?.snapshot else { return false }
        // A verdict already given on this version is acted on, e.g. after an escalation on failing checks.
        if let latest = Self.currentReviews(t).last, latest.snapshot == snapshot, latest.outcome == nil { return false }
        let checks = Self.commandChecks(t, snapshot: snapshot)
        return checks.isEmpty || checks.contains { $0.required && !Self.satisfied($0) }
    }

    static func commandChecks(_ t: HubTask, snapshot: String) -> [HubVerification] {
        currentChecks(t, snapshot: snapshot).values
            .filter { !$0.command.isEmpty && !$0.name.hasPrefix("Human · ") && !$0.name.hasPrefix("Review · ") }
            .sorted { $0.name < $1.name }
    }

    func workMode(_ t: HubTask, changed: [String]) -> HubWorkMode {
        let setting = (try? store.project(t.projectID).workMode) ?? nil
        return (setting ?? .auto).resolved(changedFiles: changed)
    }

    /// Read-only reviewers cannot run git, so the hub computes the change and puts it in the work order:
    /// the whole change for the first round, only what changed since the last review afterwards.
    func reviewPrompt(_ t: HubTask, item: WorkItem, correction: String?) throws -> String {
        let round = Int(item.id.dropFirst("review-".count)) ?? 1
        guard let snapshot = t.workspace?.snapshot else { throw EngineError("审查前没有可审查的整合快照。") }
        let task = try workspace(t)
        let previous = Self.currentReviews(t).last
        let base = previous?.snapshot ?? task.baseline
        let patch = String(decoding: try service().diff(of: task, from: base, to: snapshot), as: UTF8.self)
        let changed = FileDiffNames.paths(in: patch)
        // The first review may be cheaper as plain text: read the changed text files at the reviewed snapshot.
        var current: [(path: String, text: String)]?
        if previous == nil, try service().head(of: task) == snapshot, changed.count <= 20 {
            current = []
            for path in changed {
                let url = task.path.appendingPathComponent(path)
                guard let data = try? Data(contentsOf: url), data.count <= 400_000,
                      let text = String(data: data, encoding: .utf8) else { current = nil; break }
                current?.append((path, text))
            }
        }
        let evidence = ReviewRules.Evidence.choose(diff: patch, current: current)
        let root = task.path
        let sources = ReviewRules.referencePaths(in: t, exists: { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) },
                                                 excluding: changed).compactMap { path -> (path: String, text: String)? in
            guard let data = try? Data(contentsOf: root.appendingPathComponent(path)), data.count <= 200_000,
                  let text = String(data: data, encoding: .utf8) else { return nil }
            return (path, text)
        }
        let commands = Self.commandChecks(t, snapshot: snapshot)
        let checks = commands.map { (name: HubPresentation.verificationTitle($0.name), passed: Self.satisfied($0)) }
        let failures = commands.filter { !Self.satisfied($0) }.map {
            (name: HubPresentation.verificationTitle($0.name), command: $0.command.joined(separator: " "),
             output: String(($0.evidence ?? $0.reason ?? "").suffix(3000)))
        }
        return ReviewRules.reviewerPrompt(task: t, item: item, round: round, mode: workMode(t, changed: changed),
                                          previous: previous, evidence: evidence, changed: changed, correction: correction,
                                          sources: sources, checks: checks, failures: failures)
    }

    /// Writing with a review gate needs no planning call: one author drafts, another connection reviews.
    func plansSingleAuthor(_ t: HubTask, work: GitWorkspace) -> Bool {
        guard Self.reviewLimit(t) > 0 else { return false }
        let setting = ((try? store.project(t.projectID))?.workMode) ?? .auto
        switch setting {
        case .text: return true
        case .code: return false
        case .auto: return HubWorkMode.detect(root: work.path) == .text
        }
    }

    func revisePrompt(_ t: HubTask, item: WorkItem) -> String? {
        let round = Int(item.id.dropFirst("revise-".count)) ?? 0
        guard let review = Self.currentReviews(t).last(where: { $0.round == round }) else { return nil }
        let changed = Array(Set(review.issues.compactMap(\.path)))
        return ReviewRules.revisePrompt(task: t, item: item, review: review, mode: workMode(t, changed: changed.isEmpty ? item.writeScope : changed))
    }

    /// Builds the durable record for a parsed verdict. Called inside the attempt's final update.
    static func record(_ parsed: ReviewRules.Parsed, task: HubTask, item: WorkItem, attempt: HubAttempt) -> (HubReview, HubVerification)? {
        guard let snapshot = task.workspace?.snapshot else { return nil }
        let round = Int(item.id.dropFirst("review-".count)) ?? 1
        let previous = currentReviews(task).last
        var review = HubReview(round: round, itemID: item.id, attemptID: attempt.id, requirementRevision: task.requirementRevision,
                               snapshot: snapshot, verdict: parsed.verdict, summary: parsed.summary,
                               fingerprint: ReviewRules.fingerprint(parsed.issues), reviewerProvider: attempt.provider)
        review.baseSnapshot = previous?.snapshot
        review.issues = parsed.issues
        review.resolved = parsed.resolved
        review.questions = parsed.questions
        review.authorProviders = authorProviders(task).sorted { $0.rawValue < $1.rawValue }
        review.reviewerModel = attempt.model
        let models = authorModels(task)
        review.authorModels = models.isEmpty ? nil : models.sorted()
        var check = HubVerification(name: HubReview.verificationName(round: round), state: review.effective == .pass ? .passed : .failed,
                                    requirementRevision: task.requirementRevision, snapshot: snapshot)
        check.actor = "review"
        check.snapshotAfter = snapshot
        check.endedAt = Date()
        let must = review.openMust.count, should = review.issues.filter { $0.severity == .should }.count
        check.reason = "\(attempt.provider.displayName) · \(review.summary)"
        check.evidence = "必改 \(must) · 建议 \(should) · 细节 \(review.issues.count - must - should)\n" + review.issues.map(ReviewRules.describe).joined(separator: "\n")
        review.verificationID = check.id
        return (review, check)
    }

    /// The user overrules one review issue. The decision is shared with later rounds without replanning.
    public func dismissReviewIssue(_ taskID: String, reviewID: String, issueID: String, reason: String) async throws {
        let note = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        try store.updateTask(taskID, kind: "review.issue_dismissed", detail: "\(issueID) · \(note)") { task in
            guard let r = task.reviews?.firstIndex(where: { $0.id == reviewID }),
                  let i = task.reviews?[r].issues.firstIndex(where: { $0.id == issueID }) else { throw EngineError("找不到这条审查意见。") }
            guard task.state != .running && task.state != .pausing else { throw EngineError("请等审查轮次停下后再驳回意见。") }
            task.reviews?[r].issues[i].dismissed = true
            task.reviews?[r].issues[i].dismissReason = note.isEmpty ? nil : note
            let problem = task.reviews?[r].issues[i].problem ?? ""
            task.decisions.append("用户驳回审查意见 \(issueID)：\(problem.prefix(200))" + (note.isEmpty ? "" : "。理由：\(note)"))
        }
    }

    public func restoreReviewIssue(_ taskID: String, reviewID: String, issueID: String) async throws {
        try store.updateTask(taskID, kind: "review.issue_restored", detail: issueID) { task in
            guard let r = task.reviews?.firstIndex(where: { $0.id == reviewID }),
                  let i = task.reviews?[r].issues.firstIndex(where: { $0.id == issueID }) else { throw EngineError("找不到这条审查意见。") }
            task.reviews?[r].issues[i].dismissed = nil
            task.reviews?[r].issues[i].dismissReason = nil
            task.decisions.removeAll { $0.hasPrefix("用户驳回审查意见 \(issueID)：") }
        }
    }
}

enum FileDiffNames {
    /// Paths named by `+++ b/` headers, and by `--- a/` for deletions.
    static func paths(in patch: String) -> [String] {
        var result: [String] = []
        var lastOld: String?
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("--- a/") { lastOld = String(line.dropFirst(6)) }
            else if line.hasPrefix("+++ b/") { result.append(String(line.dropFirst(6))); lastOld = nil }
            else if line == "+++ /dev/null", let old = lastOld { result.append(old); lastOld = nil }
        }
        return Array(NSOrderedSet(array: result)) as? [String] ?? result
    }
}

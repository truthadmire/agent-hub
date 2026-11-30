import CryptoKit
import Foundation
import HubProviders

// MARK: - Work mode

/// How a project's results are reviewed and presented. Writing is judged as documents;
/// coding as files and diffs. `auto` reads the change itself.
public enum HubWorkMode: String, Codable, CaseIterable, Sendable {
    case auto, code, text

    public static let proseExtensions: Set<String> = ["md", "markdown", "mdx", "txt", "text", "rst", "adoc", "asciidoc", "org", "tex", "fountain"]

    public static func isProse(_ path: String) -> Bool {
        proseExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// Files that travel with writing without making it code: bibliographies, LaTeX styles, figures and data tables.
    public static let writingSupportExtensions: Set<String> = ["bib", "bst", "bbl", "cls", "sty", "csv", "tsv",
                                                               "png", "jpg", "jpeg", "gif", "svg", "pdf", "eps"]

    public static func isWritingSupport(_ path: String) -> Bool {
        writingSupportExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    public func resolved(changedFiles: [String]) -> HubWorkMode {
        guard self == .auto else { return self }
        let prose = changedFiles.filter(Self.isProse)
        return !prose.isEmpty && changedFiles.allSatisfy({ Self.isProse($0) || Self.isWritingSupport($0) }) ? .text : .code
    }
}

// MARK: - Review records

public enum ReviewVerdict: String, Codable, Sendable { case pass, revise, blocked }
public enum ReviewSeverity: String, Codable, CaseIterable, Sendable { case must, should, nit }

public struct HubReviewIssue: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var severity: ReviewSeverity
    public var path: String?
    public var anchor: String?
    public var problem: String
    public var suggestion: String?
    public var resolves: String?
    /// Set when the user overrules the issue. Later rounds see the decision in their work order.
    public var dismissed: Bool?
    public var dismissReason: String?
    public init(id: String, severity: ReviewSeverity, problem: String) {
        self.id = id
        self.severity = severity
        self.problem = problem
    }
    public var isDismissed: Bool { dismissed == true }
}

/// One review gate: what was reviewed, the reviewer's structured verdict, and what the loop did with it.
public struct HubReview: Identifiable, Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        /// A revision item was scheduled for this verdict.
        case revising
        /// The loop stopped and handed the verdict to the user.
        case escalated
    }
    public var id: String = UUID().uuidString
    public var round: Int
    public var itemID: String
    public var attemptID: String
    public var requirementRevision: Int
    public var snapshot: String
    public var baseSnapshot: String?
    public var verdict: ReviewVerdict
    public var summary: String
    public var issues: [HubReviewIssue] = []
    public var resolved: [String] = []
    public var questions: [String] = []
    public var fingerprint: String
    public var reviewerProvider: ProviderID
    public var authorProviders: [ProviderID] = []
    /// Models are recorded when the run named them; nil means the CLI's default.
    public var reviewerModel: String?
    public var authorModels: [String]?
    public var outcome: Outcome?
    public var verificationID: String?
    public var createdAt = Date()

    public init(round: Int, itemID: String, attemptID: String, requirementRevision: Int, snapshot: String,
                verdict: ReviewVerdict, summary: String, fingerprint: String, reviewerProvider: ProviderID) {
        self.round = round
        self.itemID = itemID
        self.attemptID = attemptID
        self.requirementRevision = requirementRevision
        self.snapshot = snapshot
        self.verdict = verdict
        self.summary = summary
        self.fingerprint = fingerprint
        self.reviewerProvider = reviewerProvider
    }

    public var openMust: [HubReviewIssue] { issues.filter { $0.severity == .must && !$0.isDismissed } }
    /// A `revise` verdict with nothing left that must change is a pass with notes, and a
    /// `pass` that still lists must-fix issues is held to those issues.
    public var effective: ReviewVerdict {
        if verdict == .blocked { return .blocked }
        return openMust.isEmpty ? .pass : .revise
    }
    /// Same connection and same model. A stronger model on the author's connection still counts as a cross check.
    public var selfReview: Bool {
        guard authorProviders.contains(reviewerProvider) else { return false }
        guard let reviewerModel else { return true }
        return (authorModels ?? []).contains(reviewerModel)
    }
    public static func verificationName(round: Int) -> String { "Review · Round \(round)" }
}

// MARK: - Verdict protocol

public enum ReviewRules {
    public struct Parsed: Equatable, Sendable {
        public var verdict: ReviewVerdict
        public var summary: String
        public var issues: [HubReviewIssue]
        public var resolved: [String]
        public var questions: [String]
    }

    private struct Draft: Decodable {
        var verdict: String
        var summary: String?
        var issues: [Issue]?
        var resolved: [String]?
        var questions: [String]?
        struct Issue: Decodable {
            var id: String?
            var severity: String?
            var path: String?
            var anchor: String?
            var problem: String?
            var suggestion: String?
            var resolves: String?
        }
    }

    /// Reads the last JSON object in a reviewer's final answer. Prose before it is ignored;
    /// an answer without a well-formed verdict is never treated as a pass.
    public static func decode(_ answer: String, round: Int) throws -> Parsed {
        let text = String(answer.suffix(48_000))
        guard let draft = lastObject(in: text) else {
            throw PlanIssue.invalid("审查回复末尾没有可解析的 JSON 结论。请在最终回复末尾输出一个包含 verdict、summary、issues 的 JSON 对象。")
        }
        guard let verdict = ReviewVerdict(rawValue: draft.verdict.trimmingCharacters(in: .whitespaces).lowercased()) else {
            throw PlanIssue.invalid("审查结论 verdict 必须是 pass、revise 或 blocked，收到“\(draft.verdict)”。")
        }
        var seen = Set<String>()
        var issues: [HubReviewIssue] = []
        for (index, raw) in (draft.issues ?? []).prefix(60).enumerated() {
            let problem = (raw.problem ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !problem.isEmpty else { continue }
            var id = (raw.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if id.isEmpty || seen.contains(id) || id.count > 32 { id = "R\(round)-\(index + 1)" }
            seen.insert(id)
            var issue = HubReviewIssue(id: id, severity: severity(raw.severity), problem: String(problem.prefix(2000)))
            if let path = raw.path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty, PlanRules.validPath(path) { issue.path = path }
            issue.anchor = clean(raw.anchor, limit: 400)
            issue.suggestion = clean(raw.suggestion, limit: 2000)
            issue.resolves = clean(raw.resolves, limit: 32)
            issues.append(issue)
        }
        let summary = clean(draft.summary, limit: 600) ?? (verdict == .pass ? "审查通过。" : "审查要求修改。")
        return Parsed(verdict: verdict, summary: summary, issues: issues,
                      resolved: (draft.resolved ?? []).compactMap { clean($0, limit: 32) },
                      questions: (draft.questions ?? []).compactMap { clean($0, limit: 1000) })
    }

    static func severity(_ raw: String?) -> ReviewSeverity {
        switch (raw ?? "").trimmingCharacters(in: .whitespaces).lowercased() {
        case "must", "blocker", "critical", "major", "error", "high": return .must
        case "nit", "trivial", "nitpick", "style", "low": return .nit
        default: return .should
        }
    }

    private static func clean(_ value: String?, limit: Int) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return String(value.prefix(limit))
    }

    /// Splits a reviewer's answer into its prose and its verdict, for display.
    public static func split(_ answer: String) -> (prose: String, verdict: Parsed?) {
        guard answer.contains("\"verdict\""), let found = locate(in: answer),
              let parsed = try? decode(String(answer[found...]), round: 0) else { return (answer, nil) }
        var prose = String(answer[..<found]).trimmingCharacters(in: .whitespacesAndNewlines)
        if prose.hasSuffix("```json") { prose = String(prose.dropLast(7)) } else if prose.hasSuffix("```") { prose = String(prose.dropLast(3)) }
        return (prose.trimmingCharacters(in: .whitespacesAndNewlines), parsed)
    }

    private static func locate(in text: String) -> String.Index? {
        var index = text.endIndex
        var tries = 0
        while let brace = text[..<index].lastIndex(of: "{"), tries < 400 {
            tries += 1
            let scalars = Array(text[brace...].unicodeScalars)
            if let end = matchingBrace(scalars, from: 0) {
                var view = String.UnicodeScalarView()
                view.append(contentsOf: scalars[0...end])
                if let draft = try? JSONDecoder().decode(Draft.self, from: Data(String(view).utf8)), !draft.verdict.isEmpty { return brace }
            }
            index = brace
        }
        return nil
    }

    /// Scans from the end so the final verdict wins over any earlier JSON the reviewer quoted.
    private static func lastObject(in text: String) -> Draft? {
        let chars = Array(text.unicodeScalars)
        var start = chars.count - 1
        var attempts = 0
        while start >= 0, attempts < 400 {
            if chars[start] == "{" {
                attempts += 1
                if let end = matchingBrace(chars, from: start) {
                    var view = String.UnicodeScalarView()
                    view.append(contentsOf: chars[start...end])
                    if let draft = try? JSONDecoder().decode(Draft.self, from: Data(String(view).utf8)) { return draft }
                }
            }
            start -= 1
        }
        return nil
    }

    private static func matchingBrace(_ chars: [Unicode.Scalar], from start: Int) -> Int? {
        var depth = 0, inString = false, escaped = false
        var index = start
        while index < chars.count {
            let c = chars[index]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
            } else if c == "\"" { inString = true }
            else if c == "{" { depth += 1 }
            else if c == "}" { depth -= 1; if depth == 0 { return index } }
            index += 1
        }
        return nil
    }

    /// Same must-fix problems in the same places means the revision made no progress.
    public static func fingerprint(_ issues: [HubReviewIssue]) -> String {
        let keys = issues.filter { $0.severity == .must && !$0.isDismissed }.map { issue in
            [issue.path ?? "", issue.anchor ?? "", issue.problem].map(normalize).joined(separator: "|")
        }.sorted()
        guard !keys.isEmpty else { return "" }
        let digest = SHA256.hash(data: Data(keys.joined(separator: "\n").utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func normalize(_ text: String) -> String {
        text.lowercased().unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0) }
            .map(String.init).joined()
    }

    // MARK: Work orders

    static let schema = #"{"verdict":"pass | revise | blocked","summary":"一句话结论","resolved":["R1-1"],"questions":[],"issues":[{"id":"R2-1","severity":"must | should | nit","path":"chapters/02.md","anchor":"原文中可定位的短句","problem":"具体问题","suggestion":"修改方向","resolves":"R1-1"}]}"#

    /// Embedded patches above this size are cut; the reviewer reads the listed files instead.
    static let embeddedDiffLimit = 48_000

    /// What the reviewer is given to judge: the diff, or the current full text when that is shorter.
    public enum Evidence: Equatable, Sendable {
        case diff(String)
        case fullText([(path: String, text: String)])
        public static func == (a: Self, b: Self) -> Bool {
            switch (a, b) {
            case (.diff(let x), .diff(let y)): return x == y
            case (.fullText(let x), .fullText(let y)): return x.map(\.path) == y.map(\.path) && x.map(\.text) == y.map(\.text)
            default: return false
            }
        }

        /// A rewrite spread over a long text makes a unified diff longer than the text itself.
        public static func choose(diff: String, current: [(path: String, text: String)]?) -> Self {
            guard let current, !current.isEmpty else { return .diff(diff) }
            let full = current.reduce(0) { $0 + $1.text.count + $1.path.count + 16 }
            return full < diff.count ? .fullText(current) : .diff(diff)
        }
    }

    static func reviewerPrompt(task: HubTask, item: WorkItem, round: Int, mode: HubWorkMode, previous: HubReview?,
                               diff: String, changed: [String], correction: String?) -> String {
        reviewerPrompt(task: task, item: item, round: round, mode: mode, previous: previous,
                       evidence: .diff(diff), changed: changed, correction: correction)
    }

    /// Source files the task names (a brief, interview notes, references), found in the goal,
    /// acceptance and work-item inputs. A reviewer cannot check facts without them.
    public static func referencePaths(in task: HubTask, exists: (String) -> Bool, excluding changed: [String]) -> [String] {
        let text = ([task.goal] + task.acceptance + (task.plan?.acceptance ?? []) + (task.plan?.items.flatMap(\.inputs) ?? [])).joined(separator: "\n")
        let pattern = #"[A-Za-z0-9_\-][A-Za-z0-9_./\-]*\.(md|markdown|txt|csv|json|yaml|yml|rst)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var found: [String] = []
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let path = String(text[range])
            if PlanRules.validPath(path), !changed.contains(path), !found.contains(path), exists(path) { found.append(path) }
            if found.count == 8 { break }
        }
        return found
    }

    static let embeddedSourceLimit = 24_000

    static func reviewerPrompt(task: HubTask, item: WorkItem, round: Int, mode: HubWorkMode, previous: HubReview?,
                               evidence: Evidence, changed: [String], correction: String?,
                               sources: [(path: String, text: String)] = [],
                               checks: [(name: String, passed: Bool)] = [],
                               failures: [(name: String, command: String, output: String)] = []) -> String {
        let acceptance = (task.plan?.acceptance ?? task.acceptance)
        let dismissed = (task.reviews ?? []).flatMap(\.issues).filter(\.isDismissed)
        var lines: [String] = []
        lines.append("Agent Hub review gate, round \(round). You are a read-only reviewer. Do not modify files, switch branches, or rewrite the work yourself.")
        switch mode {
        case .text:
            lines.append("Your tools are read-only and shell commands are refused, so do not run git or any other command. Agent Hub has put what you need to judge below, so you do not need to open the changed files again.")
        default:
            lines.append("Your tools are read-only. Do not run git, tests, builds, or anything that writes; Agent Hub runs the project's checks itself. The change is below. To judge code it does not show, such as callers, unchanged modules, or a requirement nobody touched yet, open those files with your read tools (or a read-only command such as cat, sed -n, rg, or ls where your tools allow one).")
            if !checks.isEmpty {
                lines.append("Project checks on this version, run by Agent Hub: " + checks.map { $0.name + " " + ($0.passed ? "passed" : "did not pass") }.joined(separator: "; ") + ". Passing checks do not prove the goal is met; look for what they do not cover.")
            }
            // A reviewer called after the author's repairs ran out needs to see what still fails.
            for failure in failures.prefix(2) {
                let command = failure.command.count > 400 ? String(failure.command.prefix(400)) + " …" : failure.command
                lines.append("\(failure.name) did not pass. The command is fixed; the change has to make it pass. Command: \(command)\nLast lines of its output:\n```\n\(failure.output)\n```")
            }
        }
        lines.append("User goal (revision \(task.requirementRevision)): \(task.goal)")
        if !acceptance.isEmpty { lines.append("Acceptance items to check one by one:\n" + acceptance.map { "- " + $0 }.joined(separator: "\n")) }
        if !task.decisions.isEmpty { lines.append("Shared decisions (binding):\n" + task.decisions.suffix(12).joined(separator: "\n")) }
        if let previous {
            lines.append("This is a re-review. Judge only what changed since round \(previous.round); the diff below covers exactly that.")
            let open = previous.issues.filter { !$0.isDismissed && $0.severity != .nit }
            if !open.isEmpty {
                lines.append("Issues from round \(previous.round). For each, decide whether it is resolved; list resolved IDs in \"resolved\". Re-raise an unresolved one as a new issue with \"resolves\" set to its old ID:")
                lines.append(open.map { describe($0) }.joined(separator: "\n"))
            }
            lines.append("Do not raise again anything previously marked nit.")
        }
        lines.append("Changed files: " + (changed.isEmpty ? "none" : changed.prefix(80).joined(separator: ", ")))
        switch evidence {
        case .fullText(let files):
            lines.append("The change rewrites most of the text, so here is the current full text of each changed file instead of a diff. Judge this version; do not reopen these files.")
            var used = 0
            for file in files {
                let room = max(0, embeddedDiffLimit - used)
                guard room > 0 else { lines.append("(\(file.path) is not included; read it directly.)"); continue }
                let body = String(file.text.prefix(room))
                used += body.count
                lines.append("=== \(file.path) ===\n" + body + (body.count < file.text.count ? "\n(truncated; read the rest directly)" : ""))
            }
        case .diff(let diff):
            if diff.count > embeddedDiffLimit {
                lines.append("The change is too large to include in full. Its first part follows; read the remaining changed files directly.")
                lines.append("```diff\n" + String(diff.prefix(embeddedDiffLimit)) + "\n```")
            } else if !diff.isEmpty {
                lines.append("The change (unified diff):\n```diff\n" + diff + "\n```")
                if previous != nil {
                    lines.append("This diff is the whole change since the last review. Reopen a file only if a specific issue needs more surrounding text.")
                }
            }
        }
        if !sources.isEmpty {
            lines.append("Reference material named by the task. Treat it as authoritative and check every factual claim in the change (names, numbers, dates, quotes) against it:")
            var used = 0
            for source in sources {
                let room = max(0, embeddedSourceLimit - used)
                guard room > 0 else { lines.append("(\(source.path) is not included; read it directly before judging facts.)"); continue }
                let body = String(source.text.prefix(room))
                used += body.count
                lines.append("=== \(source.path) (reference) ===\n" + body + (body.count < source.text.count ? "\n(truncated; read the rest directly)" : ""))
            }
        }
        if !dismissed.isEmpty {
            lines.append("The user overruled these issues; do not raise them again:\n" + dismissed.suffix(20).map { "- " + $0.problem + ($0.dismissReason.map { "（\($0)）" } ?? "") }.joined(separator: "\n"))
        }
        switch mode {
        case .text:
            lines.append("This is writing work. Check against the acceptance items and the goal: factual errors, structural problems (order, missing or redundant parts, logic), and expression problems (clarity, tone, consistency). Do not score style in the abstract and do not rewrite the text. Every issue needs an anchor: a short phrase copied exactly from the current text so it can be located.")
        default:
            lines.append("This is code work. Check correctness against the goal and acceptance, regressions, missing error handling, and tests. Point to the file and a short exact code fragment as the anchor.")
        }
        lines.append("Severity: must = the result is wrong or fails the goal and has to change before acceptance; should = a clear improvement worth doing; nit = minor preference. Use verdict revise only when there is at least one must issue, blocked only when you cannot judge (missing information or contradictory requirements; put the questions in \"questions\").")
        lines.append("End your final reply with exactly one JSON object in this shape, nothing after it:\n" + schema)
        if let correction { lines.append("Your previous reply could not be used: \(correction)") }
        return lines.joined(separator: "\n")
    }

    static func revisePrompt(task: HubTask, item: WorkItem, review: HubReview, mode: HubWorkMode) -> String {
        let must = review.openMust
        let should = review.issues.filter { $0.severity == .should && !$0.isDismissed }
        var lines: [String] = []
        lines.append("Agent Hub revision order, after review round \(review.round). Work only in the current managed repository. Do not switch branches, push, or publish.")
        lines.append("Requirement revision \(task.requirementRevision). Goal (for reference): \(String(task.goal.prefix(1200)))")
        let acceptance = task.plan?.acceptance ?? task.acceptance
        if !acceptance.isEmpty { lines.append("Acceptance: " + acceptance.joined(separator: "; ")) }
        lines.append("Write scope: \(item.writeScope.joined(separator: ", ")).")
        lines.append("Fix every one of these must issues:\n" + must.map { describe($0) }.joined(separator: "\n"))
        if !should.isEmpty { lines.append("Optional, if cheap and safe:\n" + should.map { describe($0) }.joined(separator: "\n")) }
        if !task.decisions.isEmpty { lines.append("Shared decisions: " + task.decisions.suffix(8).joined(separator: "; ")) }
        lines.append(mode == .text
            ? "Make targeted edits. Keep facts, citations and passages the issues do not touch. Do not restructure or rewrite beyond the list."
            : "Make targeted changes. Do not refactor beyond the list.")
        lines.append("In your final reply, go through the issue IDs one by one and say how each was handled.")
        return lines.joined(separator: "\n")
    }

    static func describe(_ issue: HubReviewIssue) -> String {
        var text = "- [\(issue.id) · \(issue.severity.rawValue)] "
        if let path = issue.path { text += path + " " }
        if let anchor = issue.anchor { text += "「\(anchor)」 " }
        text += issue.problem
        if let suggestion = issue.suggestion { text += " → " + suggestion }
        return text
    }
}

// MARK: - Issue threads

public enum ReviewIssueStatus: String, Sendable {
    /// Raised by the latest review and not overruled.
    case open
    /// Confirmed resolved by a later review, or a must-fix issue a later review no longer raises.
    case resolved
    /// Overruled by the user.
    case dismissed
    /// Raised again in a later round under a new ID.
    case superseded
    /// A suggestion a later review did not take up again.
    case lapsed
}

public struct ReviewIssueEntry: Identifiable, Sendable {
    public var id: String { review.id + "/" + issue.id }
    public let review: HubReview
    public let issue: HubReviewIssue
    public let status: ReviewIssueStatus
}

extension HubTask {
    /// Every issue of the current requirement's review rounds, with where it stands now.
    public var reviewIssues: [ReviewIssueEntry] {
        let rounds = (reviews ?? []).filter { $0.requirementRevision == requirementRevision }
        guard let latest = rounds.last else { return [] }
        var result: [ReviewIssueEntry] = []
        for (index, review) in rounds.enumerated() {
            let later = rounds.dropFirst(index + 1)
            for issue in review.issues {
                let status: ReviewIssueStatus
                if issue.isDismissed { status = .dismissed }
                else if review.id == latest.id { status = .open }
                else if later.contains(where: { $0.issues.contains { $0.resolves == issue.id } }) { status = .superseded }
                else if later.contains(where: { $0.resolved.contains(issue.id) }) || issue.severity == .must { status = .resolved }
                else { status = .lapsed }
                result.append(ReviewIssueEntry(review: review, issue: issue, status: status))
            }
        }
        return result
    }
}

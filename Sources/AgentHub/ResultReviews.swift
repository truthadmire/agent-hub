import HubKit
import HubProviders
import SwiftUI

/// The review loop as a record: what each round found, what was done about it, and what it cost.
struct ResultReviews: View {
    let task: HubTask
    @State private var filter: IssueFilter = .all

    private var reviews: [HubReview] { (task.reviews ?? []).filter { $0.requirementRevision == task.requirementRevision } }

    var body: some View {
        let entries = task.reviewIssues
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ReviewStages(task: task)
                HStack(alignment: .firstTextBaseline) {
                    Text("审查意见").font(.system(size: 21, weight: .semibold)).tracking(0.2)
                    Spacer()
                    IssueFilterPicker(filter: $filter, entries: entries)
                }
                ForEach(reviews.reversed()) { review in
                    ReviewRoundCard(task: task, review: review,
                                    entries: entries.filter { $0.review.id == review.id && filter.includes($0.status) })
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 22)
            .frame(maxWidth: 900, alignment: .leading).frame(maxWidth: .infinity)
        }
        .background(HubDesign.canvas)
    }
}

enum IssueFilter: String, CaseIterable, Identifiable {
    case open, all, resolved, dismissed, hidden
    var id: Self { self }
    var title: String {
        switch self {
        case .open: return "未结"
        case .all: return "全部"
        case .resolved: return "已解决"
        case .dismissed: return "已驳回"
        case .hidden: return "隐藏批注"
        }
    }
    func includes(_ status: ReviewIssueStatus) -> Bool {
        switch self {
        case .open: return status == .open
        case .all: return true
        case .resolved: return status == .resolved || status == .superseded || status == .lapsed
        case .dismissed: return status == .dismissed
        case .hidden: return false
        }
    }
}

struct IssueFilterPicker: View {
    @Binding var filter: IssueFilter
    let entries: [ReviewIssueEntry]
    var allowHidden = false

    var body: some View {
        Picker("显示", selection: $filter) {
            ForEach(IssueFilter.allCases.filter { allowHidden || $0 != .hidden }) { option in
                let count = entries.filter { option.includes($0.status) }.count
                Text(option == .hidden ? option.title : "\(option.title) \(count)").tag(option)
            }
        }
        .labelsHidden().fixedSize().controlSize(.small)
    }
}

// MARK: - Stages and usage

/// Draft → review → revise → review, each with the tokens it used. Subscription balances are not
/// known to the hub, so only what the CLIs reported is shown.
struct ReviewStages: View {
    let task: HubTask

    struct Stage: Identifiable {
        let id: String
        let title: String
        let provider: ProviderID?
        let model: String?
        let input: Int?
        let output: Int?
        let cost: Double?
        let verdict: ReviewVerdict?
    }

    var stages: [Stage] {
        let attempts = task.attempts.filter { $0.requirementRevision == task.requirementRevision }
        var order: [String] = []
        var groups: [String: [HubAttempt]] = [:]
        for attempt in attempts {
            let key: String
            if attempt.itemID == "@plan" { key = "@plan" }
            else if ["review-", "revise-", "repair-", "followup-"].contains(where: attempt.itemID.hasPrefix) { key = attempt.itemID }
            else { key = "draft" }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(attempt)
        }
        return order.map { key in
            let group = groups[key] ?? []
            func sum(_ path: KeyPath<HubAttempt, Int?>) -> Int? {
                let values = group.compactMap { $0[keyPath: path] }
                return values.isEmpty ? nil : values.reduce(0, +)
            }
            let costs = group.compactMap(\.billingUSD)
            let number = key.split(separator: "-").last.map(String.init) ?? ""
            let title: String
            var verdict: ReviewVerdict?
            switch key {
            case "@plan": title = "规划"
            case "draft": title = "起草"
            default:
                if key.hasPrefix("review-") {
                    title = "审查 \(number)"
                    verdict = (task.reviews ?? []).last { $0.itemID == key && $0.requirementRevision == task.requirementRevision }?.effective
                } else if key.hasPrefix("revise-") { title = "修改 \(number)" }
                else if key.hasPrefix("repair-") { title = "修复 \(number)" }
                else { title = "补充" }
            }
            return Stage(id: key, title: title, provider: group.last?.provider, model: group.last?.model, input: sum(\.inputTokens),
                         output: sum(\.outputTokens), cost: costs.isEmpty ? nil : costs.reduce(0, +), verdict: verdict)
        }
    }

    var body: some View {
        let stages = stages
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("审查循环").font(.system(size: 21, weight: .semibold)).tracking(0.2)
                Spacer()
                let input = stages.compactMap(\.input).reduce(0, +), output = stages.compactMap(\.output).reduce(0, +)
                if input + output > 0 {
                    Text("共 \(Self.tokens(input + output)) token").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(Array(stages.enumerated()), id: \.element.id) { index, stage in
                        if index > 0 {
                            Image(systemName: "arrow.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                                .padding(.horizontal, 8)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                ProviderAvatar(provider: stage.provider, size: 20)
                                Text(stage.title).font(.callout.weight(.semibold))
                                if let verdict = stage.verdict {
                                    HubPill(text: HubDesign.verdictTitle(verdict), color: HubDesign.verdictColor(verdict))
                                }
                            }
                            if let model = stage.model {
                                Text(model).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1)
                            }
                            Text(usage(stage)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(HubDesign.sheet, in: RoundedRectangle(cornerRadius: HubDesign.radiusMD, style: .continuous))
                    }
                }.padding(1)
            }
            Text("审查循环比一次写完多花调用；它省下的是你手动转发意见、让 agent 反复重读全文的那部分。订阅连接的余额无法读取，这里只列 CLI 报告的用量。")
                .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func usage(_ stage: Stage) -> String {
        var parts: [String] = []
        if let input = stage.input { parts.append("入 " + Self.tokens(input)) }
        if let output = stage.output { parts.append("出 " + Self.tokens(output)) }
        if let cost = stage.cost { parts.append(String(format: "$%.2f", cost)) }
        return parts.isEmpty ? "用量未报告" : parts.joined(separator: " · ")
    }

    static func tokens(_ value: Int) -> String {
        value >= 10_000 ? String(format: "%.1f 万", Double(value) / 10_000) : "\(value)"
    }
}

// MARK: - A round

struct ReviewRoundCard: View {
    let task: HubTask
    let review: HubReview
    let entries: [ReviewIssueEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                ProviderAvatar(provider: review.reviewerProvider, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("第 \(review.round) 轮审查").font(.headline)
                        HubPill(text: HubDesign.verdictTitle(review.effective), color: HubDesign.verdictColor(review.effective), filled: true)
                        if review.selfReview { HubPill(text: "同一连接自审", color: HubDesign.muted) }
                    }
                    Text(([review.reviewerProvider.displayName, review.reviewerModel].compactMap { $0 } + [review.createdAt.formatted(date: .omitted, time: .shortened)]).joined(separator: " · ")
                         + (review.authorModels.map { " · 作者 " + $0.joined(separator: "、") } ?? "") + outcome)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            Text(review.summary).font(.body).fixedSize(horizontal: false, vertical: true)
            if !review.resolved.isEmpty {
                Label("确认已解决：" + review.resolved.joined(separator: "、"), systemImage: "checkmark.circle")
                    .font(.callout).foregroundStyle(HubDesign.green)
            }
            ForEach(review.questions, id: \.self) { question in
                Label(question, systemImage: "questionmark.circle").font(.callout).foregroundStyle(HubDesign.amber)
            }
            if !entries.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { Rectangle().fill(HubDesign.hairline).frame(height: 0.5) }
                        ReviewIssueRow(task: task, entry: entry).padding(.vertical, 10)
                    }
                }
            } else if !review.issues.isEmpty {
                Text("没有符合筛选条件的意见。").font(.callout).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .hubCard()
    }

    private var outcome: String {
        switch review.outcome {
        case .revising: return " · 已安排作者修改"
        case .escalated: return " · 已交给你处理"
        case nil: return review.effective == .pass ? " · 进入验证" : ""
        }
    }
}

/// One issue with its standing and the user's say over it.
struct ReviewIssueRow: View {
    let task: HubTask
    let entry: ReviewIssueEntry
    var compact = false
    @EnvironmentObject private var hub: HubController
    @State private var dismissing = false
    @State private var reason = ""

    private var editable: Bool { ![.running, .pausing].contains(task.state) && !task.isArchived }

    var body: some View {
        let issue = entry.issue
        let faded = entry.status != .open
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                HubPill(text: HubDesign.severityTitle(issue.severity), color: HubDesign.severityColor(issue.severity), filled: !faded && issue.severity == .must)
                Text(issue.id).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                if compact { ProviderAvatar(provider: entry.review.reviewerProvider, size: 14) }
                Spacer(minLength: 4)
                if entry.status != .open { HubPill(text: Self.statusTitle(entry.status), color: Self.statusColor(entry.status)) }
            }
            Text(issue.problem).font(compact ? .callout : .body)
                .foregroundStyle(faded ? HubDesign.muted : HubDesign.ink)
                .strikethrough(entry.status == .resolved || entry.status == .dismissed, color: HubDesign.faint)
                .fixedSize(horizontal: false, vertical: true)
            if !compact, let anchor = issue.anchor {
                Text("「\(anchor)」" + (issue.path.map { "  ·  " + $0 } ?? ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if let suggestion = issue.suggestion {
                Text("→ " + suggestion).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let note = issue.dismissReason, entry.status == .dismissed {
                Text("驳回理由：" + note).font(.caption).foregroundStyle(.secondary)
            }
            if editable && (entry.status == .open || entry.status == .dismissed) {
                HStack {
                    if entry.status == .dismissed {
                        Button("恢复这条意见") {
                            Task { await hub.restoreReviewIssue(taskID: task.id, reviewID: entry.review.id, issueID: issue.id) }
                        }
                    } else {
                        Button("驳回…") { reason = ""; dismissing = true }
                            .help("不认同这条意见。驳回会写入共享决策，后续轮次的审查者会看到。")
                    }
                }.buttonStyle(.link).font(.caption)
            }
        }
        .alert("驳回这条审查意见？", isPresented: $dismissing) {
            TextField("理由（会告诉后续的审查者）", text: $reason)
            Button("取消", role: .cancel) {}
            Button("驳回") {
                let text = reason
                Task { await hub.dismissReviewIssue(taskID: task.id, reviewID: entry.review.id, issueID: entry.issue.id, reason: text) }
            }
        } message: { Text(entry.issue.problem) }
    }

    static func statusTitle(_ status: ReviewIssueStatus) -> String {
        switch status {
        case .open: return "未结"
        case .resolved: return "已解决"
        case .dismissed: return "已驳回"
        case .superseded: return "转入下一轮"
        case .lapsed: return "未再提出"
        }
    }

    static func statusColor(_ status: ReviewIssueStatus) -> Color {
        switch status {
        case .open: return HubDesign.amber
        case .resolved: return HubDesign.green
        case .dismissed, .superseded, .lapsed: return HubDesign.muted
        }
    }
}

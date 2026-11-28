import HubKit
import HubProviders
import SwiftUI

enum HubEngineView {
    static func review(round: Int, in task: HubTask) -> HubReview? {
        (task.reviews ?? []).last { $0.requirementRevision == task.requirementRevision && $0.round == round }
    }
}

// MARK: - What the user can do about a stop

/// One concrete step the user can take for a `needs_user` stop. The engine records a reason code;
/// this maps each code to the few actions that actually resolve it.
enum AttentionAction: Hashable {
    case resume(String)
    case settings(section: String, title: String)
    case openWorktree
    case revealWorktree
    case results(String)
    case revise(String)
    case showRole(String)

    var title: String {
        switch self {
        case .resume(let title), .results(let title), .revise(let title): return title
        case .settings(_, let title): return title
        case .openWorktree: return "在编辑器中打开工作树"
        case .revealWorktree: return "在 Finder 中显示"
        case .showRole: return "查看执行记录"
        }
    }
}

enum AttentionGuide {
    /// Short guidance under the title: what happened is in the detail, this says what to do next.
    static func hint(_ code: String) -> String? {
        switch code {
        case "connection_required", "authentication", "incompatible":
            return "修好连接后继续，已保存的工作树会被沿用。"
        case "role_unavailable": return "为至少一个角色选择已连接的工具，然后继续。"
        case "cost_threshold": return "核对账单或调整支出上限后再继续。"
        case "planning_question": return "负责人需要你回答下面的问题。回答写进需求修订后会重新规划。"
        case "manual_acceptance": return "有验收条件需要你亲自确认，请在成果页逐条记录结论。"
        case "verification_blocked": return "检查所需的工具或环境不可用。补好环境后重新验证，或在成果页说明理由并豁免。"
        case "merge_conflict": return "在任务工作树中解决冲突并暂存（git add），然后继续。原项目不受影响。"
        case "resume_required", "interrupted": return "上次执行被中断，可以从最近的检查点继续。"
        case "quota", "network": return "通常是暂时的，稍后重试即可。"
        case "time_budget", "attempt_budget", "repair_budget", "no_progress", "verification_unstable":
            return "自动处理已停下。先看成果和失败记录，再决定修订需求还是继续。"
        case "write_scope": return "有修改超出了计划分配的文件范围，请查看该角色的执行记录。"
        case "review_blocked": return "审查者缺少判断所需的信息。回答后修订需求，或直接继续进入验证。"
        case "review_budget", "review_no_progress":
            return "审查循环已停下，未结问题列在成果页。可以驳回不认同的意见后继续，也可以修订需求。"
        case "review_protocol": return "审查者两次都没有按格式给出结论。可以换一个审查连接后重试，或跳过审查继续。"
        default: return nil
        }
    }

    static func actions(for task: HubTask) -> [AttentionAction] {
        let code = task.attentionReason ?? ""
        let failedRole = task.attempts.last(where: { [.failed, .interrupted].contains($0.state) })?.role
        let record: [AttentionAction] = failedRole.map { [.showRole($0)] } ?? []
        switch code {
        case "connection_required", "authentication", "incompatible":
            return [.settings(section: "connections", title: "打开连接设置"), .resume("已修好，继续")]
        case "role_unavailable":
            return [.settings(section: "team", title: "调整角色分工"), .resume("继续")]
        case "cost_threshold":
            return [.settings(section: "team", title: "查看预算设置"), .resume("已核对，继续")]
        case "planning_question":
            return [.revise("回答并修订需求…")]
        case "review_blocked":
            return [.revise("回答并修订需求…"), .results("查看审查意见"), .resume("跳过，进入验证")]
        case "review_budget", "review_no_progress":
            return [.results("查看未结问题"), .resume("接受现状，进入验证"), .revise("修订需求…")]
        case "review_protocol":
            return [.resume("重新审查"), .settings(section: "team", title: "更换审查连接")] + record
        case "manual_acceptance":
            return [.results("前往验收")]
        case "verification_blocked":
            return [.results("查看验证记录"), .resume("环境已补好，重新验证")]
        case "merge_conflict":
            return [.openWorktree, .revealWorktree, .resume("已解决并暂存，继续")]
        case "resume_required", "interrupted":
            return [.resume("从检查点继续")] + record
        case "time_budget", "attempt_budget", "repair_budget", "no_progress", "verification_unstable":
            return [.results("查看成果与记录"), .revise("修订需求…"), .resume("仍然继续")]
        case "quota", "network", "waiting":
            return [.resume("重试")] + record
        default:
            return record + [.resume(record.isEmpty ? "继续处理" : "重试")]
        }
    }

    /// The single action shown on a board card. Opening the task is the fallback.
    static func quickResume(for task: HubTask) -> String? {
        guard task.state == .needsUser, let first = actions(for: task).first, case .resume(let title) = first else { return nil }
        return title
    }

    /// Conflict paths are listed after a fixed prefix in the engine's detail.
    static func conflictFiles(_ detail: String) -> [String] {
        guard let range = detail.range(of: "冲突文件：") else { return [] }
        return detail[range.upperBound...].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

struct WorkspaceAttentionCard: View {
    let task: HubTask
    let busy: Bool
    let perform: (AttentionAction) -> Void

    var body: some View {
        let code = task.attentionReason ?? ""
        let actions = AttentionGuide.actions(for: task)
        let conflicts = code == "merge_conflict" ? AttentionGuide.conflictFiles(task.summary) : []
        // The engine appends generic recovery advice to attempt failures; the hint above already covers it.
        let detail = task.summary.components(separatedBy: "\n本次尝试的工作树已保留").first ?? task.summary
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "hand.raised")
                .font(.system(size: 15, weight: .medium)).foregroundStyle(HubDesign.amber)
                .frame(width: 28, height: 28)
                .background(HubDesign.amber.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(HubPresentation.attentionTitle(code)).font(.headline).foregroundStyle(HubDesign.ink)
                if let hint = AttentionGuide.hint(code) {
                    Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !conflicts.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(conflicts, id: \.self) { path in
                            Text(path).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                } else if !detail.isEmpty {
                    Text(detail).font(.callout).lineLimit(7)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true).help(task.summary)
                        .padding(.vertical, 6).padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(HubDesign.canvas, in: RoundedRectangle(cornerRadius: HubDesign.radiusMD, style: .continuous))
                }
                HStack(spacing: 8) {
                    ForEach(Array(actions.enumerated()), id: \.element) { index, action in
                        if index == 0 {
                            Button(action.title) { perform(action) }.buttonStyle(.borderedProminent)
                        } else {
                            Button(action.title) { perform(action) }
                        }
                    }
                    if busy { ProgressView().controlSize(.small) }
                }.controlSize(.regular).disabled(busy).padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .hubCard(padding: 16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("需要你处理：" + HubPresentation.attentionTitle(code))
    }
}

// MARK: - Progress of the plan

/// The task as a pipeline: planning, each work item, integration and verification.
/// Agent output is one click away; this list answers "where is it and who is doing what".
struct WorkspaceProgressList: View {
    let task: HubTask
    let visibleRoles: Set<String>
    let showRole: (String) -> Void
    let showResults: () -> Void

    private var items: [WorkItem] {
        guard let plan = task.plan, plan.requirementRevision == task.requirementRevision else { return [] }
        return plan.items
    }

    var body: some View {
        let items = items
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("进度").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    if !items.isEmpty {
                        Text("\(items.filter { $0.state == .integrated }.count)/\(items.count)")
                            .font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                    }
                }.padding(.horizontal, 10).padding(.bottom, 10)

                planningRow
                ForEach(items) { item in itemRow(item, all: items) }
                if !items.isEmpty {
                    stageRow(title: "整合", detail: integrationDetail(items), status: integrationStatus(items), action: { showRole("lead") })
                    stageRow(title: "验证", detail: verificationDetail, status: verificationStatus, last: task.repairCount == 0, action: showResults)
                    if task.repairCount > 0 {
                        stageRow(title: "修复", detail: "已修复 \(task.repairCount) 轮",
                                 status: task.phase == .repairing && task.state == .running ? .running : .done, last: true, action: showResults)
                    }
                }
            }.padding(.horizontal, 8).padding(.vertical, 14)
        }
        .background(HubDesign.canvas)
    }

    // MARK: Rows

    private enum RowStatus { case waiting, blocked, running, delivered, done, failed }

    private func color(_ status: RowStatus) -> Color {
        switch status {
        case .waiting, .blocked: return HubDesign.faint
        case .running, .delivered: return HubDesign.activity
        case .done: return HubDesign.green
        case .failed: return HubDesign.amber
        }
    }

    /// A node on the rail: hollow when waiting, a ring while running, filled when done.
    @ViewBuilder private func node(_ status: RowStatus) -> some View {
        let tint = color(status)
        ZStack {
            switch status {
            case .waiting: Circle().strokeBorder(tint, lineWidth: 1.5)
            case .blocked: Circle().strokeBorder(tint, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
            case .running:
                Circle().fill(tint.opacity(0.18))
                ProgressView().controlSize(.mini).scaleEffect(0.8)
            case .delivered: Circle().strokeBorder(tint, lineWidth: 1.5); Circle().fill(tint).padding(4)
            case .done:
                Circle().fill(tint)
                Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white)
            case .failed:
                Circle().fill(tint)
                Image(systemName: "exclamationmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white)
            }
        }
        .frame(width: 16, height: 16)
        .background(HubDesign.canvas, in: Circle())
    }

    private func row(selected: Bool, status: RowStatus, title: String, subtitle: String?, note: String?,
                     help: String, provider: ProviderID? = nil, pill: (String, Color)? = nil, last: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                node(status).padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(title).font(.callout.weight(selected || status == .running ? .semibold : .medium))
                            .foregroundStyle(status == .waiting || status == .blocked ? HubDesign.muted : HubDesign.ink)
                            .lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        if let pill { HubPill(text: pill.0, color: pill.1) }
                    }
                    if let subtitle {
                        HStack(spacing: 5) {
                            if let provider { Circle().fill(HubDesign.providerColor(provider)).frame(width: 6, height: 6) }
                            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    if let note {
                        Text(note).font(.caption).foregroundStyle(status == .failed ? HubDesign.amber : HubDesign.muted).lineLimit(3)
                    }
                }
                .padding(.bottom, last ? 0 : 16)
            }
            .padding(.horizontal, 8).padding(.top, 7).padding(.bottom, 1)
            .background(selected ? HubDesign.accentSoft : .clear, in: RoundedRectangle(cornerRadius: HubDesign.radiusMD, style: .continuous))
            .background(alignment: .topLeading) {
                // The rail joining this node to the next.
                if !last {
                    Rectangle().fill(HubDesign.hairline)
                        .frame(width: 1.5).padding(.top, 27).padding(.leading, 15.25)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var planningRow: some View {
        let attempt = task.attempts.last(where: { $0.itemID == "@plan" && $0.requirementRevision == task.requirementRevision })
        let status: RowStatus
        let note: String
        if task.plan?.requirementRevision == task.requirementRevision {
            status = .done
            note = "已生成计划 · 第 \(task.planRevision) 版"
        } else if let attempt, attempt.state.isActive {
            status = .running; note = "正在拆分工作"
        } else if let attempt, [.failed, .interrupted].contains(attempt.state) {
            status = .failed; note = WorkspaceRole.attemptState(attempt.state)
        } else {
            status = .waiting; note = task.state == .queued ? "任务开始后生成计划" : "等待规划"
        }
        let provider = attempt?.provider ?? WorkspaceRole.provider("lead", task: task)
        return row(selected: false, status: status, title: "规划",
                   subtitle: "负责人" + (provider.map { " · " + $0.displayName } ?? ""),
                   note: note, help: "查看负责人的输出", provider: provider, action: { showRole("lead") })
    }

    private func itemRow(_ item: WorkItem, all: [WorkItem]) -> some View {
        let attempts = task.attempts.filter { $0.itemID == item.id && $0.requirementRevision == task.requirementRevision }
        let latest = attempts.last
        let unmet = item.dependencies.compactMap { id in all.first { $0.id == id } }.filter { $0.state != .integrated }
        let status: RowStatus
        var note: String?
        switch item.state {
        case .integrated: status = .done
        case .delivered: status = .delivered; note = "已交付，等待整合"
        case .running: status = .running
        case .pending:
            if let latest, [.failed, .interrupted].contains(latest.state) {
                status = .failed; note = WorkspaceRole.attemptState(latest.state) + (latest.failure.map { "：" + $0 } ?? "")
            } else if !unmet.isEmpty {
                status = .blocked; note = "等待 " + unmet.map(\.title).joined(separator: "、")
            } else { status = .waiting }
        }
        if let latest, latest.state.isActive { note = WorkspaceRole.attemptState(latest.state) }
        let files = Set(attempts.flatMap(\.changedPaths))
        var subtitle = (latest?.provider ?? item.provider).displayName
        if !files.isEmpty { subtitle += " · \(files.count) 个文件" }
        if attempts.count > 1 { subtitle += " · 第 \(attempts.count) 次" }
        var help = item.title
        if !item.writeScope.isEmpty { help += "\n负责文件：" + item.writeScope.joined(separator: ", ") }
        if !files.isEmpty { help += "\n已修改：" + files.sorted().joined(separator: ", ") }
        var pill: (String, Color)?
        if item.id.hasPrefix("review-"), let round = Int(item.id.dropFirst(7)),
           let review = HubEngineView.review(round: round, in: task) {
            let must = review.openMust.count
            let should = review.issues.filter { $0.severity == .should && !$0.isDismissed }.count
            pill = (HubDesign.verdictTitle(review.effective), HubDesign.verdictColor(review.effective))
            note = [must > 0 ? "必改 \(must)" : nil, should > 0 ? "建议 \(should)" : nil].compactMap { $0 }.joined(separator: " · ")
            if note?.isEmpty == true { note = review.summary }
            if review.selfReview { subtitle += " · 同一连接自审" }
        }
        return row(selected: visibleRoles.contains(item.role) && item.state == .running, status: status, title: item.title,
                   subtitle: subtitle, note: note, help: help, provider: latest?.provider ?? item.provider, pill: pill,
                   action: { item.id.hasPrefix("review-") && item.state == .integrated ? showResults() : showRole(item.role) })
    }

    private func stageRow(title: String, detail: String?, status: RowStatus, last: Bool = false, action: @escaping () -> Void) -> some View {
        row(selected: false, status: status, title: title, subtitle: nil, note: detail, help: title, last: last, action: action)
    }

    // MARK: Stage state

    private func integrationStatus(_ items: [WorkItem]) -> RowStatus {
        if task.attentionReason == "merge_conflict" { return .failed }
        if items.allSatisfy({ $0.state == .integrated }) { return .done }
        if task.phase == .integrating && task.state == .running { return .running }
        return items.contains { $0.state == .delivered } ? .delivered : .waiting
    }

    private func integrationDetail(_ items: [WorkItem]) -> String? {
        if task.attentionReason == "merge_conflict" { return "合并冲突" }
        let done = items.filter { $0.state == .integrated }.count
        return done == items.count ? "全部合入任务分支" : done > 0 ? "已合入 \(done) 项" : nil
    }

    /// Checks of the integrated snapshot only. Records of earlier snapshots, such as a review
    /// round that asked for changes, describe work that has since been replaced.
    private var currentChecks: [HubVerification] {
        ResultVerification.current(task: task, commit: task.workspace?.snapshot)
    }

    private var verificationStatus: RowStatus {
        let checks = currentChecks
        if task.phase == .verifying && task.state == .running { return .running }
        if checks.contains(where: { $0.required && [.failed, .blocked].contains($0.state) }) { return .failed }
        if !checks.isEmpty && checks.allSatisfy({ !$0.required || [.passed, .waived, .notApplicable].contains($0.state) }) { return .done }
        return .waiting
    }

    private var verificationDetail: String? {
        let checks = currentChecks
        guard !checks.isEmpty else { return task.phase == .verifying ? "正在准备检查" : nil }
        let passed = checks.filter { [.passed, .waived, .notApplicable].contains($0.state) }.count
        let failed = checks.filter { [.failed, .blocked].contains($0.state) }.count
        return "\(passed)/\(checks.count) 项通过" + (failed > 0 ? " · \(failed) 项未通过" : "")
    }
}

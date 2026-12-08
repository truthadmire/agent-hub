import HubKit
import HubProviders
import SwiftUI

struct BoardTaskCard: View {
    @EnvironmentObject private var hub: HubController
    let task: HubTask
    let open: () -> Void
    var selected = false
    /// Under a state heading the card need not repeat the state.
    var grouped = true
    @State private var busy = false
    @State private var confirmCancel = false
    @State private var hovering = false

    static func providers(in task: HubTask) -> [ProviderID] {
        let used = task.attempts.map(\.provider) + (task.plan?.items.map(\.provider) ?? [])
        let known = used.isEmpty ? Array(task.overrides.roles.values) : used
        return ProviderID.allCases.filter { known.contains($0) }
    }

    /// The second line: what the task needs, is doing, or did.
    private var note: (text: String, color: Color)? {
        if let reason = task.attentionReason, !reason.isEmpty, task.state == .needsUser {
            return (HubPresentation.attentionTitle(reason), HubDesign.amber)
        }
        switch task.state {
        case .running: return ("正在" + HubDesign.phaseTitle(task.phase), HubDesign.ink)
        case .pausing, .paused: return (HubDesign.stateTitle(task.state), HubDesign.muted)
        case .queued where task.priority != 0: return (task.priority > 0 ? "优先" : "靠后", HubDesign.muted)
        case .queued: return grouped ? nil : (HubDesign.stateTitle(.queued), HubDesign.muted)
        default:
            let outcome = Self.outcome(task.summary)
            let state = grouped ? nil : HubDesign.stateTitle(task.state)
            let text = [state, outcome.isEmpty ? nil : outcome].compactMap { $0 }.joined(separator: " · ")
            return text.isEmpty ? nil : (text, HubDesign.muted)
        }
    }

    /// The engine's summary ends with the branch name, which the results page shows; the card keeps the outcome.
    static func outcome(_ summary: String) -> String {
        let first = summary.components(separatedBy: "结果保存在").first ?? summary
        return first.replacingOccurrences(of: "（其中 0 项已豁免）", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "。 \n"))
    }

    var body: some View {
        let providers = Self.providers(in: task)
        HStack(alignment: .top, spacing: 9) {
            Circle().fill(HubDesign.stateColor(task.state)).frame(width: 7, height: 7).padding(.top, 5)
                .help(HubDesign.stateTitle(task.state)).accessibilityHidden(true)
            Button(action: open) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title).font(.callout.weight(selected || task.state == .needsUser ? .semibold : .medium))
                        .foregroundStyle(HubDesign.ink).multilineTextAlignment(.leading).lineLimit(2)
                    if let note { Text(note.text).font(.caption).foregroundStyle(note.color).lineLimit(1).help(note.text) }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(task.goal)
            .accessibilityLabel("打开任务，" + task.title).accessibilityValue(HubDesign.stateTitle(task.state))
            VStack(alignment: .trailing, spacing: 4) {
                HubRelativeTime(date: task.updatedAt).font(.caption).foregroundStyle(HubDesign.muted)
                    .opacity(hovering || busy ? 0 : 1)
                if !task.isArchived, let quick = quickAction {
                    Button(quick.title, action: quick.run).buttonStyle(HubButtonStyle(primary: task.state == .needsUser))
                        .controlSize(.small).disabled(busy)
                } else if !providers.isEmpty {
                    HStack(spacing: 3) { ForEach(providers, id: \.self) { ProviderAvatar(provider: $0, size: 16) } }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(providers.map(\.displayName).joined(separator: "、"))
                }
            }.fixedSize()
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .overlay(alignment: .topTrailing) {
            Group {
                if busy { ProgressView().controlSize(.mini) } else {
                    Menu { actions } label: { Image(systemName: "ellipsis").frame(width: 18, height: 14) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(HubDesign.muted)
                        .accessibilityLabel("任务操作").help("任务操作").opacity(hovering ? 1 : 0)
                }
            }.padding(.top, 8).padding(.trailing, 10)
        }
        .background {
            RoundedRectangle(cornerRadius: HubDesign.radiusMD, style: .continuous)
                .fill(selected ? HubDesign.accentSoft : hovering ? HubDesign.fill.opacity(0.6) : .clear)
                .onTapGesture(perform: open)
        }
        .onHover { hovering = $0 }
        .contextMenu { actions }
        .alert("取消这项任务？", isPresented: $confirmCancel) {
            Button("返回", role: .cancel) {}
            Button("取消任务", role: .destructive) { perform(.cancel) }
        } message: { Text("当前执行将停止。取消后的任务和已保存的成果可在历史归档查看。") }
    }

    /// The one next step for states that wait on the user, so it can be taken from the board.
    private var quickAction: (title: String, run: () -> Void)? {
        switch task.state {
        case .needsUser:
            if let title = AttentionGuide.quickResume(for: task) { return (title, { perform(.resume) }) }
            return ("处理", open)
        case .paused: return ("继续", { perform(.resume) })
        case .queued: return ("开始", { perform(.start) })
        default: return nil
        }
    }

    @ViewBuilder private var actions: some View {
        Button("打开工作区", action: open)
        if !busy {
            Divider()
            if task.isArchived {
                Button("取消归档") { perform(.unarchive) }
            } else {
                switch task.state {
                case .queued:
                    Button("开始任务") { perform(.start) }
                    Button("提高队列优先级") { changePriority(by: 1) }.disabled(task.priority >= Int.max - 1)
                    Button("降低队列优先级") { changePriority(by: -1) }.disabled(task.priority <= Int.min + 1)
                    Button("取消任务…", role: .destructive) { confirmCancel = true }
                case .running:
                    Button("暂停") { perform(.pause) }
                    Button("取消任务…", role: .destructive) { confirmCancel = true }
                case .pausing:
                    Button("正在暂停") {}.disabled(true)
                case .paused:
                    Button("继续") { perform(.resume) }
                    Button("取消任务…", role: .destructive) { confirmCancel = true }
                case .needsUser:
                    Button("打开并处理", action: open)
                    Button("重试") { perform(.retry) }
                    Button("取消任务…", role: .destructive) { confirmCancel = true }
                case .cancelled, .completed:
                    EmptyView()
                }
                if [.queued, .paused, .needsUser, .cancelled, .completed].contains(task.state) {
                    Button("归档") { perform(.archive) }
                }
            }
        }
    }

    private func perform(_ action: TaskAction) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await hub.perform(action, taskID: task.id) }
            catch { hub.errorMessage = error.localizedDescription }
        }
    }

    private func changePriority(by amount: Int) {
        do { try hub.setPriority(taskID: task.id, priority: task.priority + amount) }
        catch { hub.errorMessage = error.localizedDescription }
    }
}

func boardRoleName(_ role: String) -> String {
    switch role {
    case "lead": return "负责人"
    case "frontend": return "前端"
    case "backend": return "后端"
    case "test": return "测试"
    case "review": return "审查"
    default: return role
    }
}

import HubKit
import HubProviders
import SwiftUI

struct BoardTaskCard: View {
    @EnvironmentObject private var hub: HubController
    let task: HubTask
    let open: () -> Void
    var selected = false
    @State private var busy = false
    @State private var confirmCancel = false
    @State private var hovering = false

    static func providers(in task: HubTask) -> [ProviderID] {
        let used = task.attempts.map(\.provider) + (task.plan?.items.map(\.provider) ?? [])
        let known = used.isEmpty ? Array(task.overrides.roles.values) : used
        return ProviderID.allCases.filter { known.contains($0) }
    }

    private var roleSummary: String {
        var roles = task.plan?.items.map(\.role) ?? []
        if roles.isEmpty { roles = task.attempts.map(\.role) }
        if roles.isEmpty { roles = Array(task.overrides.roles.keys.sorted()) }
        var seen = Set<String>()
        return roles.filter { seen.insert($0).inserted }.map(boardRoleName).joined(separator: "、")
    }

    private var statusDetail: String? {
        switch task.state {
        case .running: return HubDesign.phaseTitle(task.phase)
        case .queued where task.priority != 0: return task.priority > 0 ? "优先" : "靠后"
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                HubStateBadge(state: task.state, detail: statusDetail)
                Spacer(minLength: 0)
                if busy { ProgressView().controlSize(.mini) }
                Menu { actions } label: {
                    Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 18, height: 14)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("任务操作").help("任务操作")
            }
            Button(action: open) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(task.title).font(.body.weight(.semibold)).foregroundStyle(HubDesign.ink)
                        .multilineTextAlignment(.leading).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    if let reason = task.attentionReason, !reason.isEmpty, task.state != .completed {
                        Text(HubPresentation.attentionTitle(reason))
                            .font(.callout).foregroundStyle(HubDesign.amber).lineLimit(3)
                    } else if !task.summary.isEmpty {
                        Text(task.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                    HStack(alignment: .center, spacing: 6) {
                        let providers = Self.providers(in: task)
                        if !providers.isEmpty {
                            HStack(spacing: -5) {
                                ForEach(providers, id: \.self) { ProviderAvatar(provider: $0, size: 17).overlay { Circle().strokeBorder(selected ? HubDesign.accentSoft : HubDesign.canvas, lineWidth: 1.5) } }
                            }.accessibilityLabel(providers.map(\.displayName).joined(separator: "、"))
                        }
                        if !roleSummary.isEmpty {
                            Text(roleSummary).lineLimit(1).truncationMode(.tail)
                        }
                        Spacer(minLength: 4)
                        if task.isArchived { Image(systemName: "archivebox").accessibilityLabel("已归档") }
                        Text(task.updatedAt, style: .relative).monospacedDigit()
                            .help(task.updatedAt.formatted(date: .complete, time: .standard))
                    }.font(.caption).foregroundStyle(.tertiary).padding(.top, 2)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help(task.goal).accessibilityLabel("打开任务，" + task.title)
            if !task.isArchived { quickAction }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: HubDesign.radiusMD, style: .continuous)
                .fill(selected ? HubDesign.accentSoft : hovering ? HubDesign.fill.opacity(0.6) : .clear)
        }
        .onHover { hovering = $0 }
        .contextMenu { actions }
        .alert("取消这项任务？", isPresented: $confirmCancel) {
            Button("返回", role: .cancel) {}
            Button("取消任务", role: .destructive) { perform(.cancel) }
        } message: { Text("当前执行将停止。取消后的任务和已保存的成果可在历史归档查看。") }
    }

    /// The one next step for states that wait on the user, so it can be taken from the board.
    @ViewBuilder private var quickAction: some View {
        let button: (String, () -> Void)? = {
            switch task.state {
            case .needsUser:
                if let title = AttentionGuide.quickResume(for: task) { return (title, { perform(.resume) }) }
                return ("打开处理", open)
            case .paused: return ("继续", { perform(.resume) })
            case .queued: return ("开始", { perform(.start) })
            default: return nil
            }
        }()
        if let button {
            HStack(spacing: 8) {
                if task.state == .needsUser {
                    Button(button.0, action: button.1).buttonStyle(.borderedProminent)
                } else {
                    Button(button.0, action: button.1)
                }
                if task.state == .needsUser && AttentionGuide.quickResume(for: task) != nil {
                    Button("查看", action: open)
                }
            }.controlSize(.small).disabled(busy).padding(.top, 2)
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

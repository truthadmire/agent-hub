import SwiftUI
import HubKit
import HubProviders

struct WorkspacePane: View {
    let task: HubTask
    let role: String
    let roles: [String]
    let select: (String) -> Void
    @AppStorage private var toTask: Bool

    init(task: HubTask, role: String, roles: [String], select: @escaping (String) -> Void) {
        self.task = task
        self.role = role
        self.roles = roles
        self.select = select
        _toTask = AppStorage(wrappedValue: role == "lead", "workspace.\(task.id).\(role).taskComposer")
    }

    var body: some View {
        let attempt = WorkspaceRole.attempt(role, task: task)
        let provider = WorkspaceRole.provider(role, task: task)
        let activeItem = WorkspaceRole.currentItem(role, task: task)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                ProviderAvatar(provider: provider, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Menu {
                        ForEach(roles, id: \.self) { candidate in
                            Button { select(candidate) } label: {
                                Label(WorkspaceRole.title(candidate), systemImage: candidate == role ? "checkmark" : WorkspaceRole.icon(candidate))
                            }
                        }
                    } label: {
                        Text(WorkspaceRole.title(role)).font(.headline)
                    }
                    .menuStyle(.borderlessButton).fixedSize().tint(HubDesign.ink).accessibilityLabel("切换角色，当前为\(WorkspaceRole.title(role))")
                    .padding(.leading, -3) // the borderless menu insets its label
                    .accessibilityIdentifier("workspace.role.\(role)")
                    Text([provider?.displayName ?? "等待分配连接",
                          attempt?.requirementRevision == task.requirementRevision && attempt?.provider == provider ? attempt?.model : nil,
                          activeItem?.title].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).help(activeItem?.title ?? "")
                }
                Spacer(minLength: 3)
                if let attempt, attempt.requirementRevision == task.requirementRevision {
                    AttemptContextGauge(attempt: attempt)
                }
                if let attempt {
                    let current = attempt.requirementRevision == task.requirementRevision
                    let trouble = attempt.state == .failed || attempt.state == .interrupted
                    HStack(spacing: 5) {
                        if attempt.state.isActive && current { ProgressView().controlSize(.mini) }
                        Text(current ? WorkspaceRole.attemptState(attempt.state) : "历史尝试")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(trouble ? HubDesign.amber : attempt.state.isActive ? HubDesign.activity : HubDesign.muted)
                }
            }.padding(.horizontal, 16).padding(.vertical, 7)
            Rectangle().fill(HubDesign.hairline).frame(height: 0.5)
            WorkspaceFeed(task: task, role: role)
            WorkspaceComposer(task: task, role: role, recipient: toTask ? "task" : role, recipientMenu: AnyView(recipientMenu(provider)))
                .id(task.id + "/" + (toTask ? "task" : role))
        }.background(HubDesign.sheet)
    }

    private func recipientMenu(_ provider: ProviderID?) -> some View {
        Menu {
            Button("任务级 · 发给负责人") { toTask = true }
            Button("角色级 · 发给\(WorkspaceRole.title(role))") { toTask = false }
        } label: {
            Text("发给 " + (toTask ? "负责人（整个任务）" : WorkspaceRole.title(role) + (provider.map { " · " + $0.displayName } ?? "")))
        }
        .menuStyle(.borderlessButton).fixedSize().font(.caption.weight(.medium))
        .accessibilityLabel("选择消息接收对象")
    }
}

private struct WorkspaceComposer: View {
    let task: HubTask
    let role: String
    let recipient: String
    let recipientMenu: AnyView
    @EnvironmentObject private var hub: HubController
    @State private var text = ""
    @State private var ready = false
    @FocusState private var focused: Bool

    var body: some View {
        // At rest the composer is one line, so it does not take space from the record above it.
        let resting = text.isEmpty && !focused
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                TextEditor(text: Binding(get: { text }, set: { value in
                    text = value
                    guard ready else { return }
                    do { try hub.store?.saveDraft(taskID: task.id, recipient: recipient, text: value) }
                    catch { hub.showError(error) }
                }))
                .font(.body).scrollContentBackground(.hidden).focused($focused)
                .frame(minHeight: 18, idealHeight: resting ? 18 : 40, maxHeight: resting ? 18 : 96)
                .fixedSize(horizontal: false, vertical: true)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(recipient == "task" ? "补充任务优先级或验收条件…" : "补充这个角色需要的细节…")
                            .font(.body).foregroundStyle(HubDesign.muted).lineLimit(1)
                            .padding(.leading, 5).allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("发给\(WorkspaceRole.title(recipient))的草稿").accessibilityIdentifier("workspace.draft.\(recipient)")
                if resting { recipientMenu.tint(HubDesign.muted) }
            }
            if !resting {
                HStack(spacing: 8) {
                    recipientMenu.tint(HubDesign.muted)
                    Spacer(minLength: 4)
                    Text("⌘↩").font(.caption2).foregroundStyle(HubDesign.muted)
                    Button(action: send) {
                        Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(canSend ? HubDesign.accentFill : HubDesign.faint.opacity(0.4), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend).accessibilityLabel("发送给\(WorkspaceRole.title(recipient))")
                    .accessibilityIdentifier("workspace.send.\(recipient)").help(sendHelp)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(HubDesign.canvas, in: RoundedRectangle(cornerRadius: HubDesign.radiusLG, style: .continuous))
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: HubDesign.radiusLG, style: .continuous)
                    .strokeBorder(HubDesign.accentFill, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .onKeyPress(.return, phases: .down) { press in
            guard focused && press.modifiers == .command else { return .ignored }
            if canSend { send() }
            return .handled
        }
        .onAppear { loadDraft() }
        .onReceive(NotificationCenter.default.publisher(for: .workspaceDraftDidChange)) { note in
            guard note.userInfo?["task"] as? String == task.id,
                  note.userInfo?["recipient"] as? String == recipient else { return }
            loadDraft()
        }
        .onChange(of: text) { _, _ in
            guard ready else { return }
            NotificationCenter.default.post(name: .workspaceDraftDidChange, object: nil,
                                            userInfo: ["task": task.id, "recipient": recipient])
        }
        .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 12)
    }

    private var sendHelp: String {
        if task.isArchived { return "从历史中恢复任务后可以继续协作。" }
        if task.state == .cancelled { return "任务已取消。" }
        if task.state == .completed { return "需要继续工作时，可在任务操作中修订需求。" }
        return "发送给\(WorkspaceRole.title(recipient))（⌘↩）"
    }

    private var canSend: Bool {
        ready && !task.isArchived && task.state != .cancelled && task.state != .completed &&
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func loadDraft() {
        do {
            guard let store = hub.store else { throw WorkspaceIssue.unavailable("任务数据库未连接。") }
            text = try store.draft(taskID: task.id, recipient: recipient)
            ready = true
        } catch { ready = false; hub.showError(error) }
    }

    private func send() {
        guard canSend, let store = hub.store else { return }
        var message = HubMessage(taskID: task.id, sender: "user", recipient: recipient,
                                 text: text, requirementRevision: task.requirementRevision)
        if recipient != "task" {
            if let item = WorkspaceRole.currentItem(role, task: task) {
                message.itemID = item.id
                message.sessionID = task.attempts.last(where: {
                    $0.itemID == item.id && $0.requirementRevision == task.requirementRevision && $0.state.isActive
                })?.providerSessionID
            }
        }
        do {
            try store.saveMessage(message, clearDraft: true)
            text = ""
            hub.refresh()
        } catch { hub.showError(error) }
    }
}

private extension Notification.Name {
    static let workspaceDraftDidChange = Notification.Name("AgentHub.WorkspaceDraftDidChange")
}

/// How full the model's context is. Codex is read live from its session log; Antigravity reports per step.
struct AttemptContextGauge: View {
    let attempt: HubAttempt

    var body: some View {
        if attempt.state.isActive, attempt.provider == .codex, let session = attempt.providerSessionID {
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                gauge(CodexSessionLog.snapshot(threadID: session)?.context ?? attempt.context)
            }
        } else {
            gauge(attempt.context)
        }
    }

    @ViewBuilder private func gauge(_ use: ContextUse?) -> some View {
        if let use {
            HStack(spacing: 5) {
                if let fraction = use.fraction {
                    Capsule().fill(HubDesign.fill).frame(width: 34, height: 4)
                        .overlay(alignment: .leading) {
                            Capsule().fill(fraction >= 0.8 ? HubDesign.amber : HubDesign.muted)
                                .frame(width: max(2, 34 * min(1, fraction)), height: 4)
                        }
                }
                Text(HubPresentation.tokens(use.usedTokens) + (use.windowTokens.map { " / " + HubPresentation.tokens($0) } ?? ""))
            }
            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            .help(HubPresentation.context(use))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(HubPresentation.context(use))
            .accessibilityIdentifier("workspace.context")
        }
    }
}

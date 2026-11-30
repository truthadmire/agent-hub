import SwiftUI
import HubKit

struct WorkspaceView: View {
    let taskID: String
    @EnvironmentObject private var hub: HubController

    var body: some View {
        if let task = hub.tasks.first(where: { $0.id == taskID }) {
            WorkspaceDetail(task: task).id(taskID)
        } else {
            WorkspaceEmpty(icon: "tray", title: "任务不可用", detail: "请返回看板，重新选择任务。")
        }
    }
}

private struct WorkspaceDetail: View {
    let task: HubTask
    @EnvironmentObject private var hub: HubController
    @AppStorage private var tab: String
    @AppStorage private var doublePane: Bool
    @AppStorage private var left: String
    @AppStorage private var right: String
    @AppStorage private var selectedPane: Int
    @AppStorage private var splitRatio: Double
    @AppStorage("workspace.showProgress") private var showProgress = true
    @AppStorage("settingsSection") private var settingsSection = "connections"
    @Environment(\.openSettings) private var openSettings
    @State private var modal: WorkspaceModal?
    @State private var confirmCancel = false
    @State private var busy = false
    @GestureState private var dragDistance: CGFloat = 0

    init(task: HubTask) {
        self.task = task
        let prefix = "workspace.\(task.id)."
        _tab = AppStorage(wrappedValue: "collaboration", prefix + "tab")
        _left = AppStorage(wrappedValue: "", prefix + "left")
        _right = AppStorage(wrappedValue: "", prefix + "right")
        _selectedPane = AppStorage(wrappedValue: 0, prefix + "activePane")
        _doublePane = AppStorage(wrappedValue: true, prefix + "doublePane")
        _splitRatio = AppStorage(wrappedValue: 0.5, prefix + "splitRatio")
    }

    private var roles: [String] { WorkspaceRole.roles(in: task) }
    private var leftRole: String {
        if roles.contains(left) { return left }
        return roles.contains("frontend") ? "frontend" : roles.first ?? "lead"
    }
    private var rightRole: String {
        if roles.contains(right) && right != leftRole { return right }
        if roles.contains("backend") && leftRole != "backend" { return "backend" }
        return roles.first(where: { $0 != leftRole }) ?? leftRole
    }

    var body: some View {
        GeometryReader { geometry in
            let narrow = geometry.size.width < 675
            let progressFits = geometry.size.width >= 860
            let progress = progressFits && showProgress
            let paneArea = geometry.size.width - (progress ? Self.progressWidth + 1 : 0)
            let both = paneArea >= 560 && doublePane && roles.count > 1
            let focus = hub.readingFocus && tab == "results"
            VStack(alignment: .leading, spacing: 0) {
              if !focus {
                header(narrow: narrow, progressFits: progressFits, progress: progress, both: both, paneArea: paneArea)
                if task.state == .needsUser && !task.isArchived {
                    WorkspaceAttentionCard(task: task, busy: busy, perform: handle)
                        .padding(.horizontal, narrow ? 12 : 18).padding(.bottom, 12)
                }
                Rectangle().fill(HubDesign.hairline).frame(height: 0.5)
              }
                if tab == "results" {
                    ResultView(task: task)
                } else if tab == "flow" {
                    WorkflowFlowTab(task: task)
                } else {
                  HStack(spacing: 0) {
                    if progress {
                        WorkspaceProgressList(task: task, visibleRoles: Set(both ? [leftRole, rightRole] : [roles.count > 1 && selectedPane == 1 ? rightRole : leftRole]),
                                              showRole: { show($0, both: both) }, showResults: { tab = "results" })
                            .frame(width: Self.progressWidth)
                        Divider()
                    }
                    if both {
                        let usable = max(1, paneArea - 9)
                        let leading = min(usable - 260, max(260, usable * splitRatio + dragDistance))
                        HStack(spacing: 0) {
                            pane(0).frame(width: leading)
                            Rectangle().fill(HubDesign.canvas).overlay { Rectangle().fill(HubDesign.hairline).frame(width: 0.5) }
                            .frame(width: 9).contentShape(Rectangle())
                            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                            .gesture(DragGesture().updating($dragDistance) { value, state, _ in
                                state = value.translation.width
                            }.onEnded { value in
                                splitRatio = min(1 - 260 / usable, max(260 / usable, splitRatio + value.translation.width / usable))
                            })
                            .accessibilityLabel("调整面板宽度")
                            .accessibilityAdjustableAction { direction in
                                splitRatio = min(1 - 260 / usable, max(260 / usable, splitRatio + (direction == .increment ? 0.05 : -0.05)))
                            }
                            pane(1)
                        }
                    } else {
                        pane(roles.count > 1 ? selectedPane : 0)
                    }
                  }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(HubDesign.canvas)
        }
        .sheet(item: $modal) { modal in WorkspaceSheet(taskID: task.id, modal: modal) }
        .alert("取消这个任务？", isPresented: $confirmCancel) {
            Button("保留任务", role: .cancel) {}
            Button("取消任务", role: .destructive) { run(.cancel) }
        } message: { Text("调度器将停止派发工作并结束正在执行的尝试。已有修改和记录可在成果页查看。") }
    }

    private func header(narrow: Bool, progressFits: Bool, progress: Bool, both: Bool, paneArea: CGFloat) -> some View {
        let tabs = HubSegments(items: [("collaboration", "协作"), ("flow", "流程"), ("results", "成果与验证")], selection: tab) { tab = $0 }
        let tools = HStack(spacing: 12) {
            if tab == "collaboration" { viewTools(progressFits: progressFits, progress: progress, both: both, paneArea: paneArea) }
            controls
        }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                title.frame(minWidth: 220, idealWidth: 320, maxWidth: .infinity, alignment: .leading)
                tabs
                tools.frame(maxWidth: .infinity, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 10) {
                title
                HStack { tabs; Spacer(minLength: 8); tools }
            }
        }
        .padding(.horizontal, narrow ? 12 : 18).padding(.top, 12).padding(.bottom, 12)
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(task.title).font(.system(size: 21, weight: .semibold)).tracking(0.2).foregroundStyle(HubDesign.ink)
                    .lineLimit(1).truncationMode(.tail).help(task.title).accessibilityAddTraits(.isHeader)
                    .layoutPriority(1)
                HubStateBadge(state: task.state, detail: task.state == .running ? phaseDetail : nil).fixedSize()
            }
            if task.goal != task.title {
                Text(task.goal).font(.callout).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(.secondary).help(task.goal)
            }
        }
    }

    /// The running item's own name says more than the phase alone.
    private var phaseDetail: String {
        if let item = task.plan?.items.first(where: { $0.state == .running }) {
            if item.id.hasPrefix("review-") { return "审查中" }
            if item.id.hasPrefix("revise-") { return "按审查意见修改" }
        }
        return HubDesign.phaseTitle(task.phase)
    }

    @ViewBuilder private func viewTools(progressFits: Bool, progress: Bool, both: Bool, paneArea: CGFloat) -> some View {
        if roles.count > 1 && !both {
            Picker("当前面板", selection: $selectedPane) {
                Text(WorkspaceRole.title(leftRole)).tag(0)
                Text(WorkspaceRole.title(rightRole)).tag(1)
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize().controlSize(.small)
            .accessibilityLabel("切换当前角色面板")
        }
        HStack(spacing: 2) {
            if progressFits {
                toolButton("sidebar.left", on: showProgress, label: showProgress ? "隐藏进度" : "显示进度") { showProgress.toggle() }
            }
            if roles.count > 1 && paneArea >= 560 {
                toolButton("rectangle.split.2x1", on: doublePane,
                           label: doublePane ? "使用单面板" : "并排查看两个角色") { doublePane.toggle() }
            }
        }
    }

    private func toolButton(_ symbol: String, on: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13))
                .foregroundStyle(on ? HubDesign.ink : HubDesign.muted)
                .frame(width: 26, height: 22)
                .background(on ? HubDesign.fill : .clear, in: RoundedRectangle(cornerRadius: HubDesign.radiusXS, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            switch task.state {
            case .queued: Button { run(.start) } label: { Label("开始任务", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
            case .running: Button { run(.pause) } label: { Label("暂停", systemImage: "pause.fill") }
            case .pausing: Label("正在暂停", systemImage: "hourglass").font(.caption).foregroundStyle(.secondary)
            case .paused: Button { run(.resume) } label: { Label("继续", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
            case .needsUser, .completed, .cancelled: EmptyView()
            }
            Menu {
                Button("查看分工与团队…") { modal = .team }
                Button("查看计划与依赖…") { modal = .plan }
                Divider()
                Button("修订任务需求…") { modal = .revision }.disabled(task.isArchived || task.state == .cancelled)
                Button("记录共享决策…") { modal = .decision }.disabled(task.isArchived || task.state == .cancelled)
                if task.state != .completed && task.state != .cancelled {
                    Divider()
                    Button("取消任务…", role: .destructive) { confirmCancel = true }
                }
            } label: { Image(systemName: "ellipsis.circle").font(.system(size: 15)) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("任务操作").accessibilityLabel("任务操作")
        }.controlSize(.regular).fixedSize().disabled(busy)
    }

    static let progressWidth: CGFloat = 264

    /// Brings a role into view: focus the pane already showing it, otherwise replace the focused pane.
    private func show(_ role: String, both: Bool) {
        if role == leftRole { selectedPane = 0; return }
        if role == rightRole && roles.count > 1 { selectedPane = 1; return }
        let index = both ? 0 : (roles.count > 1 ? selectedPane : 0)
        if index == 0 { left = role } else { right = role }
    }

    private func handle(_ action: AttentionAction) {
        switch action {
        case .resume: run(.resume)
        case .settings(let section, _): settingsSection = section; openSettings()
        case .results: tab = "results"
        case .revise: modal = .revision
        case .showRole(let role): tab = "collaboration"; show(role, both: doublePane)
        case .openWorktree, .revealWorktree:
            guard let path = task.workspace?.path else { hub.errorMessage = "任务工作树尚未建立。"; return }
            let url = URL(fileURLWithPath: path)
            Task { @MainActor in
                do {
                    if action == .openWorktree { try await ResultFileAction.openEditor(url) } else { try ResultFileAction.reveal(url) }
                } catch { hub.showError(error) }
            }
        }
    }

    private func run(_ action: TaskAction) {
        guard !busy else { return }
        busy = true
        let id = task.id
        Task { @MainActor in
            defer { busy = false }
            do { try await hub.perform(action, taskID: id) } catch { hub.showError(error) }
        }
    }

    private func pane(_ index: Int) -> some View {
        let role = index == 0 ? leftRole : rightRole
        return WorkspacePane(task: task, role: role, roles: roles, select: { newRole in
            let oldLeft = leftRole
            let oldRight = rightRole
            if index == 0 {
                if newRole == oldRight { right = oldLeft }
                left = newRole
            } else {
                if newRole == oldLeft { left = oldRight }
                right = newRole
            }
        })
        .id(task.id + "/" + role)
    }
}

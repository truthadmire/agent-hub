import AppKit
import HubKit
import HubProviders
import SwiftUI

enum BoardDestination: String { case board, history }
private enum BoardSheet: String, Identifiable {
    case create, jump
    var id: Self { self }
}

struct BoardRoot: View {
    @EnvironmentObject private var hub: HubController
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settingsSection") private var settingsSection = "connections"
    @SceneStorage("board.destination") private var destination = BoardDestination.board.rawValue
    @SceneStorage("board.search") private var query = ""
    @SceneStorage("board.state") private var stateFilter = ""
    @SceneStorage("board.provider") private var providerFilter = ""
    @State private var visibility = NavigationSplitViewVisibility.automatic
    @State private var sheet: BoardSheet?
    @State private var importing = false

    private var project: HubProject? { hub.projects.first { $0.id == hub.selectedProjectID } }
    private var projectTasks: [HubTaskSummary] { hub.tasks.filter { $0.projectID == project?.id } }
    private var openTask: HubTaskSummary? { hub.selectedTaskID.flatMap { hub.taskList[$0] } }
    private var showingHistory: Bool { destination == BoardDestination.history.rawValue }

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            taskColumn.modifier(ClarityControls()).navigationSplitViewColumnWidth(min: 260, ideal: 310, max: 420)
        } detail: {
            Group {
                if project == nil {
                    BoardWelcome(importing: importing, importProject: { chooseDirectory(.open) },
                                 newProject: { chooseDirectory(.initialize) }, connections: showConnections)
                } else if let selected = hub.selectedTaskID {
                    WorkspaceView(taskID: selected).id(selected)
                } else {
                    ContentUnavailableView {
                        Label(projectTasks.isEmpty ? "还没有任务" : "选择一个任务", systemImage: "square.stack")
                    } description: {
                        Text(projectTasks.isEmpty ? "新建任务后，这里会显示计划进度、各角色的输出和成果。" : "在左侧列表中选择任务，查看进度、输出和成果。")
                    } actions: {
                        Button("新建任务…") { sheet = .create }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(HubDesign.surface)
            .modifier(ClarityControls()) // Inside the toolbar, whose buttons keep the system's look.
            .toolbarBackground(HubDesign.canvas, for: .windowToolbar)
            .toolbarBackground(.visible, for: .windowToolbar)
            .navigationTitle(openTask?.title ?? project?.name ?? "Agent Hub")
            .navigationSubtitle(subtitle)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { sheet = .jump } label: { Label("快速跳转", systemImage: "magnifyingglass") }
                        .help("快速跳转（⌘K）")
                    if project != nil {
                        Button { sheet = .create } label: { Label("新建任务", systemImage: "plus") }
                            .help("新建任务（⌘N）").accessibilityIdentifier("board.newTask")
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: hub.readingFocus) { _, focus in
            withAnimation(.easeInOut(duration: 0.2)) { visibility = focus ? .detailOnly : .automatic }
        }
        .onChange(of: destination) { _, value in
            if value == BoardDestination.board.rawValue && stateFilter == TaskState.cancelled.rawValue { stateFilter = "" }
        }
        .frame(minWidth: 650, minHeight: 495)
        .focusedSceneValue(\.boardMenu, sheet == nil ? BoardMenuActions(newTask: { sheet = .create },
            importProject: { chooseDirectory(.open) }, quickJump: { sheet = .jump }, canCreateTask: project != nil) : nil)
        .sheet(item: $sheet) { item in
          Group {
            switch item {
            case .create:
                if let project {
                    BoardNewTask(project: project) { task, start in
                        sheet = nil
                        destination = BoardDestination.board.rawValue
                        hub.selectedTaskID = task.id
                        if start { Task { await handle { try await hub.perform(.start, taskID: task.id) } } }
                    }
                }
            case .jump:
                BoardQuickJump { projectID, taskID in
                    sheet = nil
                    selectProject(projectID)
                    if let taskID { hub.selectedTaskID = taskID }
                }
            }
          }.modifier(ClarityControls())
        }
        .alert("操作未完成", isPresented: Binding(get: { hub.errorMessage != nil && sheet == nil }, set: { if !$0 { hub.errorMessage = nil } })) {
            Button("好") { hub.errorMessage = nil }
        } message: { Text(hub.errorMessage ?? "") }
    }

    private var subtitle: String {
        guard let project else { return "" }
        return [openTask == nil ? nil : project.name, project.branch, project.isDirty ? "有未提交更改" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    private var taskColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            projectMenu.padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8)
            if let project {
                HStack {
                    HubSegments(items: [(BoardDestination.board.rawValue, "任务"), (BoardDestination.history.rawValue, "历史归档")],
                                selection: destination) { destination = $0 }
                    Spacer()
                }.padding(.horizontal, 12)
                    .accessibilityElement(children: .contain).accessibilityLabel("切换任务或历史归档")
                BoardTaskList(project: project, tasks: projectTasks, history: showingHistory,
                              selectedTaskID: hub.selectedTaskID, query: $query,
                              stateFilter: $stateFilter, providerFilter: $providerFilter,
                              create: { sheet = .create }, open: { hub.selectedTaskID = $0.id },
                              relocate: { chooseDirectory(.relocate(project.id)) })
                    .id(project.id)
            } else {
                Text("导入项目后，任务会列在这里。").font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.top, 8)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(HubDesign.canvas.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                if !quotaBadges.isEmpty {
                    // Remaining account quota, one entry per subscription connection.
                    HStack(spacing: 10) {
                        ForEach(quotaBadges, id: \.0) { name, quota in
                            Text("\(name) " + HubPresentation.quotaLeft(quota)).monospacedDigit().lineLimit(1)
                                .foregroundStyle(quota.limitReached || quota.usedPercent >= 90 ? HubDesign.amber : .secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.caption)
                    .padding(.horizontal, 14).padding(.top, 8)
                    .help([ProviderID.codex, .antigravity].compactMap { id in hub.quota(id).map { "\(id.displayName)：" + HubPresentation.quota($0) } }.joined(separator: "\n"))
                    .accessibilityIdentifier("board.quota")
                }
                HStack {
                    SettingsLink { Label("设置", systemImage: "gearshape") }
                        .buttonStyle(.plain).help("设置（⌘,）")
                    Spacer()
                    Button(action: showConnections) {
                        HStack(spacing: 5) {
                            Circle().fill(readyCount > 0 ? HubDesign.green : HubDesign.faint).frame(width: 6, height: 6)
                            Text("已连接 \(readyCount)/\(ProviderID.allCases.count)").monospacedDigit()
                        }
                    }.buttonStyle(.plain)
                        .help("已配置 \(readyCount) 个编码工具，打开连接设置")
                        .accessibilityIdentifier("board.connections")
                }
                .font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
    }

    private func waiting(in projectID: String) -> Int {
        hub.tasks.filter { $0.projectID == projectID && $0.state == .needsUser && !$0.isArchived }.count
    }

    /// Projects are switched less often than tasks, so they live in one menu above the list.
    private var projectMenu: some View {
        let othersWaiting = hub.projects.filter { $0.id != project?.id }.map { waiting(in: $0.id) }.reduce(0, +)
        return Menu {
            if !hub.projects.isEmpty {
                Section("切换项目") {
                    ForEach(hub.projects) { item in
                        let count = waiting(in: item.id)
                        Button { selectProject(item.id) } label: {
                            let title = item.name + (count > 0 ? "（\(count) 项需要你）" : "")
                            if item.id == project?.id { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                    }
                }
            }
            Button("导入 Git 项目…") { chooseDirectory(.open) }
            Button("新建 Git 项目…") { chooseDirectory(.initialize) }
            if let project {
                Divider()
                Menu("工作模式") { WorkModePicker(projectID: project.id, inline: true) }
                Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.path)]) }
                Button("重新定位项目…") { chooseDirectory(.relocate(project.id)) }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(HubDesign.muted)
                Text(project?.name ?? "选择项目").font(.headline).lineLimit(1)
                if othersWaiting > 0 {
                    Circle().fill(HubDesign.amber).frame(width: 7, height: 7)
                        .help("其他项目有 \(othersWaiting) 项任务需要你处理")
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(HubDesign.ink)
        .accessibilityLabel("当前项目：" + (project?.name ?? "无") + "，切换或添加项目")
        .help(project?.path ?? "导入一个 Git 项目")
    }

    private var readyCount: Int { hub.connections.values.filter(\.configured).count }

    /// Remaining quota per subscription connection. Antigravity shows its Gemini group, the one automatic plans use.
    private var quotaBadges: [(String, ProviderQuota)] {
        [ProviderID.codex, .antigravity].compactMap { id in hub.quota(id).map { (id.displayName, $0.scoped(toModel: nil)) } }
    }

    private func showConnections() { settingsSection = "connections"; openSettings() }

    private func selectProject(_ id: String) {
        if hub.selectedProjectID != id { query = ""; stateFilter = ""; providerFilter = "" }
        hub.selectedTaskID = nil
        if hub.selectedProjectID != id { destination = BoardDestination.board.rawValue }
        hub.selectedProjectID = id
    }

    private enum DirectoryAction { case open, initialize, relocate(String) }

    private func chooseDirectory(_ action: DirectoryAction) {
        guard !importing else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        switch action {
        case .open:
            panel.title = "导入本地 Git 项目"
            panel.prompt = "导入项目"
            panel.message = "选择仓库根目录。Agent Hub 将读取 Git 状态和项目配置。"
        case .initialize:
            panel.title = "新建 Git 项目"
            panel.canCreateDirectories = true
            panel.prompt = "初始化 Git"
            panel.message = "选择一个空目录，或使用“新建文件夹”创建目录。Agent Hub 将在所选目录初始化 Git 仓库。"
        case .relocate:
            panel.title = "重新定位已有项目"
            panel.prompt = "使用此位置"
            panel.message = "选择项目移动后的仓库根目录。"
        }
        let complete: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            importing = true
            Task { @MainActor in
                defer { importing = false }
                await handle {
                    switch action {
                    case .open: selectProject(try await hub.importProject(at: url, initialize: false).id)
                    case .initialize: selectProject(try await hub.importProject(at: url, initialize: true).id)
                    case .relocate(let id): try await hub.relocateProject(projectID: id, at: url); selectProject(id)
                    }
                }
            }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: complete) }
        else { panel.begin(completionHandler: complete) }
    }

    @MainActor private func handle(_ action: () async throws -> Void) async {
        do { try await action() } catch { hub.errorMessage = error.localizedDescription }
    }
}

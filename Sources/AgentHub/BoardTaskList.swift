import AppKit
import HubKit
import HubProviders
import SwiftUI

/// Task state is driven by execution, so tasks are grouped by what they need, most urgent first,
/// rather than laid out as draggable kanban lanes.
enum BoardGroup: String, CaseIterable, Identifiable {
    case attention, active, queued, done
    var id: Self { self }
    var title: String {
        switch self { case .attention: return "需要你"; case .active: return "进行中"; case .queued: return "待开始"; case .done: return "已完成" }
    }
    func includes(_ state: TaskState) -> Bool {
        switch self {
        case .attention: return state == .needsUser
        case .active: return [.running, .pausing, .paused].contains(state)
        case .queued: return state == .queued
        case .done: return state == .completed
        }
    }
}

struct BoardTaskList: View {
    var project: HubProject
    var tasks: [HubTaskSummary]
    var history: Bool
    var selectedTaskID: String?
    @Binding var query: String
    @Binding var stateFilter: String
    @Binding var providerFilter: String
    let create: () -> Void
    let open: (HubTaskSummary) -> Void
    let relocate: () -> Void
    @State private var missingDirectory = false
    @FocusState private var searching: Bool

    private var scoped: [HubTaskSummary] { tasks.filter { history == ($0.isArchived || $0.state == .cancelled) } }
    private var filtered: [HubTaskSummary] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return scoped.filter { task in
            (key.isEmpty || [task.title, task.goal, task.summary, task.attentionReason.map(HubPresentation.attentionTitle) ?? ""].contains { $0.localizedCaseInsensitiveContains(key) })
            && (stateFilter.isEmpty || task.state.rawValue == stateFilter)
            && (providerFilter.isEmpty || task.providers.contains { $0.rawValue == providerFilter })
        }
    }
    private var hasFilters: Bool { !query.isEmpty || !stateFilter.isEmpty || !providerFilter.isEmpty }

    var body: some View {
        let items = filtered
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if missingDirectory {
                    HStack(alignment: .firstTextBaseline) {
                        Label("项目目录不可用", systemImage: "exclamationmark.triangle.fill").foregroundStyle(HubDesign.amber)
                        Spacer()
                        Button("重新定位…", action: relocate).controlSize(.small)
                    }.font(.callout)
                }
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.callout).foregroundStyle(HubDesign.muted).accessibilityHidden(true)
                    TextField("搜索任务", text: $query, prompt: Text("搜索任务"))
                        .textFieldStyle(.plain).focused($searching).accessibilityLabel("搜索任务")
                    filterMenu
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(HubDesign.fill, in: RoundedRectangle(cornerRadius: HubDesign.radiusSM, style: .continuous))
                .overlay {
                    if searching {
                        RoundedRectangle(cornerRadius: HubDesign.radiusSM, style: .continuous)
                            .strokeBorder(HubDesign.accentFill, lineWidth: 2).allowsHitTesting(false)
                    }
                }
            }.padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
            if hasFilters && items.isEmpty {
                ContentUnavailableView {
                    Label("没有匹配的任务", systemImage: "magnifyingglass")
                } actions: { Button("清除筛选", action: clearFilters) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty && history {
                ContentUnavailableView("历史记录为空", systemImage: "archivebox", description: Text("已取消和归档的任务会显示在这里。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                ContentUnavailableView {
                    Label("还没有任务", systemImage: "square.stack")
                } description: {
                    Text("描述一个开发目标。Agent Hub 会规划分工、在隔离的工作树中执行，并运行项目检查。")
                } actions: {
                    Button("新建任务…", action: create).buttonStyle(.hubPrimary)
                        .accessibilityIdentifier("board.createTask")
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if history {
                            ForEach(items.sorted { $0.updatedAt > $1.updatedAt }) { card($0) }
                        } else {
                            // One flat ForEach: a card that changes group moves within it. With a nested
                            // ForEach per group, LazyVStack kept the card it had built under the old group.
                            ForEach(rows(items)) { row in
                                switch row {
                                case .header(let group, let members): header(group, members)
                                case .card(let task): card(task)
                                }
                            }
                        }
                    }.padding(.horizontal, 10).padding(.bottom, 12)
                }
            }
        }
        .onAppear { checkDirectory() }
        .onChange(of: project.path) { _, _ in checkDirectory() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in checkDirectory() }
    }

    enum Row: Identifiable {
        case header(BoardGroup, [HubTaskSummary])
        case card(HubTaskSummary)
        var id: String {
            switch self {
            case .header(let group, _): return "group/" + group.rawValue
            case .card(let task): return task.id
            }
        }
    }

    private func rows(_ items: [HubTaskSummary]) -> [Row] {
        BoardGroup.allCases.flatMap { group -> [Row] in
            let members = sorted(items.filter { group.includes($0.state) }, in: group)
            return members.isEmpty ? [] : [.header(group, members)] + members.map(Row.card)
        }
    }

    private func card(_ task: HubTaskSummary) -> some View {
        BoardTaskCard(task: task, open: { open(task) }, selected: task.id == selectedTaskID, grouped: !history)
    }

    private func header(_ group: BoardGroup, _ members: [HubTaskSummary]) -> some View {
        HStack(spacing: 6) {
            Text(group.title).font(.subheadline.weight(.semibold))
                .foregroundStyle(group == .attention ? HubDesign.amber : HubDesign.muted)
            Text("\(members.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.tertiary)
            if group == .active, members.contains(where: { $0.state == .paused || $0.state == .pausing }) {
                Text("· 暂停 \(members.filter { $0.state == .paused || $0.state == .pausing }.count)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var filterMenu: some View {
        Menu {
            Picker("状态", selection: $stateFilter) {
                Text("全部状态").tag("")
                ForEach(TaskState.allCases.filter { history || $0 != .cancelled }, id: \.self) { state in
                    Text(HubDesign.stateTitle(state)).tag(state.rawValue)
                }
            }
            Picker("工具", selection: $providerFilter) {
                Text("全部工具").tag("")
                ForEach(ProviderID.allCases, id: \.self) { id in Text(id.displayName).tag(id.rawValue) }
            }
            if hasFilters { Divider(); Button("清除筛选", action: clearFilters) }
        } label: {
            Image(systemName: stateFilter.isEmpty && providerFilter.isEmpty
                  ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .tint(stateFilter.isEmpty && providerFilter.isEmpty ? HubDesign.muted : HubDesign.accent)
        .help("按状态或工具筛选").accessibilityLabel("筛选任务")
    }

    private func clearFilters() { query = ""; stateFilter = ""; providerFilter = "" }

    private func checkDirectory() {
        let path = project.path
        Task {
            let exists = await Task.detached { FileManager.default.fileExists(atPath: path) }.value
            if project.path == path { missingDirectory = !exists }
        }
    }

    private func sorted(_ items: [HubTaskSummary], in group: BoardGroup) -> [HubTaskSummary] {
        items.sorted {
            if group == .queued && $0.priority != $1.priority { return $0.priority > $1.priority }
            return $0.updatedAt > $1.updatedAt
        }
    }
}

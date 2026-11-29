import AppKit
import SwiftUI
import HubKit
import HubProviders
import HubGit

struct ResultView: View {
    let task: HubTask
    @EnvironmentObject private var hub: HubController
    @State private var snapshot: ResultSnapshot?
    @State private var error: String?
    @State private var refreshID = 0
    @State private var working = false
    @State private var adopt = false
    @State private var previewURL: URL?
    @State private var feedback: String?
    @State private var fetching = false

    private var version: String {
        [task.id, task.workspace?.path ?? "", task.workspace?.snapshot ?? "", task.state.rawValue,
         task.phase.rawValue, String(task.requirementRevision), String(task.verifications.count),
         String(refreshID)].joined(separator: "|")
    }

    @AppStorage private var section: String

    init(task: HubTask) {
        self.task = task
        _section = AppStorage(wrappedValue: "", "workspace.\(task.id).resultSection")
    }

    private var setting: WorkMode { hub.workMode(projectID: task.projectID) }
    private var mode: WorkMode { setting.resolved(changedFiles: snapshot?.files ?? []) }

    private var reviews: [HubReview] { (task.reviews ?? []).filter { $0.requirementRevision == task.requirementRevision } }

    /// Sections per mode, most useful first. Writing starts from the finished text, code from the diff.
    private var sections: [(id: String, title: String)] {
        let count = snapshot.map { " \($0.files.count)" } ?? ""
        let open = task.reviewIssues.filter { $0.status == .open && $0.issue.severity != .nit }.count
        let review: [(id: String, title: String)] = reviews.isEmpty ? [] : [("review", "审查" + (open > 0 ? " \(open)" : ""))]
        switch mode {
        case .text: return [("document", "文稿" + count)] + review + [("checks", "验证"), ("history", "记录")]
        default: return [("changes", "改动" + count)] + review + [("checks", "验证"), ("outputs", "预览与产物"), ("history", "记录")]
        }
    }

    private var currentSection: String {
        sections.contains(where: { $0.id == section }) ? section : sections[0].id
    }

    private var checks: [HubVerification] {
        ResultVerification.current(task: task, commit: snapshot.flatMap { $0.pending.isEmpty ? $0.head : nil })
    }

    var body: some View {
        VStack(spacing: 0) {
            if !hub.readingFocus {
                summary.padding(.horizontal, 18).padding(.vertical, 10)
                Rectangle().fill(HubDesign.hairline).frame(height: 0.5)
            }
            switch currentSection {
            case "document":
                if let snapshot, let service = hub.git {
                    ResultDocuments(snapshot: snapshot, service: service, task: task)
                } else { scroll { unavailable } }
            case "review":
                ResultReviews(task: task)
            case "checks":
                scroll { ResultVerification(task: task, commit: snapshot.flatMap { $0.pending.isEmpty ? $0.head : nil }) }
            case "outputs":
                scroll {
                    if let snapshot { outputs(snapshot) }
                    else { unavailable }
                }
            case "history":
                scroll {
                    if let snapshot { repository(snapshot) }
                    ResultHistory(task: task)
                }
            default:
                if let snapshot, let service = hub.git {
                    ResultChanges(snapshot: snapshot, service: service)
                } else { scroll { unavailable } }
            }
        }
        .task(id: version) { await load() }
        .task(id: task.id) {
            while !Task.isCancelled {
                previewURL = await PreviewManager.shared.url(for: task.id)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        .alert("将成果采用到原项目？", isPresented: $adopt, presenting: snapshot) { value in
            Button("返回检查", role: .cancel) {}
            Button("采用这个提交") { adoptResult(value) }
        } message: { value in
            let branch = value.workspace.project.branch ?? "分离的 HEAD"
            Text("原项目 \(branch) 将快进到 \(value.head.prefix(12))。这一步会改动原项目的分支，任务分支本身保留。当前任务\(HubDesign.stateTitle(task.state))。")
        }
    }

    private var sectionPicker: some View {
        HubSegments(items: sections, selection: currentSection) { section = $0 }
    }

    private func scroll<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) { content() }
                .padding(.horizontal, 24).padding(.vertical, 20)
                .frame(maxWidth: 940, alignment: .leading).frame(maxWidth: .infinity)
        }
        .background(HubDesign.canvas)
    }

    @ViewBuilder private var unavailable: some View {
        if let error {
            WorkspaceEmpty(icon: "exclamationmark.triangle", title: "无法读取成果", detail: error)
        } else if task.workspace == nil {
            WorkspaceEmpty(icon: "point.3.connected.trianglepath.dotted", title: "任务尚未建立成果分支",
                           detail: "开始执行后，这里会显示任务分支上的改动。")
        } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
    }

    // MARK: Summary: is it verified, can it be adopted

    private var summary: some View {
        let actions = HStack(spacing: 8) {
            if fetching || working { ProgressView().controlSize(.small) }
            if let snapshot {
                moreMenu(snapshot)
                Button("采用成果…") { adopt = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(working || !snapshot.adoptionBlockers(task: task).isEmpty)
                    .help(snapshot.adoptionBlockers(task: task).joined(separator: "；"))
            } else {
                Button { refreshID += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("刷新").disabled(fetching)
            }
        }.controlSize(.regular).fixedSize()
        let status = VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) { verdict }
            if let feedback {
                Text(feedback).font(.caption).foregroundStyle(HubDesign.green).lineLimit(1).textSelection(.enabled)
            } else if let snapshot { adoption(snapshot) }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                status.frame(minWidth: 220, idealWidth: 300, maxWidth: .infinity, alignment: .leading)
                sectionPicker
                actions.frame(minWidth: 120, idealWidth: 300, maxWidth: .infinity, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack { status; Spacer(minLength: 8); actions }
                sectionPicker
            }
        }
    }

    @ViewBuilder private var verdict: some View {
        let checks = checks
        let failed = checks.filter { $0.required && [.failed, .blocked].contains($0.state) }
        let open = checks.filter { $0.required && ![.passed, .waived, .notApplicable, .failed, .blocked].contains($0.state) }
        let passed = checks.filter { [.passed, .waived, .notApplicable].contains($0.state) }
        let (icon, text, color): (String, String, Color) = {
            if snapshot?.pending.isEmpty == false { return ("pencil.circle", "任务工作树有未提交的更改，需要重新验证", HubDesign.amber) }
            if checks.isEmpty {
                return mode == .text ? ("doc.text", "请阅读成稿并确认", HubDesign.muted) : ("circle.dashed", "当前提交还没有验证记录", HubDesign.muted)
            }
            if task.state == .running { return ("hourglass", "正在验证或修改", HubDesign.activity) }
            if !failed.isEmpty { return ("xmark.circle.fill", "\(failed.count) 项必需检查未通过", HubDesign.red) }
            if !open.isEmpty { return ("exclamationmark.circle.fill", "\(open.count) 项验收待你确认", HubDesign.amber) }
            return ("checkmark.circle.fill", "验证通过 \(passed.count)/\(checks.count)", HubDesign.green)
        }()
        Button { section = checks.isEmpty && mode == .text ? sections[0].id : "checks" } label: {
            Label(text, systemImage: icon).font(.headline).foregroundStyle(color)
        }.buttonStyle(.plain).help("查看验证详情")
        if checks.contains(where: { $0.state == .waived }) {
            HubPill(text: "含豁免项", color: HubDesign.muted)
        }
        if let last = reviews.last {
            Button { section = "review" } label: {
                HStack(spacing: 4) {
                    ProviderAvatar(provider: last.reviewerProvider, size: 16)
                    Text("审查\(HubDesign.verdictTitle(last.effective)) · \(reviews.count) 轮").font(.caption.weight(.medium))
                }
                .padding(.leading, 2).padding(.trailing, 8).padding(.vertical, 2)
                .foregroundStyle(HubDesign.verdictColor(last.effective))
                .background(HubDesign.verdictColor(last.effective).opacity(0.1), in: Capsule())
            }.buttonStyle(.plain).help("查看交叉审查")
        }
        if let plan = task.strategy {
            HubPill(text: (plan.source == .auto ? "自动方案" : "手动方案") + " · " + plan.summary, color: HubDesign.muted)
                .help(strategyDetail(plan))
                .accessibilityIdentifier("result.strategy")
        }
    }

    /// The plan's reasons next to what the task actually spent, for calibrating the rules afterwards.
    private func strategyDetail(_ plan: HubStrategy) -> String {
        var spent: [ProviderID: (tokens: Int, runs: Int)] = [:]
        for attempt in task.attempts {
            let used = (attempt.inputTokens ?? 0) + (attempt.outputTokens ?? 0)
            spent[attempt.provider, default: (0, 0)].tokens += used
            spent[attempt.provider, default: (0, 0)].runs += 1
        }
        let actual = spent.keys.sorted { $0.rawValue < $1.rawValue }.map { id in
            "\(id.displayName) \(spent[id]!.runs) 次调用，\(spent[id]!.tokens.formatted()) token"
        }
        return (plan.reasons.map { "• " + $0 } + ["", "实际花费：" + (actual.isEmpty ? "尚未调用" : actual.joined(separator: "；"))])
            .joined(separator: "\n")
    }

    @ViewBuilder private func adoption(_ value: ResultSnapshot) -> some View {
        let blockers = value.adoptionBlockers(task: task)
        let branch = value.workspace.project.branch ?? "分离的 HEAD"
        if blockers.isEmpty {
            Text("采用后原项目 \(branch) 快进到 \(value.head.prefix(8))")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        } else {
            Text("暂不能采用：" + blockers.joined(separator: "；"))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).help(blockers.joined(separator: "\n") + "\n成果保留在任务分支，可以先导出补丁。")
        }
    }

    private func repository(_ value: ResultSnapshot) -> some View {
        WorkspaceSection(title: "任务分支", icon: "") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                GridRow { Text("分支"); mono(value.workspace.branch) }
                GridRow { Text("基线"); mono(value.workspace.baseline) }
                GridRow { Text("提交"); mono(value.head) }
                GridRow { Text("目录"); mono(value.workspace.path.path) }
            }.font(.caption).foregroundStyle(.secondary)
            if !value.pending.isEmpty {
                DisclosureGroup("另有 \(value.pending.count) 项未提交变更") {
                    Text(value.pending.map { $0.code + "  " + $0.path }.joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.foregroundStyle(HubDesign.amber)
            }
        }
    }

    private func moreMenu(_ value: ResultSnapshot) -> some View {
        Menu {
            Button("刷新") { refreshID += 1 }
            Divider()
            Button("导出补丁…") { export(value) }.disabled(working || value.files.isEmpty)
            Button("在编辑器中打开工作区") { perform { try await ResultFileAction.openEditor(value.workspace.path) } }
            Button("在访达中显示") { perform { try ResultFileAction.reveal(value.workspace.path) } }
            Button("复制工作区路径") { ResultFileAction.copy(value.workspace.path.path) }
            Button("复制分支名") { ResultFileAction.copy(value.workspace.branch) }
            Divider()
            Picker("工作模式", selection: Binding(get: { setting }, set: { hub.setWorkMode($0, projectID: task.projectID) })) {
                ForEach(WorkMode.allCases) { Text($0 == .auto ? "自动判断（当前\(mode.title)）" : $0.title).tag($0) }
            }
        } label: { Image(systemName: "square.and.arrow.up.on.square") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("导出补丁、打开工作区与工作模式").accessibilityLabel("工作区")
    }

    private func mono(_ value: String) -> some View {
        Text(value).font(.system(.caption, design: .monospaced)).textSelection(.enabled).lineLimit(2).help(value)
    }

    private func outputs(_ value: ResultSnapshot) -> some View {
        WorkspaceSection(title: "预览与产物", icon: "macwindow") {
            if let problem = value.directoryError { Text(problem).foregroundStyle(HubDesign.amber) }
            if let url = previewURL {
                Text(url.absoluteString).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                HStack {
                    Button("在浏览器中打开") { openPreview(expected: url) }
                    Button("停止预览进程") {
                        perform { await PreviewManager.shared.stop(taskID: task.id); previewURL = nil }
                    }
                }.controlSize(.small)
            } else if let configuration = value.preview, let root = value.commandDirectory {
                let previewHelp = previewRestriction(configuration)
                Button(working ? "正在处理…" : "启动本地预览") {
                    perform {
                        guard let engine = hub.engine else { throw WorkspaceIssue.unavailable("任务执行器未连接。") }
                        let url = try await engine.startPreview(task.id, root: root, configuration: configuration,
                                                                environment: value.environment)
                        guard url == (await PreviewManager.shared.url(for: task.id)) else { throw WorkspaceIssue.unavailable("预览进程已退出。") }
                        previewURL = url
                        guard NSWorkspace.shared.open(url) else { throw WorkspaceIssue.unavailable("无法打开默认浏览器。") }
                    }
                }.disabled(working || previewHelp != nil).controlSize(.small)
                if let previewHelp { Text(previewHelp).font(.caption).foregroundStyle(.secondary) }
            } else if let project = value.project {
                if project.checks.isEmpty { Text("当前项目未识别到可运行的预览或构建命令。").font(.caption).foregroundStyle(.secondary) }
                else {
                    Text(project.checks.map { ResultFileAction.formattedCommand($0.argv) }.joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
            if let install = value.install, !install.isEmpty, let directory = value.commandDirectory {
                DisclosureGroup("依赖准备命令") {
                    VStack(alignment: .leading, spacing: 5) {
                        mono(directory.path)
                        mono(ResultFileAction.formattedCommand(install))
                        Button("复制命令与目录") {
                            let cd = ResultFileAction.formattedCommand(["cd", directory.path])
                            ResultFileAction.copy(cd + " && " + ResultFileAction.formattedCommand(install))
                        }.controlSize(.small)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                }
            }
            ForEach(value.artifacts, id: \.path) { url in
                Button { perform { try ResultFileAction.reveal(url) } } label: { Label(url.lastPathComponent, systemImage: "folder") }
                    .buttonStyle(.link).help(url.path)
            }
            ForEach(task.artifacts) { artifact in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(artifact.title).font(.callout.weight(.medium))
                        Spacer()
                        Button("显示产物") {
                            perform { try ResultFileAction.reveal(URL(fileURLWithPath: artifact.path)) }
                        }.buttonStyle(.link).font(.caption)
                    }
                    mono(artifact.path)
                }
            }
        }
    }

    private func previewRestriction(_ config: PreviewConfiguration) -> String? {
        switch task.state {
        case .needsUser, .completed: return nil
        case .paused:
            if case .staticSite = config { return nil }
            return "命令预览可在任务完成或等待你处理时启动。"
        default: return "这个任务当前无法启动预览。"
        }
    }

    private func load() async {
        error = nil
        guard task.workspace != nil, let service = hub.git else { snapshot = nil; return }
        fetching = true
        do {
            let updated = try await Task.detached(priority: .userInitiated) { try ResultSnapshot.read(task: task, service: service) }.value
            guard !Task.isCancelled else { return }
            snapshot = updated
        } catch {
            guard !Task.isCancelled else { return }
            snapshot = nil; self.error = error.localizedDescription
        }
        fetching = false
    }

    private func openPreview(expected: URL) {
        perform {
            guard let live = await PreviewManager.shared.url(for: task.id), expected == live else {
                previewURL = nil
                throw WorkspaceIssue.unavailable("此任务的预览已停止，请重新启动。")
            }
            guard NSWorkspace.shared.open(live) else { throw WorkspaceIssue.unavailable("无法打开默认浏览器。") }
        }
    }

    private func export(_ value: ResultSnapshot) {
        guard let service = hub.git else { return }
        perform {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "agent-hub-" + String(value.head.prefix(12)) + ".patch"
            panel.prompt = "导出"
            panel.canCreateDirectories = true
            guard await panel.begin() == .OK, let url = panel.url else { return }
            try await Task.detached { try service.exportPatch(of: value.workspace, to: url, expectedHead: value.head) }.value
            feedback = "补丁已导出到 " + url.path
        }
    }

    private func adoptResult(_ value: ResultSnapshot) {
        guard let service = hub.git else { return }
        let revision = task.requirementRevision
        perform {
            guard let latest = try hub.store?.task(task.id), latest.requirementRevision == revision,
                  ![.running, .pausing].contains(latest.state) else { throw WorkspaceIssue.unavailable("任务已变化，请刷新并重新检查成果。") }
            let head = try await Task.detached {
                try service.adopt(task: value.workspace, expectedTaskHead: value.head, expectedSourceHead: value.workspace.project.head)
            }.value
            feedback = "已将提交 \(head.prefix(12)) 采用到原项目。"
            try hub.store?.appendEvent(taskID: task.id, kind: "result.adopted", detail: "本地采用 " + head)
            hub.refresh()
        }
    }

    private func perform(_ body: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        working = true
        feedback = nil
        Task { @MainActor in
            defer { working = false }
            do { try await body() } catch { hub.showError(error) }
        }
    }
}

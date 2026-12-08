import AppKit
import Combine
import CryptoKit
import Foundation
import HubGit
import HubKit
import HubProviders

enum TaskAction { case start, pause, resume, cancel, retry, archive, unarchive }

@MainActor
final class HubController: ObservableObject {
    @Published private(set) var projects: [HubProject] = []
    @Published private(set) var taskList = HubTaskList()
    var tasks: [HubTaskSummary] { taskList.tasks }
    @Published private(set) var selectedTask: HubTask?
    @Published var connections: [ProviderID: ProviderConnection] = [:]
    /// Account quota the CLIs report: Codex's session log, Antigravity's `agy -p /usage`.
    @Published private(set) var reportedQuotas: [ProviderID: ProviderQuota] = [:]
    private var quotaPolling: Task<Void, Never>?
    private var antigravityQuotaRead: Task<Void, Never>?
    /// The first connection detection after launch. Plans decided before it finishes wait for it.
    private var initialDetection: Task<Void, Never>?
    @Published var detectingProviders: Set<ProviderID> = []
    @Published var testingProviders: Set<ProviderID> = []
    @Published var errorMessage: String?
    @Published private(set) var revisionClock = 0
    @Published var selectedProjectID: String? {
        didSet {
            if oldValue != selectedProjectID {
                preferences.set(selectedProjectID, forKey: "selectedProject")
                if let selectedTaskID, taskList[selectedTaskID]?.projectID != selectedProjectID {
                    self.selectedTaskID = nil
                }
            }
        }
    }
    /// Reading a document full-window. Not persisted: it ends when the document view closes.
    @Published var readingFocus = false
    @Published var selectedTaskID: String? {
        didSet {
            preferences.set(selectedTaskID, forKey: "selectedTask")
            guard oldValue != selectedTaskID else { return }
            do { try refreshSelectedTask() }
            catch { observedChange = nil; showError(error) }
        }
    }

    let preferences: UserDefaults
    private(set) var store: HubStore?
    private(set) var git: GitWorkspaceService?
    private(set) var engine: HubEngine?
    private var previewTrees: [String: String] = [:]
    private var observedChange: HubStore.ChangeStamp?
    private var polling: Task<Void, Never>?
    private var startup: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var shuttingDown = false
    private var bridge: HubBridgeServer?
    /// The path of the local dispatch entry other agents reach through `AgentHubMCP`.
    @Published private(set) var bridgeSocket: String?

    nonisolated static var settingsDefaults: UserDefaults {
        guard let path = ProcessInfo.processInfo.environment["AGENTHUB_DATA_DIR"], !path.isEmpty else {
            #if DEBUG
            return UserDefaults(suiteName: "org.agenthub.desktop.development") ?? .standard
            #else
            return .standard
            #endif
        }
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return UserDefaults(suiteName: "org.agenthub.desktop.test." + digest) ?? .standard
    }

    nonisolated static func dataDirectory() throws -> URL {
        if let path = ProcessInfo.processInfo.environment["AGENTHUB_DATA_DIR"], !path.isEmpty {
            guard path.hasPrefix("/"), path != "/" else {
                throw HubStoreError.invalid("AGENTHUB_DATA_DIR 需要指向专用的绝对路径。")
            }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
        #if DEBUG
        return support.appendingPathComponent("org.agenthub.desktop.development", isDirectory: true)
        #else
        return support.appendingPathComponent("org.agenthub.desktop", isDirectory: true)
        #endif
    }

    init(preferences: UserDefaults, dataDirectory: () throws -> URL) {
        self.preferences = preferences
        selectedProjectID = preferences.string(forKey: "selectedProject")
        selectedTaskID = preferences.string(forKey: "selectedTask")
        do {
            let data = try dataDirectory()
            let workspaces = data.appendingPathComponent("Managed", isDirectory: true)
            let localStore = try HubStore(directory: data)
            git = try GitWorkspaceService(managedRoot: workspaces)
            store = localStore
            engine = HubEngine(store: localStore, workspaceRoot: workspaces)
            refresh()
        } catch { showError(error) }
    }

    convenience init() {
        self.init(preferences: Self.settingsDefaults, dataDirectory: Self.dataDirectory)
        guard let runtime = engine else { return }
        startup = Task { [weak self] in
            do { try await runtime.recover() }
            catch { self?.showError(error) }
            self?.refresh()
        }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 650_000_000) } catch { return }
                guard let self, !self.shuttingDown else { return }
                await self.pollChanges()
            }
        }
        quotaPolling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshQuotas()
                do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.shuttingDown else { return }
                do { try await runtime.reconcile() } catch { self.showError(error) }
                self.refresh()
            }
        }
        initialDetection = Task { [weak self] in await self?.refreshConnections() }
        startBridge()
    }

    /// Opens the local dispatch entry. Requests run on this app's engine with its accounts and budgets.
    private func startBridge() {
        guard let store, let engine, let data = try? Self.dataDirectory() else { return }
        let service = HubDispatchService(store: store, engine: engine,
            resolve: { [weak self] key in
                guard let self else { throw HubStoreError.invalid("Agent Hub 正在退出。") }
                return try await self.resolveProject(key)
            },
            create: { [weak self] spec in
                guard let self else { throw HubStoreError.invalid("Agent Hub 正在退出。") }
                await self.startup?.value
                return try await self.createTask(projectID: spec.project.id, goal: spec.goal, acceptance: spec.acceptance, priority: 0,
                                                 overrides: HubConfiguration(), preset: spec.preset, origin: spec.origin, requestID: spec.requestID)
            },
            preview: { [weak self] spec in
                guard let self else { throw HubStoreError.invalid("Agent Hub 正在退出。") }
                return try await self.previewTask(projectID: spec.project.id, goal: spec.goal, acceptance: spec.acceptance,
                                                  overrides: HubConfiguration(), preset: spec.preset)
            })
        let server = HubBridgeServer(socketURL: HubPaths.bridgeSocket(dataDirectory: data)) { await service.handle($0) }
        do {
            try server.start()
            bridge = server
            bridgeSocket = server.socketURL.path
        } catch { showError(error) }
    }

    /// A project by ID, name or path. A Git repository path that is not registered yet is imported.
    func resolveProject(_ key: String) async throws -> HubProject {
        let (store, _) = try dataServices()
        let all = try store.projects()
        let lower = key.lowercased()
        if let found = all.first(where: { $0.id == key || $0.name.lowercased() == lower }) { return found }
        if key.hasPrefix("/") || key.hasPrefix("~") {
            let url = URL(fileURLWithPath: (key as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath()
            if let found = all.first(where: { $0.path == url.path }) { return found }
            return try await importProject(at: url, initialize: false)
        }
        throw HubStoreError.invalid("找不到项目“\(key)”。已登记：" + all.map(\.name).joined(separator: "、"))
    }

    /// Saved workflow presets plus the built-in Web Fullstack example when it is not overridden.
    func presets() -> [HubWorkflowPreset] {
        var all = (try? store?.presets()) ?? []
        if !all.contains(where: { $0.id == HubWorkflowPreset.webFullstack.id || $0.name == HubWorkflowPreset.webFullstack.name }) {
            all.insert(.webFullstack, at: 0)
        }
        return all
    }

    @discardableResult
    func savePreset(_ preset: HubWorkflowPreset) throws -> HubWorkflowPreset {
        let (store, _) = try dataServices()
        return try store.savePreset(preset)
    }

    func deletePreset(_ id: String) throws {
        let (store, _) = try dataServices()
        try store.deletePreset(id: id)
    }

    /// What a dispatch would run, without starting anything.
    func previewTask(projectID: String, goal: String, acceptance: [String], overrides: HubConfiguration,
                     reviewRounds: Int? = nil, preset: HubWorkflowPreset? = nil) async throws -> TaskPackPreview {
        let (store, _) = try dataServices()
        let task = try await makeTask(projectID: projectID, goal: goal, acceptance: acceptance, priority: 0, overrides: overrides,
                                      reviewRounds: reviewRounds, preset: preset)
        let project = try store.project(projectID)
        let detected = await Task.detached(priority: .userInitiated) {
            ProjectTools.detect(in: URL(fileURLWithPath: project.path)).checks.map { $0.argv.joined(separator: " ") }
        }.value
        var configured = task
        configured.overrides = (try? store.effectiveConfiguration(for: task)) ?? task.overrides
        return TaskPackPreview.build(task: configured, project: project, detectedChecks: detected)
    }

    deinit {
        polling?.cancel()
        quotaPolling?.cancel()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    var hasActiveTasks: Bool { tasks.contains { $0.state == .running || $0.state == .pausing } }

    func refresh() {
        guard let store else { return }
        do {
            let change = try store.changeStamp()
            guard observedChange != change else { return }
            try apply(projects: store.projects(), list: store.taskList(updating: taskList), change: change)
        } catch { showError(error) }
    }

    func pollChanges() async {
        guard let store else { return }
        do {
            let change = try store.changeStamp()
            guard change != observedChange else { return }
            let previous = observedChange
            let previousList = taskList
            let selectedID = selectedTaskID
            let version = selectedTask?.updatedAt
            let (projects, list, detail) = try await Task.detached(priority: .utility) {
                let list = try store.taskList(updating: previousList)
                var detail: HubTask?
                if let selectedID, let row = list[selectedID], row.updatedAt != version {
                    detail = try store.task(selectedID)
                }
                return (try store.projects(), list, detail)
            }.value
            // A user action may have refreshed the board while this read was in flight.
            guard previous == observedChange, !shuttingDown else { return }
            let sameSelection = selectedTaskID == selectedID && selectedTask?.updatedAt == version
            try apply(projects: projects, list: list, change: change, detail: sameSelection ? detail : nil)
        } catch { showError(error) }
    }

    private func apply(projects currentProjects: [HubProject], list: HubTaskList, change: HubStore.ChangeStamp, detail: HubTask? = nil) throws {
        if currentProjects != projects { projects = currentProjects }
        if list !== taskList { taskList = list }
        if !projects.contains(where: { $0.id == selectedProjectID }) {
            selectedProjectID = projects.first?.id
        }
        if let id = selectedTaskID, list[id]?.projectID != selectedProjectID || list[id] == nil {
            selectedTaskID = nil
        }
        try refreshSelectedTask(detail)
        observedChange = change
        revisionClock &+= 1
    }

    private func refreshSelectedTask(_ loaded: HubTask? = nil) throws {
        guard let id = selectedTaskID, let store else {
            if selectedTask != nil { selectedTask = nil }
            return
        }
        if let current = selectedTask {
            if current.id == id && current.updatedAt == taskList[id]?.updatedAt { return }
            if current.id != id { selectedTask = nil }
        }
        if let loaded, loaded.id == id { selectedTask = loaded }
        else { selectedTask = try store.task(id) }
    }

    func showError(_ error: Error) {
        errorMessage = HubRedaction.text(error.localizedDescription)
    }

    private func dataServices() throws -> (HubStore, GitWorkspaceService) {
        guard let store, let git, !shuttingDown else { throw HubStoreError.invalid(errorMessage ?? "本地服务暂不可用。") }
        return (store, git)
    }

    @discardableResult
    func importProject(at directory: URL, initialize: Bool) async throws -> HubProject {
        let (store, git) = try dataServices()
        let (source, inspection) = try await Task.detached(priority: .userInitiated) {
            let source = try initialize ? git.initializeProject(at: directory) : git.inspectProject(at: directory)
            return (source, ProjectTools.detect(in: source.path))
        }.value
        let registered = try store.projects()
        if let moved = registered.first(where: { $0.id == source.id }), moved.path != source.path.path {
            try await relocateProject(projectID: moved.id, at: source.path)
            return try store.project(moved.id)
        }
        let existing = registered.first { $0.path == source.path.path }
        if let existing, existing.id != source.id, UUID(uuidString: existing.id) == nil {
            throw HubStoreError.invalid("这个路径属于另一个已登记的仓库。请先重新定位原项目，或选择新仓库的独立目录。")
        }
        var project = existing ?? HubProject(id: source.id, name: source.path.lastPathComponent, path: source.path.path)
        populate(&project, from: source, inspection: inspection)
        try store.saveProject(project)
        refresh()
        return project
    }

    private func populate(_ project: inout HubProject, from source: GitProject, inspection: ProjectInspection) {
        project.path = source.path.path
        project.branch = source.branch
        project.baseCommit = source.head
        project.isDirty = !source.changes.isEmpty
        project.changedPaths = source.changes.map(\.path)
        project.stack = inspection.stack.isEmpty ? source.technologies : inspection.stack
        project.instructions = inspection.instructions
    }

    func relocateProject(projectID: String, at directory: URL) async throws {
        let (store, git) = try dataServices()
        let original = try store.project(projectID)
        guard let baseline = original.baseCommit else { throw HubStoreError.invalid("缺少可核对的项目基线。") }
        guard !tasks.contains(where: { $0.projectID == projectID && ($0.state == .running || $0.state == .pausing) }) else {
            throw HubStoreError.invalid("请先暂停此项目正在执行的任务，再重新定位仓库。")
        }
        let (source, inspection) = try await Task.detached(priority: .userInitiated) {
            let source = try git.relocateProject(from: URL(fileURLWithPath: original.path), to: directory, expectedCommit: baseline)
            return (source, ProjectTools.detect(in: source.path))
        }.value
        var project = try store.project(projectID)
        populate(&project, from: source, inspection: inspection)
        try store.saveProject(project)
        previewTrees.removeValue(forKey: projectID)
        refresh()
    }

    func workingChanges(projectID: String) async throws -> String {
        let (store, git) = try dataServices()
        let project = try store.project(projectID)
        let (source, preview) = try await Task.detached(priority: .userInitiated) {
            let source = try git.inspectProject(at: URL(fileURLWithPath: project.path))
            return (source, try git.previewUncommitted(in: source))
        }.value
        previewTrees[projectID] = preview.tree
        var lines = source.changes.map { "\($0.code)  \($0.path)" }
        if !preview.excludedPaths.isEmpty { lines.append("快照排除：" + preview.excludedPaths.joined(separator: "、")) }
        let limit = 96 * 1024
        if !preview.patch.isEmpty { lines.append(String(decoding: preview.patch.prefix(limit), as: UTF8.self)) }
        if preview.patch.count > limit { lines.append("仅显示前 96 KiB 差异。") }
        return lines.joined(separator: "\n")
    }

    /// Reads both connections' quota. `agy -p /usage` starts a process and asks the server, so by default it runs
    /// every 5 minutes rather than every minute; a plan about to be decided asks for a reading at most `maxAge` old.
    /// A read already in flight is awaited rather than repeated. Attempts record their own reading when they finish.
    func refreshQuotas(antigravityMaxAge maxAge: TimeInterval = 290) async {
        let codex = await Task.detached(priority: .utility) { CodexSessionLog.latestQuota() }.value
        if let codex, reportedQuotas[.codex] != codex { reportedQuotas[.codex] = codex }
        if let running = antigravityQuotaRead {
            await running.value
            return
        }
        let due = quota(.antigravity).map { Date().timeIntervalSince($0.observedAt) >= maxAge } ?? true
        guard due, let connection = connections[.antigravity], connection.configured,
              connection.auth == .subscription, let executable = connection.executable else { return }
        let read = Task { [weak self] in
            let agy = await AntigravityUsage.read(executable: executable)
            if let agy { self?.reportedQuotas[.antigravity] = agy }
        }
        antigravityQuotaRead = read
        await read.value
        antigravityQuotaRead = nil
    }

    /// The automatic plan compares both quotas, so a stale or missing reading can pick the wrong author.
    static let planQuotaMaxAge: TimeInterval = 60

    /// The newest quota reading for a connection, from the CLI log or from a finished attempt.
    func quota(_ provider: ProviderID) -> ProviderQuota? {
        let recorded = taskList.recordedQuotas[provider]
        return [reportedQuotas[provider], recorded].compactMap { $0 }.max { $0.observedAt < $1.observedAt }
    }

    var quotas: [ProviderID: ProviderQuota] {
        Dictionary(uniqueKeysWithValues: ProviderID.allCases.compactMap { id in quota(id).map { (id, $0) } })
    }

    /// Work mode and checks for the automatic plan. Walks the project tree, so it runs off the main thread.
    func repositoryFacts(projectID: String) async -> RepositoryFacts? {
        guard let store, var project = try? store.project(projectID) else { return nil }
        project.workMode = workMode(projectID: projectID)
        let config = StrategyRules.configuration(task: HubTask(projectID: projectID, title: "", goal: ""), project: project,
                                                 global: (try? store.globalConfiguration()) ?? .balanced)
        let snapshot = project
        return await Task.detached(priority: .userInitiated) { RepositoryFacts.read(project: snapshot, configuration: config) }.value
    }

    /// The plan a new task would get. `manualReviewRounds` nil means automatic.
    func strategy(for task: HubTask, facts: RepositoryFacts, manualReviewRounds: Int?) -> HubStrategy? {
        guard let store, let project = try? store.project(task.projectID) else { return nil }
        let now = Date()
        let signals = StrategyRules.signals(task: task, project: project, global: (try? store.globalConfiguration()) ?? .balanced,
                                            facts: facts, connections: connections, usage: taskList.usage(now: now), quota: quotas,
                                            manualReviewRounds: manualReviewRounds, manualReviewerRevises: project.reviewerRevises == true, now: now)
        return StrategyRules.decide(signals)
    }

    /// New tasks follow the automatic plan unless the project keeps a manual review setup.
    func usesManualPlan(projectID: String) -> Bool {
        (projects.first { $0.id == projectID }?.reviewRounds ?? 0) > 0
    }

    /// `reviewRounds` nil asks for the automatic plan; a number is the user's manual choice.
    @discardableResult
    func createTask(projectID: String, goal: String, acceptance: [String], priority: Int,
                    overrides: HubConfiguration, includeUncommitted: Bool = false, reviewRounds: Int? = nil,
                    preset: HubWorkflowPreset? = nil, origin: HubTaskOrigin? = nil, requestID: String? = nil) async throws -> HubTask {
        let (store, _) = try dataServices()
        let task = try await makeTask(projectID: projectID, goal: goal, acceptance: acceptance, priority: priority, overrides: overrides,
                                      includeUncommitted: includeUncommitted, reviewRounds: reviewRounds, preset: preset, origin: origin)
        let created = try store.createTask(task, requestID: requestID ?? task.id)
        refresh()
        return created
    }

    /// The task a create would store, built without storing it. Desktop creation, external dispatch and the
    /// task-pack preview all use this, so a preview shows exactly what a dispatch will run.
    func makeTask(projectID: String, goal: String, acceptance: [String], priority: Int, overrides: HubConfiguration,
                  includeUncommitted: Bool = false, reviewRounds: Int? = nil,
                  preset: HubWorkflowPreset? = nil, origin: HubTaskOrigin? = nil) async throws -> HubTask {
        let (store, git) = try dataServices()
        let requested = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requested.isEmpty else { throw HubStoreError.invalid("请填写本次开发目标。") }
        let project = try store.project(projectID)
        let source = try await Task.detached(priority: .userInitiated) {
            try git.inspectProject(at: URL(fileURLWithPath: project.path))
        }.value
        let title = requested.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? requested
        var task = HubTask(projectID: projectID, title: title, goal: requested,
                           acceptance: acceptance, priority: priority, overrides: overrides)
        task.crossReview = project.crossReview ?? true
        task.origin = origin
        if preset == nil {
            // The plan reads which connections are signed in and how much quota each has left. Right after launch
            // neither is known yet, so wait for the first detection, then make sure the readings are recent.
            await initialDetection?.value
            await refreshQuotas(antigravityMaxAge: Self.planQuotaMaxAge)
        }
        if let preset {
            // An explicitly chosen preset runs as written: its planner, steps and final review.
            PresetRules.apply(preset, to: &task)
        } else if let facts = await repositoryFacts(projectID: projectID),
           let plan = strategy(for: task, facts: facts, manualReviewRounds: reviewRounds) {
            StrategyRules.apply(plan, to: &task)
        } else {
            task.reviewRounds = reviewRounds ?? 0
            task.reviewerRevises = project.reviewerRevises
        }
        // A review gate the user set up is a required final review: the delivered snapshot must be the one reviewed.
        if task.preset == nil, task.strategy?.source != .auto, (task.reviewRounds ?? 0) > 0 {
            task.finalReview = HubFinalReviewRule(required: true, independent: false)
        }
        task.includeUncommitted = includeUncommitted
        task.selectedBaseCommit = source.head
        if includeUncommitted {
            guard let tree = previewTrees[projectID] else { throw HubStoreError.invalid("请先预览要纳入的未提交修改。") }
            task.expectedSnapshotID = tree
        }
        return task
    }

    func perform(_ action: TaskAction, taskID: String) async throws {
        await startup?.value
        guard let store, let engine, !shuttingDown else { throw HubStoreError.invalid("本地调度尚未准备好。") }
        switch action {
        case .start: try await engine.start(taskID)
        case .pause:
            try await engine.pause(taskID)
            await PreviewManager.shared.stop(taskID: taskID)
        case .resume, .retry: try await engine.resume(taskID)
        case .cancel:
            try await engine.cancel(taskID)
            await PreviewManager.shared.stop(taskID: taskID)
        case .archive, .unarchive:
            try store.updateTask(taskID, kind: action == .archive ? "task.archived" : "task.unarchived") {
                guard $0.state != .running && $0.state != .pausing else {
                    throw HubStoreError.invalid("请先暂停、取消或完成此任务，再归档。")
                }
                $0.isArchived = action == .archive
            }
            if action == .archive { await PreviewManager.shared.stop(taskID: taskID) }
        }
        refresh()
    }

    /// The project's work mode. Older versions kept it in this app's preferences; that value still counts
    /// until the project records its own.
    func workMode(projectID: String) -> HubWorkMode {
        if let mode = projects.first(where: { $0.id == projectID })?.workMode { return mode }
        return preferences.string(forKey: "project.\(projectID).workMode").flatMap(HubWorkMode.init(rawValue:)) ?? .auto
    }

    func updateProject(_ projectID: String, _ change: (inout HubProject) -> Void) {
        do {
            let (store, _) = try dataServices()
            var project = try store.project(projectID)
            change(&project)
            try store.saveProject(project)
            refresh()
        } catch { showError(error) }
    }

    func setWorkMode(_ mode: HubWorkMode, projectID: String) {
        updateProject(projectID) { $0.workMode = mode }
        preferences.removeObject(forKey: "project.\(projectID).workMode")
    }

    func dismissReviewIssue(taskID: String, reviewID: String, issueID: String, reason: String) async {
        do {
            guard let engine else { throw HubStoreError.invalid("本地调度尚未准备好。") }
            try await engine.dismissReviewIssue(taskID, reviewID: reviewID, issueID: issueID, reason: reason)
            refresh()
        } catch { showError(error) }
    }

    func restoreReviewIssue(taskID: String, reviewID: String, issueID: String) async {
        do {
            guard let engine else { throw HubStoreError.invalid("本地调度尚未准备好。") }
            try await engine.restoreReviewIssue(taskID, reviewID: reviewID, issueID: issueID)
            refresh()
        } catch { showError(error) }
    }

    func setPriority(taskID: String, priority: Int) throws {
        let (store, _) = try dataServices()
        try store.updateTask(taskID, kind: "queue.priority", detail: String(priority)) {
            guard $0.state == .queued else { throw HubStoreError.invalid("队列优先级只适用于待开始的任务。") }
            $0.priority = priority
        }
        refresh()
    }

    func shutdown() async {
        guard !shuttingDown else { return }
        shuttingDown = true
        polling?.cancel()
        quotaPolling?.cancel()
        await startup?.value
        bridge?.stop()
        do { try await engine?.shutdown() } catch { showError(error) }
        await PreviewManager.shared.stopAll()
        refresh()
    }
}

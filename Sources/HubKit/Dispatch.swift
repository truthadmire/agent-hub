import CryptoKit
import Foundation
import HubProviders

/// A dispatch request after the project and preset are resolved.
public struct DispatchSpec: Sendable {
    public var project: HubProject
    public var goal: String
    public var acceptance: [String]
    public var preset: HubWorkflowPreset?
    public var origin: HubTaskOrigin
    public var requestID: String
}

/// What an external conversation sees of a task: identity, progress, why it is blocked, and the result.
public struct DispatchStatus: Codable, Equatable, Sendable {
    public struct Step: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var role: String
        public var provider: String
        public var state: String
        public var dependencies: [String]
    }
    public struct Check: Codable, Equatable, Sendable {
        public var name: String
        public var state: String
        public var snapshot: String
    }
    public var taskID: String
    public var title: String
    public var project: String
    public var state: String
    public var phase: String
    public var finished: Bool
    public var blocked: Bool
    public var blockedReason: String?
    public var blockedCode: String?
    public var summary: String
    public var preset: String?
    public var presetVersion: Int?
    public var steps: [Step]
    public var checks: [Check]
    public var reviews: [String]
    public var branch: String?
    public var snapshot: String?
    public var changedFiles: [String]
    public var patch: String?
    public var attempts: Int
    public var deduplicated: Bool?

    public static func of(_ t: HubTask, project: HubProject?) -> Self {
        let snapshot = t.workspace?.snapshot
        let attention = t.state == .needsUser
        return DispatchStatus(
            taskID: t.id, title: t.title, project: project?.name ?? t.projectID,
            state: t.state.rawValue, phase: t.phase.rawValue,
            finished: [.completed, .cancelled].contains(t.state), blocked: attention,
            blockedReason: attention ? (t.summary.isEmpty ? t.attentionReason.map(HubPresentation.attentionTitle) ?? "需要你处理" : t.summary) : nil,
            blockedCode: attention ? t.attentionReason.map { "\($0) · \(HubPresentation.attentionTitle($0))" } : nil,
            summary: t.summary, preset: t.preset?.name, presetVersion: t.preset?.version,
            steps: (t.plan?.items ?? []).map { Step(id: $0.id, title: $0.title, role: $0.role, provider: $0.provider.rawValue,
                                                   state: $0.state.rawValue, dependencies: $0.dependencies) },
            checks: t.verifications.filter { $0.requirementRevision == t.requirementRevision && !$0.name.hasPrefix("Baseline · ") }
                .suffix(20).map { Check(name: HubPresentation.verificationTitle($0.name), state: $0.state.rawValue, snapshot: String($0.snapshot.prefix(12))) },
            reviews: HubEngine.currentReviews(t).map { "第 \($0.round) 轮 · \($0.verdict.rawValue) · 提交 \($0.snapshot.prefix(12)) · \($0.summary)" },
            branch: t.workspace?.branch, snapshot: snapshot,
            changedFiles: Array(Set(t.attempts.filter { $0.integratedCommit != nil }.flatMap(\.changedPaths))).sorted(),
            patch: t.artifacts.last(where: { $0.kind == "patch" && $0.snapshot == snapshot })?.path,
            attempts: t.attempts.count, deduplicated: nil)
    }
}

/// Serves bridge requests on the desktop's own store and engine. The host supplies how a project is
/// resolved (and imported when given a path) and how a task is created, so desktop tasks and dispatched
/// tasks use the same creation path.
public final class HubDispatchService: Sendable {
    public typealias Resolver = @Sendable (String) async throws -> HubProject
    public typealias Creator = @Sendable (DispatchSpec) async throws -> HubTask
    public typealias Previewer = @Sendable (DispatchSpec) async throws -> TaskPackPreview
    let store: HubStore
    let engine: HubEngine
    let resolve: Resolver
    let create: Creator
    let preview: Previewer?

    public init(store: HubStore, engine: HubEngine, resolve: @escaping Resolver, create: @escaping Creator, preview: Previewer? = nil) {
        self.store = store
        self.engine = engine
        self.resolve = resolve
        self.create = create
        self.preview = preview
    }

    public func handle(_ request: BridgeRequest) async -> BridgeResponse {
        do {
            let result: BridgeValue
            switch request.method {
            case "projects":
                result = try .from(try store.projects().map { ["id": $0.id, "name": $0.name, "path": $0.path] })
            case "presets":
                var all = try store.presets()
                if !all.contains(where: { $0.id == HubWorkflowPreset.webFullstack.id }) { all.append(.webFullstack) }
                result = try .from(all.map { ["id": $0.id, "name": $0.name, "version": String($0.version),
                                             "steps": $0.stages.map(\.title).joined(separator: " → ")] })
            case "dispatch":
                result = try .from(try await dispatch(request))
            case "preview":
                guard let preview else { throw HubStoreError.invalid("此入口不支持预览。") }
                result = try .from(try await preview(try await spec(request)))
            case "status":
                result = try .from(try status(request))
            case "workorders":
                guard let task = request.string("task_id"), let step = request.string("step_id") else { throw HubStoreError.invalid("请提供任务 ID 和步骤 ID。") }
                result = try .from(try await engine.compareWorkOrders(taskID: task, stepID: step))
            case "wait":
                result = try .from(try await wait(request))
            default:
                throw HubStoreError.invalid("未知操作：\(request.method)")
            }
            return BridgeResponse(id: request.id, result: result)
        } catch {
            return BridgeResponse(id: request.id, error: HubRedaction.text(error.localizedDescription))
        }
    }

    func spec(_ request: BridgeRequest) async throws -> DispatchSpec {
        guard let projectKey = request.string("project") else { throw HubStoreError.invalid("请指定项目（名称、ID 或本地路径）。") }
        guard let goal = request.string("goal") else { throw HubStoreError.invalid("请填写任务目标。") }
        let project = try await resolve(projectKey)
        var preset: HubWorkflowPreset?
        if let name = request.string("preset") {
            guard let found = try store.preset(named: name) else {
                let names = (try store.presets().map(\.name) + [HubWorkflowPreset.webFullstack.name]).joined(separator: "、")
                throw HubStoreError.invalid("找不到预设“\(name)”。可用预设：\(names)")
            }
            preset = found
        }
        let client = request.string("client") ?? "unknown"
        let conversation = request.string("conversation")
        let key = request.string("request_key") ?? Self.requestKey(client: client, conversation: conversation,
                                                                    project: project.id, goal: goal, preset: preset?.id)
        return DispatchSpec(project: project, goal: goal, acceptance: request.strings("acceptance"), preset: preset,
                            origin: HubTaskOrigin(client: client, conversation: conversation, requestKey: key),
                            requestID: "dispatch:" + key)
    }

    /// The same request from the same conversation maps to one task.
    public static func requestKey(client: String, conversation: String?, project: String, goal: String, preset: String?) -> String {
        let text = [client, conversation ?? "", project, goal.trimmingCharacters(in: .whitespacesAndNewlines), preset ?? ""].joined(separator: "\u{1F}")
        return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func dispatch(_ request: BridgeRequest) async throws -> DispatchStatus {
        let spec = try await spec(request)
        let caller = spec.origin.client + (spec.origin.conversation.map { " · " + $0 } ?? "")
        if let existing = try store.taskID(forCreateRequest: spec.requestID) {
            try store.updateTask(existing, kind: "dispatch.duplicate", detail: spec.origin.requestKey) { task in
                task.addReceipt(HubReceipt(kind: .syn, sender: caller, receiver: "Hub", stepID: nil, correlationID: spec.requestID))
                task.addReceipt(HubReceipt(kind: .ack, sender: "Hub", receiver: caller, stepID: nil, correlationID: spec.requestID,
                                           reason: "重复投递：返回原任务"))
            }
            var status = DispatchStatus.of(try store.task(existing), project: spec.project)
            status.deduplicated = true
            return status
        }
        if let digest = request.string("preview_digest") {
            guard let preview else { throw HubStoreError.invalid("此入口不支持按预览派单。") }
            let current = try await preview(spec)
            guard current.digest == digest else {
                throw HubStoreError.invalid("配置自预览后已变化（\(digest) → \(current.digest)）：" +
                                            "请重新预览确认后再派单。")
            }
        }
        let task = try await create(spec)
        try store.updateTask(task.id, kind: "dispatch.received", detail: caller) { t in
            t.addReceipt(HubReceipt(kind: .syn, sender: caller, receiver: "Hub", stepID: nil, correlationID: spec.requestID, at: spec.origin.receivedAt))
            t.addReceipt(HubReceipt(kind: .ack, sender: "Hub", receiver: caller, stepID: nil, correlationID: spec.requestID, reason: "已创建任务 \(t.id)"))
        }
        try await engine.start(task.id)
        return DispatchStatus.of(try store.task(task.id), project: spec.project)
    }

    func status(_ request: BridgeRequest) throws -> DispatchStatus {
        guard let id = request.string("task_id") else { throw HubStoreError.invalid("请提供任务 ID。") }
        let task = try store.task(id)
        return DispatchStatus.of(task, project: try? store.project(task.projectID))
    }

    /// Waits until the task finishes, needs the user, or `timeout` seconds pass (default 45, at most 110).
    func wait(_ request: BridgeRequest) async throws -> DispatchStatus {
        guard let id = request.string("task_id") else { throw HubStoreError.invalid("请提供任务 ID。") }
        let limit = min(110, max(1, request.number("timeout_seconds") ?? 45))
        let deadline = Date().addingTimeInterval(limit)
        while true {
            let task = try store.task(id)
            let settled = [.completed, .cancelled, .needsUser, .paused].contains(task.state)
            if settled || Date() >= deadline { return DispatchStatus.of(task, project: try? store.project(task.projectID)) }
            try await Task.sleep(nanoseconds: 400_000_000)
        }
    }
}

import Foundation
import HubProviders

// MARK: - Dispatch receipts

/// One step of a hand-over between agents, in the spirit of SYN / ACK / NACK: the sender dispatched work
/// (syn), the receiver acknowledged it (ack: the CLI started a session, or the Hub accepted a request), the
/// receiver refused or returned it (nack, with the reason), and separately the work finished (done).
public struct HubReceipt: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case syn, ack, nack, done }
    public var id = UUID().uuidString
    public var kind: Kind
    public var sender: String
    public var receiver: String
    public var stepID: String?
    /// The request this belongs to. Retries and repeated deliveries of one request share it.
    public var correlationID: String
    public var attemptID: String?
    public var reason: String?
    public var at = Date()
    public init(kind: Kind, sender: String, receiver: String, stepID: String?, correlationID: String,
                attemptID: String? = nil, reason: String? = nil, at: Date = Date()) {
        self.at = at
        self.kind = kind
        self.sender = sender
        self.receiver = receiver
        self.stepID = stepID
        self.correlationID = correlationID
        self.attemptID = attemptID
        self.reason = reason
    }
}

extension HubTask {
    /// A dispatch that has neither an acknowledgement nor a refusal yet.
    public var unacknowledgedReceipts: [HubReceipt] {
        let all = receipts ?? []
        return all.filter { syn in
            syn.kind == .syn && !all.contains { ($0.kind == .ack || $0.kind == .nack) && $0.correlationID == syn.correlationID
                && $0.attemptID == syn.attemptID && $0.at >= syn.at }
        }
    }

    mutating func addReceipt(_ receipt: HubReceipt) {
        var list = receipts ?? []
        list.append(receipt)
        receipts = Array(list.suffix(400))
    }
}

extension HubEngine {
    static func correlation(_ t: HubTask, item: WorkItem) -> String {
        "\(t.id)/\(item.id)/r\(t.requirementRevision)"
    }

    /// Who handed this step over: the steps it depends on, else the planner or the Hub.
    static func sender(_ t: HubTask, item: WorkItem) -> String {
        if item.id == "@plan" { return "Hub" }
        if !item.dependencies.isEmpty, let last = item.dependencies.last,
           let from = t.plan?.items.first(where: { $0.id == last }) {
            return "\(HubPresentation.roleTitle(from.role)) · \(from.provider.displayName)"
        }
        return t.attempts.contains { $0.itemID == "@plan" } ? "Planner" : "Hub"
    }

    static func receiver(_ item: WorkItem, provider: ProviderID) -> String {
        "\(HubPresentation.roleTitle(item.role)) · \(provider.displayName)"
    }

    /// Refusals and returns are NACKs; interruptions and cancellations are neither acknowledgement nor refusal.
    static func nackReason(kind: String?, detail: String?) -> String? {
        guard let kind, !["interrupted", "cancelled"].contains(kind) else { return nil }
        return "\(HubPresentation.attentionTitle(kind))：" + String((detail ?? "").prefix(600))
    }
}

// MARK: - Workflow lanes

/// The task as a two-dimensional workflow: lanes by who runs a step, rows by dependency depth.
public struct WorkflowLanes: Equatable, Sendable {
    public enum Status: String, Sendable { case waiting, ready, running, blocked, failed, passed }
    public struct Node: Identifiable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var lane: String
        public var row: Int
        public var status: Status
        public var dependencies: [String]
        public var executor: String
    }
    public static let lanes = ["Planner / Hub", "Antigravity", "Codex", "DeepSeek Harness", "验收"]
    public var nodes: [Node]
    public var edges: [(from: String, to: String)] { nodes.flatMap { node in node.dependencies.map { (from: $0, to: node.id) } } }
    public var usedLanes: [String] { Self.lanes.filter { lane in nodes.contains { $0.lane == lane } } }

    public static func == (a: Self, b: Self) -> Bool { a.nodes == b.nodes }

    public static func build(_ t: HubTask) -> Self {
        var nodes: [Node] = []
        let plannerAttempts = t.attempts.filter { $0.itemID == "@plan" && $0.requirementRevision == t.requirementRevision }
        if let last = plannerAttempts.last {
            nodes.append(Node(id: "@plan", title: "规划", lane: lanes[0], row: 0, status: status(last.state, planned: t.plan != nil),
                              dependencies: [], executor: last.provider.displayName + (last.model.map { " · " + $0 } ?? "")))
        }
        let items = t.plan?.items ?? []
        var depth: [String: Int] = [:]
        func level(_ item: WorkItem) -> Int {
            if let d = depth[item.id] { return d }
            depth[item.id] = 0
            let d = 1 + (item.dependencies.compactMap { id in items.first { $0.id == id } }.map(level).max() ?? (nodes.isEmpty ? -1 : 0))
            depth[item.id] = d
            return d
        }
        let integrated = Set(items.filter { $0.state == .integrated }.map(\.id))
        for item in items {
            let attempts = t.attempts.filter { $0.itemID == item.id && $0.requirementRevision == t.requirementRevision }
            let lane = item.role == "review" && item.writeScope.isEmpty ? lanes[4] : (lanes.first { $0 == item.provider.displayName } ?? lanes[2])
            var state: Status
            switch item.state {
            case .integrated: state = .passed
            case .running, .delivered: state = .running
            case .pending:
                if attempts.last.map({ $0.state == .failed }) == true { state = t.state == .needsUser ? .blocked : .failed }
                else { state = Set(item.dependencies).isSubset(of: integrated) ? .ready : .waiting }
            }
            if t.state == .needsUser, state == .running || state == .ready, attempts.last?.state != .running { state = .blocked }
            let executor = attempts.last.map { $0.provider.displayName + ($0.model.map { " · " + $0 } ?? "") + ($0.effort.map { " · " + $0 } ?? "") }
                ?? item.provider.displayName
            nodes.append(Node(id: item.id, title: item.title, lane: lane, row: level(item), status: state,
                              dependencies: item.dependencies.isEmpty && plannerAttempts.last != nil ? ["@plan"] : item.dependencies,
                              executor: executor))
        }
        if !items.isEmpty {
            let snapshot = t.workspace?.snapshot ?? ""
            let checks = HubEngine.currentChecks(t, snapshot: snapshot).values.filter { !$0.name.hasPrefix("Review · ") }
            let state: Status
            if t.state == .completed { state = .passed }
            else if checks.contains(where: { $0.state == .failed }) { state = t.state == .needsUser ? .blocked : .failed }
            else if t.phase == .verifying && t.state == .running { state = .running }
            else if t.state == .needsUser && integrated.count == items.count { state = .blocked }
            else { state = integrated.count == items.count ? .ready : .waiting }
            let leaves = items.filter { item in !items.contains { $0.dependencies.contains(item.id) } }.map(\.id)
            nodes.append(Node(id: "@verify", title: "整体验收", lane: lanes[4], row: (nodes.map(\.row).max() ?? 0) + 1, status: state,
                              dependencies: leaves, executor: "Hub · 已配置的检查"))
        }
        return Self(nodes: nodes)
    }

    static func status(_ state: AttemptState, planned: Bool) -> Status {
        switch state {
        case .succeeded: return planned ? .passed : .running
        case .failed: return .failed
        case .queued, .starting, .running: return .running
        case .cancelled, .interrupted: return .blocked
        }
    }
}

// MARK: - Token overview

/// Usage across tasks, from the per-attempt snapshots. Each attempt stores the CLI's final reported totals
/// (assigned, never added), so reading a terminal event twice does not change any sum.
public struct UsageOverview: Equatable, Sendable {
    public struct Row: Identifiable, Equatable, Sendable {
        public var id: String { attemptID }
        public var taskID: String
        public var taskTitle: String
        public var attemptID: String
        public var stepID: String
        public var provider: ProviderID
        public var model: String
        public var input: Int?
        public var output: Int?
        public var requests: Int?
        public var seconds: Double
        public var known: Bool { input != nil || output != nil }
    }
    public struct Group: Identifiable, Equatable, Sendable {
        public var id: String { key }
        public var key: String
        public var title: String
        public var input = 0
        public var output = 0
        public var calls = 0
        public var unknownCalls = 0
        public var seconds = 0.0
        /// Wall-clock time with overlapping attempts counted once (tasks only).
        public var wallSeconds: Double?
        public var total: Int { input + output }
    }
    public var rows: [Row]
    public var input: Int
    public var output: Int
    public var unknown: [Row]
    public var byProvider: [Group]
    public var byModel: [Group]
    /// Sorted by total known tokens, largest first.
    public var byTask: [Group]

    public static let basis = """
    口径：输入、输出为各 CLI 在尝试结束时报告的累计值，每次尝试只计一次，重复读取同一终态事件不会重复相加。Codex 的输入已含缓存读取；Antigravity 的输入不含缓存读取（缓存另计，未汇入）。两家的输出都已包含推理 token。调用次数是 Hub 派发的尝试数，一次尝试内的模型请求数由 CLI 报告时另列。耗时为各次尝试的起止时间之和；任务的“并行耗时”把同时进行的尝试只算一次。未报告用量的尝试单列，不计入合计。
    """

    public static func build(_ tasks: [HubTask]) -> Self {
        summarize(tasks)
    }

    static func summarize<T: UsageTask>(_ tasks: [T]) -> Self {
        var rows: [Row] = []
        for t in tasks {
            for a in t.attempts where a.state != .queued && a.state != .starting {
                let end = a.endedAt ?? Date()
                rows.append(Row(taskID: t.id, taskTitle: t.title, attemptID: a.id, stepID: a.itemID, provider: a.provider,
                                model: a.model ?? "CLI 默认", input: a.inputTokens, output: a.outputTokens,
                                requests: a.modelRequestCount, seconds: max(0, end.timeIntervalSince(a.startedAt))))
            }
        }
        func group(_ key: (Row) -> String, _ title: (Row) -> String) -> [Group] {
            var map: [String: Group] = [:]
            for row in rows {
                var g = map[key(row)] ?? Group(key: key(row), title: title(row))
                g.calls += 1
                g.seconds += row.seconds
                if row.known { g.input += row.input ?? 0; g.output += row.output ?? 0 } else { g.unknownCalls += 1 }
                map[key(row)] = g
            }
            return map.values.sorted { ($0.total, $0.key) > ($1.total, $1.key) }
        }
        var byTask = group({ $0.taskID }, { $0.taskTitle })
        for i in byTask.indices {
            let intervals = tasks.first { $0.id == byTask[i].key }?.attempts.compactMap { a -> (Date, Date)? in
                a.state == .queued || a.state == .starting ? nil : (a.startedAt, a.endedAt ?? Date())
            } ?? []
            byTask[i].wallSeconds = Self.union(intervals)
        }
        let known = rows.filter(\.known)
        return Self(rows: rows, input: known.reduce(0) { $0 + ($1.input ?? 0) }, output: known.reduce(0) { $0 + ($1.output ?? 0) },
                    unknown: rows.filter { !$0.known },
                    byProvider: group({ $0.provider.rawValue }, { $0.provider.displayName }),
                    byModel: group({ "\($0.provider.rawValue)/\($0.model)" }, { "\($0.provider.displayName) · \($0.model)" }),
                    byTask: byTask)
    }

    static func union(_ intervals: [(Date, Date)]) -> Double {
        let sorted = intervals.sorted { $0.0 < $1.0 }
        var total = 0.0
        var current: (Date, Date)?
        for (start, end) in sorted {
            if let c = current, start <= c.1 { current = (c.0, max(c.1, end)) }
            else {
                if let c = current { total += c.1.timeIntervalSince(c.0) }
                current = (start, end)
            }
        }
        if let c = current { total += c.1.timeIntervalSince(c.0) }
        return total
    }
}

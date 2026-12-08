import SwiftUI
import HubKit
import HubProviders

private struct FeedCursor: Codable, Equatable, Sendable {
    var messages: Int64?
    var events: Int64?
    static var latest: Self { .init() }
}

private enum FeedEntry: Identifiable, Equatable, Sendable {
    case message(HubMessage), event(HubEvent)
    var id: String {
        switch self {
        case .message(let m): return "m-" + m.id
        case .event(let e):
            if e.kind == "provider.text", e.id.hasPrefix("text/"), let separator = e.id.lastIndex(of: "/") {
                return "e-" + e.id[..<separator]
            }
            return "e-" + e.id
        }
    }
    var date: Date {
        switch self { case .message(let m): return m.createdAt; case .event(let e): return e.createdAt }
    }
}

private struct FeedTail: Equatable, Sendable {
    var message: Int64 = 0
    var event: Int64 = 0

    static func read(store: HubStore, task: HubTask, role: String) throws -> Self {
        let lastMessage = try store.recentConversation(taskID: task.id, role: role, limit: 1).last?.sequence
        let ids = task.attempts.filter { $0.role == role }.map(\.id)
        let lastEvent = try store.recentRoleEvents(taskID: task.id, attemptIDs: ids, includeTaskEvents: role == "lead", limit: 1).last?.sequence
        return Self(message: lastMessage ?? 0, event: lastEvent ?? 0)
    }
}

private struct FeedPage: Equatable, Sendable {
    var entries: [FeedEntry] = []
    var older: FeedCursor?
    var tail = FeedTail()

    static func load(store: HubStore, task: HubTask, role: String, cursor: FeedCursor) throws -> Self {
        let count = 60
        let messages = try store.recentConversation(taskID: task.id, role: role, before: cursor.messages, limit: count + 1)
        let attempts = task.attempts.filter { $0.role == role }.map(\.id)
        let events = try store.recentRoleEvents(taskID: task.id, attemptIDs: attempts, includeTaskEvents: role == "lead",
                                                before: cursor.events, limit: count + 1)
        // Consume the end of each ordered stream. Their sequence numbers are independent;
        // preserving each stream's order also handles identical timestamps and a clock adjustment.
        var messageCount = messages.count
        var eventCount = events.count
        var newestFirst: [FeedEntry] = []
        while newestFirst.count < count, messageCount > 0 || eventCount > 0 {
            if messageCount > 0 && (eventCount == 0 || messages[messageCount - 1].createdAt >= events[eventCount - 1].createdAt) {
                messageCount -= 1
                newestFirst.append(.message(messages[messageCount]))
            } else {
                eventCount -= 1
                newestFirst.append(.event(events[eventCount]))
            }
        }
        let rawPage = newestFirst.reversed()
        let entries = Array(rawPage)
        let tail = FeedTail(message: messages.last?.sequence ?? 0, event: events.last?.sequence ?? 0)
        guard messageCount > 0 || eventCount > 0 else { return Self(entries: entries, tail: tail) }
        var next = FeedCursor(messages: cursor.messages ?? (messages.last.map { $0.sequence + 1 } ?? 0),
                              events: cursor.events ?? (events.last.map { $0.sequence + 1 } ?? 0))
        for entry in rawPage {
            switch entry {
            case .message(let message): next.messages = min(next.messages ?? .max, message.sequence)
            case .event(let event): next.events = min(next.events ?? .max, event.sequence)
            }
        }
        return Self(entries: entries, older: next, tail: tail)
    }
}

private struct FeedBottom: PreferenceKey {
    static var defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct WorkspaceFeed: View {
    let task: HubTask
    let role: String
    @EnvironmentObject private var hub: HubController
    @AppStorage private var savedAnchor: String
    @AppStorage private var savedCursor: Data
    @AppStorage private var seenMessage: Int
    @AppStorage private var seenEvent: Int
    @State private var page = FeedPage()
    @State private var pending: FeedPage?
    @State private var cursor = FeedCursor.latest
    @State private var loaded = false
    @State private var atBottom = true
    @State private var position: String?
    @State private var clock = 0
    @State private var loadError: String?
    @State private var scrollRequest = 0
    @State private var requestedAnchor = ""
    @State private var olderPageHasNews = false

    init(task: HubTask, role: String) {
        self.task = task
        self.role = role
        let key = "workspace.\(task.id).\(role)."
        _savedAnchor = AppStorage(wrappedValue: "", key + "anchor")
        _savedCursor = AppStorage(wrappedValue: Data(), key + "page")
        _seenMessage = AppStorage(wrappedValue: -1, key + "seenMessage")
        _seenEvent = AppStorage(wrappedValue: -1, key + "seenEvent")
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    ScrollView {
                        VStack(spacing: 0) {
                            if page.older != nil {
                                Button("查看更早记录") { navigate(to: page.older ?? .latest) }
                                    .font(.caption).buttonStyle(.link).padding(.vertical, 8)
                            }
                            if let loadError {
                                Text(loadError).font(.caption).foregroundStyle(HubDesign.amber).padding()
                            } else if !loaded {
                                ProgressView().controlSize(.small).padding()
                            } else if page.entries.isEmpty {
                                WorkspaceEmpty(icon: "bubble.left.and.text.bubble.right",
                                               title: "等待\(WorkspaceRole.title(role))的第一条活动",
                                               detail: "对话、工具操作和文件变更会显示在这里。")
                            } else {
                                LazyVStack(alignment: .leading, spacing: 2) {
                                    ForEach(FeedRow.folded(page.entries)) { item in
                                        FeedRow(entry: item.entry, steps: item.steps, role: role,
                                                currentRevision: task.requirementRevision, provider: provider(for: item.entry))
                                            .id(item.id)
                                    }
                                }.scrollTargetLayout().padding(.vertical, 10)
                            }
                            Color.clear.frame(height: 1).id("end")
                                .background(GeometryReader { bottom in
                                    Color.clear.preference(key: FeedBottom.self, value: bottom.frame(in: .named("feed")).maxY)
                                })
                        }.frame(maxWidth: .infinity)
                    }
                    .coordinateSpace(name: "feed")
                    .scrollPosition(id: $position, anchor: .top)
                    .onPreferenceChange(FeedBottom.self) { y in
                        guard loaded, y.isFinite, y < .greatestFiniteMagnitude else { return }
                        atBottom = y <= geometry.size.height + 14
                    }
                    if pending != nil || cursor != .latest {
                        Button {
                            if cursor != .latest { navigate(to: .latest) }
                            else if let pending {
                                page = pending; markSeen(pending.tail)
                                self.pending = nil; savedAnchor = ""; requestedAnchor = ""; scrollRequest += 1
                            }
                        } label: {
                            Label(cursor == .latest || olderPageHasNews ? "有新消息" : "返回最新记录", systemImage: "arrow.down")
                                .font(.caption.weight(.medium)).padding(.horizontal, 9).padding(.vertical, 4)
                        }
                        .buttonStyle(.plain).background(.regularMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.16), radius: 20, y: 12).padding(.bottom, 8)
                    }
                }
                .onChange(of: scrollRequest) { _, _ in
                    Task { @MainActor in
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        if !requestedAnchor.isEmpty, page.entries.contains(where: { $0.id == requestedAnchor }) {
                            proxy.scrollTo(requestedAnchor, anchor: .top)
                        } else { proxy.scrollTo("end", anchor: .bottom) }
                    }
                }
                .onChange(of: position) { _, newValue in
                    if loaded, !atBottom, let newValue { savedAnchor = newValue }
                }
                .onChange(of: atBottom) { _, value in
                    if value { savedAnchor = "" }
                }
                .onAppear {
                    requestedAnchor = savedAnchor
                    if let saved = try? JSONDecoder().decode(FeedCursor.self, from: savedCursor), saved != cursor {
                        cursor = saved
                        clock += 1
                    }
                }
                .task(id: "\(hub.revisionClock).\(clock)") {
                    await reload()
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func provider(for entry: FeedEntry) -> ProviderID? {
        let attemptID: String?
        switch entry {
        case .message(let message): attemptID = message.attemptID
        case .event(let event): attemptID = event.attemptID
        }
        if let attemptID, let attempt = task.attempts.first(where: { $0.id == attemptID }) { return attempt.provider }
        return WorkspaceRole.provider(role, task: task)
    }

    private func markSeen(_ tail: FeedTail) {
        seenMessage = Int(tail.message)
        seenEvent = Int(tail.event)
        olderPageHasNews = false
    }

    private func navigate(to next: FeedCursor) {
        cursor = next
        savedCursor = (try? JSONEncoder().encode(next)) ?? Data()
        savedAnchor = ""
        requestedAnchor = ""
        pending = nil
        loaded = false
        clock += 1
    }

    private func reload() async {
        guard let store = hub.store else { loadError = "任务数据库未连接。"; return }
        let observedCursor = cursor
        let task = task, role = role
        do {
            if observedCursor != .latest {
                let tail = try await Task.detached(priority: .utility) {
                    try FeedTail.read(store: store, task: task, role: role)
                }.value
                guard !Task.isCancelled, observedCursor == cursor else { return }
                if seenMessage < 0 || seenEvent < 0 { markSeen(tail) }
                olderPageHasNews = tail.message > seenMessage || tail.event > seenEvent
                if loaded { return }
            }
            let next = try await Task.detached(priority: .userInitiated) {
                try FeedPage.load(store: store, task: task, role: role, cursor: observedCursor)
            }.value
            guard !Task.isCancelled, observedCursor == cursor else { return }
            loadError = nil
            if !loaded {
                loaded = true; page = next
                if observedCursor == .latest { markSeen(next.tail) }
                scrollRequest += 1
            } else if page != next {
                if atBottom {
                    savedAnchor = ""; requestedAnchor = ""; page = next; markSeen(next.tail)
                    pending = nil; scrollRequest += 1
                } else {
                    pending = next
                }
            }
        } catch { if !Task.isCancelled { loadError = error.localizedDescription } }
    }
}

private struct FeedRow: View {
    let entry: FeedEntry
    let steps: [HubEvent]
    let role: String
    let currentRevision: Int
    let provider: ProviderID?
    @State private var expanded = false

    private enum Style { case userMessage, agentMessage, tool, file, problem, detail, milestone, system }

    private static let milestones: Set<String> = [
        "provider.completed", "attempt.started", "attempt.finished", "attempt.prepared", "task.created", "task.started",
        "task.resumed", "task.pausing", "task.paused", "task.replanning", "integration.started", "verification.started",
        "verification.prepared", "workspace.created", "review.scheduled", "review.revision_scheduled", "plan.created",
        "verification.manual_requested", "message.followup_scheduled", "repair.scheduled", "retry.scheduled",
        "recovery.checkpoint", "task.archived", "task.unarchived", "provider.switched"]
    /// Bookkeeping that only matters when diagnosing the runtime.
    private static let technical: Set<String> = ["verification.process", "attempt.metadata", "process.quiet", "recovery.process",
                                                 "verification.requested", "queue.priority"]

    private var style: Style { Self.style(of: entry) }

    /// What the feed shows: an entry, or a run of runtime bookkeeping folded into one line.
    struct Item: Identifiable {
        var entry: FeedEntry
        var steps: [HubEvent] = []
        /// The first entry's ID, so a run keeps its identity and scroll anchor while it grows.
        var id: String { entry.id }
    }

    /// Dispatching, starting, integrating and runtime details say little one by one and used to bury the
    /// conversation. Consecutive ones become one expandable line.
    static func folded(_ entries: [FeedEntry]) -> [Item] {
        var result: [Item] = []
        for entry in entries {
            guard case .event(let event) = entry, [.milestone, .detail].contains(style(of: entry)) else {
                result.append(Item(entry: entry))
                continue
            }
            // "Integration finished" follows at once and says it all.
            if event.kind == "integration.started" { continue }
            if let last = result.last, !last.steps.isEmpty { result[result.count - 1].steps.append(event) }
            else { result.append(Item(entry: entry, steps: [event])) }
        }
        return result
    }

    private static func style(of entry: FeedEntry) -> Style {
        switch entry {
        case .message(let message): return message.sender == "user" ? .userMessage : .agentMessage
        case .event(let event):
            if Self.technical.contains(event.kind) { return .detail }
            switch event.kind.components(separatedBy: ".").last ?? event.kind {
            case "text": return .agentMessage
            case "tool": return .tool
            case "file": return .file
            case "failure", "failed", "permission": return .problem
            case "diagnostic", "usage", "session": return .detail
            default:
                if Self.milestones.contains(event.kind) { return .milestone }
                return event.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .milestone : .system
            }
        }
    }

    private func eventTitle(_ kind: String) -> String {
        switch kind {
        case "task.created": return "任务已创建"
        case "task.started": return "任务已开始"
        case "task.resumed": return "任务已继续"
        case "task.pausing": return "任务正在暂停"
        case "task.paused": return "任务已暂停"
        case "task.replanning": return "重新规划"
        case "task.cancelled": return "任务已取消"
        case "task.completed": return "任务已完成"
        case "task.needs_user": return "需要你处理"
        case "plan.created": return "分工计划已生成"
        case "workspace.created": return "已建立任务工作树"
        case "attempt.prepared": return "已分派"
        case "attempt.started": return "开始执行"
        case "attempt.finished": return "本轮执行结束"
        case "integration.started": return "开始整合"
        case "integration.finished": return "已整合进任务分支"
        case "requirements.revised": return "需求已更新"
        case "verification.started", "verification.prepared": return "准备验证"
        case "verification.result": return "验证结果"
        case "verification.manual_requested": return "等待人工验收"
        case "verification.confirmed": return "已确认验收"
        case "verification.waived": return "已豁免检查"
        case "review.scheduled": return "安排交叉审查"
        case "review.revision_scheduled": return "按审查意见安排修改"
        case "review.issue_dismissed": return "已驳回审查意见"
        case "review.issue_restored": return "已恢复审查意见"
        case "repair.scheduled": return "安排修复"
        case "retry.scheduled": return "将重试"
        case "message.followup_scheduled": return "安排处理补充消息"
        case "provider.completed": return "本轮 CLI 已结束"
        case "provider.permission": return "权限请求"
        case "provider.switched": return "已切换连接"
        case "result.adopted": return "已采用成果"
        default: return kind.hasSuffix("failure") || kind.hasSuffix("failed") ? "运行问题" : "任务活动"
        }
    }

    private var time: some View {
        Text(entry.date, format: .dateTime.hour().minute()).font(.caption2.monospacedDigit()).foregroundStyle(HubDesign.muted)
            .help(entry.date.formatted(date: .abbreviated, time: .standard))
    }

    /// Lines up secondary rows with the text of messages, past the avatar.
    private static let gutter: CGFloat = 34

    var body: some View {
        Group {
            switch entry {
            case .message(let message): messageRow(message)
            case .event(let event): if steps.isEmpty { eventRow(event) } else { stepsRow }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, [.tool, .file].contains(style) ? 1.5 : steps.isEmpty ? 9 : 4)
    }

    private func speaker(_ name: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(name).font(.callout.weight(.semibold)).foregroundStyle(HubDesign.ink)
            if let provider { Text(provider.displayName).font(.caption).foregroundStyle(HubDesign.muted) }
            Spacer(minLength: 3)
            time
        }
    }

    @ViewBuilder private func messageRow(_ message: HubMessage) -> some View {
        if message.sender == "user" {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    Text("你 → " + WorkspaceRole.title(message.recipient)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(message.requirementRevision != currentRevision && message.delivery == .queued ? "旧版未送达" : WorkspaceRole.delivery(message.delivery))
                        .font(.caption2).foregroundStyle(.tertiary)
                    time
                }
                HStack {
                    Spacer(minLength: 48)
                    prose(message.text)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(HubDesign.accentSoft, in: RoundedRectangle(cornerRadius: HubDesign.radiusLG, style: .continuous))
                }
                revision(message.requirementRevision)
            }
        } else {
            agent(text: message.text, name: WorkspaceRole.title(message.sender), revisionNumber: message.requirementRevision)
        }
    }

    private func agent(text: String, name: String, revisionNumber: Int) -> some View {
        let parts = ReviewRules.split(text)
        return HStack(alignment: .top, spacing: 10) {
            ProviderAvatar(provider: provider, size: 24)
            VStack(alignment: .leading, spacing: 5) {
                speaker(name)
                if !parts.prose.isEmpty { prose(parts.prose) }
                if let verdict = parts.verdict { ReviewVerdictCard(verdict: verdict) }
                revision(revisionNumber)
            }
        }
    }

    private var stepsRow: some View {
        // Runtime details have no name of their own; the line is named by the steps around them.
        let named = steps.filter { !Self.technical.contains($0.kind) && Self.style(of: .event($0)) == .milestone }.map { eventTitle($0.kind) }
        let summary = named.last ?? "运行详情"
        return VStack(alignment: .leading, spacing: 6) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 12)
                    Text(summary + (steps.count > 1 ? " · 共 \(steps.count) 步" : "")).font(.caption).lineLimit(1)
                    Spacer(minLength: 3)
                    time
                }.foregroundStyle(HubDesign.muted).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("运行记录，\(summary)，共 \(steps.count) 步")
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            if expanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(steps) { step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(step.createdAt, format: .dateTime.hour().minute().second()).font(.caption2.monospacedDigit())
                            VStack(alignment: .leading, spacing: 1) {
                                Text(Self.style(of: .event(step)) == .detail ? "运行详情" : eventTitle(step.kind)).font(.caption)
                                if !step.detail.isEmpty {
                                    Text(step.detail).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }.foregroundStyle(HubDesign.muted).padding(.leading, 18)
            }
        }
        .padding(.leading, Self.gutter)
    }

    @ViewBuilder private func eventRow(_ event: HubEvent) -> some View {
        switch style {
        case .agentMessage:
            agent(text: event.detail, name: WorkspaceRole.title(role), revisionNumber: event.requirementRevision)
        case .tool, .file:
            let parts = Self.split(event.detail)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: style == .file ? "doc" : Self.toolSymbol(parts.status))
                    .font(.caption2).frame(width: 12)
                    .foregroundStyle(Self.isFailure(parts.status) ? HubDesign.amber : HubDesign.faint)
                    .help(parts.status.isEmpty ? "" : "状态：" + parts.status)
                Text(parts.name).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(expanded ? nil : 1).truncationMode(.middle).textSelection(.enabled)
                    .onTapGesture(count: 2) { expanded.toggle() }
                    .help(event.detail)
                Spacer(minLength: 3)
                time
            }
            .padding(.leading, Self.gutter)
        case .problem:
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label(eventTitle(event.kind), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(HubDesign.amber)
                    Spacer(minLength: 3); time
                }
                collapsible(event.detail, monospaced: false)
            }
            .padding(10)
            .background(HubDesign.canvas, in: RoundedRectangle(cornerRadius: HubDesign.radiusMD, style: .continuous))
            .padding(.leading, Self.gutter)
        case .detail, .milestone:
            EmptyView() // Always folded into `stepsRow`.
        case .system, .userMessage:
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(eventTitle(event.kind)).font(.caption.weight(.semibold))
                        .foregroundStyle(event.kind == "task.needs_user" ? HubDesign.amber : HubDesign.muted)
                    Spacer(minLength: 3); time
                }
                if event.kind == "integration.finished" {
                    Text(event.detail.split(separator: "\n").joined(separator: "  ·  "))
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(3)
                } else {
                    collapsible(event.detail, monospaced: false)
                }
                revision(event.requirementRevision)
            }
            .padding(.leading, Self.gutter)
        }
    }

    @ViewBuilder private func collapsible(_ body: String, monospaced: Bool) -> some View {
        if body.count > 900 {
            DisclosureGroup(isExpanded: $expanded) {
                Text(body).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text(String(body.prefix(160))).font(.callout).lineLimit(3)
            }
        } else if !body.isEmpty {
            Text(body).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Agent prose with light Markdown: inline styles and headings, rendered without a web view.
    @ViewBuilder private func prose(_ body: String) -> some View {
        if body.count > 1600 && !expanded {
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.markdown(String(body.prefix(600)) + "…")).font(.body).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button("展开全文") { expanded = true }.buttonStyle(.link).font(.caption)
            }
        } else {
            Text(Self.markdown(body)).font(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    static func markdown(_ body: String) -> AttributedString {
        var result = AttributedString()
        let lines = body.components(separatedBy: "\n")
        for (index, raw) in lines.enumerated() {
            var line = raw
            var heading = false
            if let range = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                line.removeSubrange(range); heading = true
            }
            var part = (try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString(line)
            if heading { part.font = .body.weight(.semibold) }
            result += part
            if index < lines.count - 1 { result += AttributedString("\n") }
        }
        return result
    }

    static func split(_ detail: String) -> (name: String, status: String) {
        guard let range = detail.range(of: " · ", options: .backwards) else { return (detail, "") }
        return (String(detail[..<range.lowerBound]), String(detail[range.upperBound...]))
    }

    static func isFailure(_ status: String) -> Bool {
        let value = status.lowercased()
        return ["fail", "error", "denied", "reject"].contains { value.contains($0) }
    }

    static func toolSymbol(_ status: String) -> String {
        let value = status.lowercased()
        if isFailure(value) { return "xmark.circle" }
        if ["done", "complete", "success", "succeeded", "ok", "result"].contains(where: { value.contains($0) }) { return "checkmark" }
        if value.isEmpty { return "terminal" }
        return "circle.dotted"
    }

    @ViewBuilder private func revision(_ number: Int) -> some View {
        if number != currentRevision { Text("历史需求 · 第 \(number) 版").font(.caption2).foregroundStyle(.tertiary) }
    }
}

/// A reviewer's structured verdict, shown as a card instead of its JSON.
struct ReviewVerdictCard: View {
    let verdict: ReviewRules.Parsed
    @State private var open = false

    var body: some View {
        let effectiveMust = verdict.issues.filter { $0.severity == .must }.count
        let shown = open ? verdict.issues : Array(verdict.issues.prefix(4))
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HubPill(text: HubDesign.verdictTitle(verdict.verdict == .pass && effectiveMust > 0 ? .revise : verdict.verdict),
                        color: HubDesign.verdictColor(verdict.verdict == .pass && effectiveMust > 0 ? .revise : verdict.verdict), filled: true)
                Text(verdict.summary).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            }
            if !verdict.resolved.isEmpty {
                Label("已解决 " + verdict.resolved.joined(separator: "、"), systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(HubDesign.green)
            }
            ForEach(shown) { issue in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    HubPill(text: HubDesign.severityTitle(issue.severity), color: HubDesign.severityColor(issue.severity))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(issue.problem).font(.callout).fixedSize(horizontal: false, vertical: true)
                        if let anchor = issue.anchor {
                            Text("「\(anchor)」" + (issue.path.map { " · " + $0 } ?? ""))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
            if verdict.issues.count > 4 {
                Button(open ? "收起" : "还有 \(verdict.issues.count - 4) 条") { open.toggle() }.buttonStyle(.link).font(.caption)
            }
            ForEach(verdict.questions, id: \.self) { question in
                Label(question, systemImage: "questionmark.circle").font(.callout).foregroundStyle(HubDesign.amber)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HubDesign.canvas, in: RoundedRectangle(cornerRadius: HubDesign.radiusMD, style: .continuous))
    }
}


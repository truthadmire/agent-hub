import HubKit
import HubProviders
import SwiftUI

// MARK: - Workflow lanes

/// The task as lanes (Planner / Hub, each connection, acceptance) with dependency lines. Selecting a step
/// shows who ran it, its inputs and deliverables, its checks and its attempts.
struct WorkflowLanesView: View {
    let task: HubTask
    @State private var selected: String?
    private static let rowHeight: CGFloat = 96
    private static let nodeSize = CGSize(width: 176, height: 64)

    var body: some View {
        let lanes = WorkflowLanes.build(task)
        HStack(alignment: .top, spacing: 0) {
            ScrollView([.horizontal, .vertical]) {
                if lanes.nodes.isEmpty {
                    Text("计划生成后在这里显示流程。").foregroundStyle(.secondary).padding(30)
                } else {
                    canvas(lanes).padding(16)
                }
            }
            if let id = selected, let node = lanes.nodes.first(where: { $0.id == id }) {
                Divider()
                FlowStepDetail(task: task, node: node) { selected = nil }.frame(width: 320)
            }
        }
        .accessibilityIdentifier("flow.lanes")
    }

    private func canvas(_ lanes: WorkflowLanes) -> some View {
        let columns = lanes.usedLanes
        let laneWidth: CGFloat = 200
        let rows = (lanes.nodes.map(\.row).max() ?? 0) + 1
        func center(_ node: WorkflowLanes.Node) -> CGPoint {
            let column = CGFloat(columns.firstIndex(of: node.lane) ?? 0)
            return CGPoint(x: column * laneWidth + laneWidth / 2, y: 36 + CGFloat(node.row) * Self.rowHeight + Self.nodeSize.height / 2)
        }
        let width = CGFloat(columns.count) * laneWidth
        let height = 36 + CGFloat(rows) * Self.rowHeight
        return ZStack(alignment: .topLeading) {
            ForEach(Array(columns.enumerated()), id: \.offset) { index, lane in
                VStack(spacing: 0) {
                    Text(lane).font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(height: 28)
                    RoundedRectangle(cornerRadius: HubDesign.radiusMD, style: .continuous).fill(HubDesign.lane).padding(.horizontal, 4)
                }
                .frame(width: laneWidth, height: height)
                .offset(x: CGFloat(index) * laneWidth)
            }
            Path { path in
                for edge in lanes.edges {
                    guard let a = lanes.nodes.first(where: { $0.id == edge.from }), let b = lanes.nodes.first(where: { $0.id == edge.to }) else { continue }
                    let start = CGPoint(x: center(a).x, y: center(a).y + Self.nodeSize.height / 2)
                    let end = CGPoint(x: center(b).x, y: center(b).y - Self.nodeSize.height / 2)
                    path.move(to: start)
                    path.addCurve(to: end, control1: CGPoint(x: start.x, y: start.y + 30), control2: CGPoint(x: end.x, y: end.y - 30))
                }
            }
            .stroke(HubDesign.faint, style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            ForEach(lanes.nodes) { node in
                FlowNodeView(node: node, selected: selected == node.id)
                    .frame(width: Self.nodeSize.width, height: Self.nodeSize.height)
                    .position(center(node))
                    .onTapGesture { selected = node.id }
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}

private struct FlowNodeView: View {
    let node: WorkflowLanes.Node
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(node.title).font(.callout.weight(.medium)).lineLimit(1)
            HStack(spacing: 4) {
                Label(FlowStyle.title(node.status), systemImage: FlowStyle.symbol(node.status))
                    .font(.caption.weight(.medium)).foregroundStyle(FlowStyle.color(node.status)).fixedSize()
                Text("· " + node.executor).font(.caption).foregroundStyle(HubDesign.muted).lineLimit(1)
            }.labelStyle(.titleAndIcon)
        }
        .padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(HubDesign.sheet, in: RoundedRectangle(cornerRadius: HubDesign.radiusMD, style: .continuous))
        .overlay {
            if selected { RoundedRectangle(cornerRadius: HubDesign.radiusMD, style: .continuous).strokeBorder(HubDesign.accentFill, lineWidth: 2) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel("\(node.title)，\(node.lane)，\(FlowStyle.title(node.status))")
        .accessibilityIdentifier("flow.node.\(node.id)")
    }
}

enum FlowStyle {
    static func title(_ s: WorkflowLanes.Status) -> String {
        switch s {
        case .waiting: "等待上游"
        case .ready: "可开始"
        case .running: "运行中"
        case .blocked: "阻塞"
        case .failed: "失败"
        case .passed: "通过"
        }
    }
    static func symbol(_ s: WorkflowLanes.Status) -> String {
        switch s {
        case .waiting: "hourglass"
        case .ready: "circle"
        case .running: "arrow.triangle.2.circlepath"
        case .blocked: "exclamationmark.octagon"
        case .failed: "xmark.circle"
        case .passed: "checkmark.circle"
        }
    }
    static func color(_ s: WorkflowLanes.Status) -> Color {
        switch s {
        case .waiting, .ready: HubDesign.faint
        case .running: HubDesign.activity
        case .blocked: HubDesign.amber
        case .failed: HubDesign.red
        case .passed: HubDesign.green
        }
    }
}

private struct FlowStepDetail: View {
    let task: HubTask
    let node: WorkflowLanes.Node
    let close: () -> Void

    var body: some View {
        let item = task.plan?.items.first { $0.id == node.id }
        let attempts = task.attempts.filter { $0.itemID == node.id }
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(node.title).font(.headline)
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.borderless).accessibilityLabel("关闭步骤详情")
                }
                field("执行者", node.executor)
                field("状态", FlowStyle.title(node.status))
                if let item {
                    field("依赖", item.dependencies.isEmpty ? "无" : item.dependencies.joined(separator: "、"))
                    field("写入范围", item.writeScope.isEmpty ? "只读" : item.writeScope.joined(separator: ", "))
                    if !item.inputs.isEmpty { field("输入", item.inputs.joined(separator: "\n")) }
                    field("交付", item.deliverables.joined(separator: "\n"))
                }
                let checks = node.id == "@verify"
                    ? FlowChecks.currentChecks(task)
                    : task.verifications.filter { $0.actor == "step" && $0.name.hasPrefix("Step · \(node.id) · ") }
                if !checks.isEmpty {
                    Text("检查").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(checks) { check in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(HubPresentation.verificationTitle(check.name)) · \(HubPresentation.verificationStateTitle(check.state))").font(.caption.weight(.medium))
                            Text("\(check.command.joined(separator: " ")) · 退出码 \(check.exitCode.map(String.init) ?? "—") · 提交 \(check.snapshot.prefix(10))")
                                .font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
                if !attempts.isEmpty {
                    Text("尝试").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(attempts) { a in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(a.id.prefix(8)) · \(a.provider.displayName) · \(a.model ?? "默认模型") · \(a.state.rawValue)").font(.caption.weight(.medium))
                            Text("输入 \(a.inputTokens.map(String.init) ?? "未知") · 输出 \(a.outputTokens.map(String.init) ?? "未知")"
                                 + (a.promptBytes.map { " · 工作单 \($0) 字节" } ?? "")).font(.caption2).foregroundStyle(.secondary)
                            if let commit = a.integratedCommit ?? a.workspace?.snapshot { Text("提交 \(commit.prefix(12))").font(.caption2.monospaced()) }
                            if !a.changedPaths.isEmpty { Text("产物：" + a.changedPaths.joined(separator: ", ")).font(.caption2) }
                            if let failure = a.failure { Text(failure).font(.caption2).foregroundStyle(HubDesign.amber).lineLimit(6) }
                        }
                    }
                }
            }.padding(14).textSelection(.enabled)
        }
        .accessibilityIdentifier("flow.detail")
    }

    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

enum FlowChecks {
    static func currentChecks(_ task: HubTask) -> [HubVerification] {
        let snapshot = task.workspace?.snapshot ?? ""
        var latest: [String: HubVerification] = [:]
        for check in task.verifications where check.requirementRevision == task.requirementRevision && check.snapshot == snapshot
            && check.actor != "step" && !check.name.hasPrefix("Baseline · ") { latest[check.name] = check }
        return latest.values.sorted { $0.name < $1.name }
    }
}

// MARK: - Receipts

struct ReceiptListView: View {
    let task: HubTask

    var body: some View {
        let receipts = (task.receipts ?? []).sorted { $0.at > $1.at }
        let pending = Set(task.unacknowledgedReceipts.map(\.id))
        VStack(alignment: .leading, spacing: 6) {
            Text("派发记录").font(.headline)
            if receipts.isEmpty { Text("尚无派发记录。").font(.caption).foregroundStyle(.secondary) }
            ForEach(receipts.prefix(120)) { r in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title(r.kind)).font(.caption.weight(.medium))
                        .foregroundStyle(color(r.kind)).frame(width: 44, alignment: .leading)
                    Text(r.at, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second()).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    Text("\(r.sender) → \(r.receiver)").font(.caption)
                    if let step = r.stepID { Text(step).font(.caption2.monospaced()).foregroundStyle(.secondary) }
                    if let attempt = r.attemptID { Text("尝试 \(attempt.prefix(8))").font(.caption2.monospaced()).foregroundStyle(.secondary) }
                    if pending.contains(r.id) { Text("待确认").font(.caption2.weight(.semibold)).foregroundStyle(HubDesign.amber) }
                    if let reason = r.reason { Text(reason).font(.caption2).foregroundStyle(r.kind == .nack ? HubDesign.amber : .secondary).lineLimit(2) }
                    Spacer(minLength: 0)
                }
                .help("\(r.kind.rawValue.uppercased()) · 关联 ID：\(r.correlationID)")
                .accessibilityIdentifier("receipt.\(r.kind.rawValue)")
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func color(_ kind: HubReceipt.Kind) -> Color {
        switch kind { case .syn: HubDesign.muted; case .ack: HubDesign.ink; case .nack: HubDesign.red; case .done: HubDesign.green }
    }

    private func title(_ kind: HubReceipt.Kind) -> String {
        switch kind { case .syn: "已派发"; case .ack: "已确认"; case .nack: "已退回"; case .done: "已完成" }
    }
}

struct WorkflowFlowTab: View {
    let task: HubTask
    var body: some View {
        VSplitView {
            WorkflowLanesView(task: task).frame(minHeight: 260)
            ScrollView { ReceiptListView(task: task) }.frame(minHeight: 140)
        }
    }
}

// MARK: - Usage overview

struct UsageOverviewView: View {
    @EnvironmentObject private var hub: HubController
    @State private var grouping = "task"
    @State private var expanded: String?

    var body: some View {
        let overview = UsageOverview.build(hub.tasks)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                Text("跨任务 Token 统计").font(.title2.bold())
                metric("已知输入", overview.input)
                metric("已知输出", overview.output)
                metric("尝试", overview.rows.count)
                VStack(alignment: .leading) {
                    Text("用量未知").font(.caption).foregroundStyle(.secondary)
                    Text("\(overview.unknown.count) 次").font(.title3.monospacedDigit())
                }.accessibilityIdentifier("usage.unknown")
                Spacer()
            }
            Text(UsageOverview.basis).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("分组", selection: $grouping) {
                Text("按任务").tag("task"); Text("按模型").tag("model"); Text("按连接").tag("provider")
            }.pickerStyle(.segmented).fixedSize()
            List {
                header
                ForEach(groups(overview)) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        row(group)
                            .contentShape(Rectangle())
                            .onTapGesture { expanded = expanded == group.key ? nil : group.key }
                        if expanded == group.key {
                            ForEach(overview.rows.filter { key(for: $0) == group.key }) { attempt in attemptRow(attempt) }
                        }
                    }
                }
                if !overview.unknown.isEmpty {
                    Section("用量未知的尝试（未计入合计）") {
                        ForEach(overview.unknown) { attemptRow($0) }
                    }
                }
            }
            .accessibilityIdentifier("usage.list")
        }
        .padding(18)
        .frame(minWidth: 760, minHeight: 520)
    }

    private func groups(_ o: UsageOverview) -> [UsageOverview.Group] {
        switch grouping { case "model": o.byModel; case "provider": o.byProvider; default: o.byTask }
    }

    private func key(for row: UsageOverview.Row) -> String {
        switch grouping { case "model": "\(row.provider.rawValue)/\(row.model)"; case "provider": row.provider.rawValue; default: row.taskID }
    }

    private var header: some View {
        HStack {
            Text(grouping == "task" ? "任务（按用量排序）" : grouping == "model" ? "模型" : "连接").frame(maxWidth: .infinity, alignment: .leading)
            Text("输入").frame(width: 90, alignment: .trailing)
            Text("输出").frame(width: 80, alignment: .trailing)
            Text("调用").frame(width: 50, alignment: .trailing)
            Text("耗时").frame(width: 80, alignment: .trailing)
            if grouping == "task" { Text("并行耗时").frame(width: 80, alignment: .trailing) }
        }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
    }

    private func row(_ g: UsageOverview.Group) -> some View {
        HStack {
            Text(g.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text("\(g.input)").frame(width: 90, alignment: .trailing)
            Text("\(g.output)").frame(width: 80, alignment: .trailing)
            Text("\(g.calls)" + (g.unknownCalls > 0 ? "*" : "")).frame(width: 50, alignment: .trailing)
                .help(g.unknownCalls > 0 ? "其中 \(g.unknownCalls) 次用量未知" : "")
            Text(duration(g.seconds)).frame(width: 80, alignment: .trailing)
            if grouping == "task" { Text(g.wallSeconds.map(duration) ?? "—").frame(width: 80, alignment: .trailing) }
        }.font(.callout.monospacedDigit())
    }

    private func attemptRow(_ r: UsageOverview.Row) -> some View {
        HStack {
            Text("↳ \(r.attemptID.prefix(8)) · \(r.stepID) · \(r.provider.displayName) · \(r.model)").font(.caption).lineLimit(1)
            Spacer()
            Text(r.input.map(String.init) ?? "未知").frame(width: 90, alignment: .trailing)
            Text(r.output.map(String.init) ?? "未知").frame(width: 80, alignment: .trailing)
            Button("打开任务") { hub.selectedProjectID = hub.tasks.first { $0.id == r.taskID }?.projectID; hub.selectedTaskID = r.taskID }
                .buttonStyle(.link).font(.caption)
        }.font(.caption.monospacedDigit()).padding(.leading, 12)
    }

    private func metric(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text("\(value)").font(.title3.monospacedDigit())
        }
    }

    private func duration(_ s: Double) -> String { s < 60 ? String(format: "%.1f 秒", s) : String(format: "%.1f 分", s / 60) }
}

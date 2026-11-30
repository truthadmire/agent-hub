import HubKit
import HubProviders
import SwiftUI

/// Settings: the saved workflow presets, with an editor. A save under the same name raises the version;
/// running tasks keep the version they started with.
struct SettingsPresetsGroup: View {
    @EnvironmentObject private var hub: HubController
    @State private var presets: [HubWorkflowPreset] = []
    @State private var editing: HubWorkflowPreset?
    @State private var error = ""

    var body: some View {
        SettingsGroup(title: "工作流预设") {
            Text("预设一起保存步骤与依赖、角色、连接、模型与推理强度、参考文件、读写范围、步骤验收、整体检查和终审规则。新建任务或从其他 agent 对话派单时都可选用。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(presets) { preset in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(preset.name) · v\(preset.version)").font(.callout.weight(.medium))
                        Text(PresetSummary.line(preset)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Button("编辑") { editing = preset }.accessibilityIdentifier("preset.edit.\(preset.id)")
                    if (try? hub.store?.presets().contains { $0.id == preset.id }) == true {
                        Button(role: .destructive) { remove(preset) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).accessibilityLabel("删除预设 \(preset.name)")
                    }
                }
                Divider()
            }
            Button("新建预设…") {
                var draft = HubWorkflowPreset.webFullstack
                draft.id = UUID().uuidString
                draft.name = "新预设"
                editing = draft
            }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(HubDesign.amber) }
        }
        .onAppear(perform: reload)
        .sheet(item: $editing) { preset in
            PresetEditor(preset: preset) { saved in
                do { try hub.savePreset(saved); editing = nil; reload() } catch { return error.localizedDescription }
                return nil
            }
        }
    }

    private func reload() { presets = hub.presets() }

    private func remove(_ preset: HubWorkflowPreset) {
        do { try hub.deletePreset(preset.id); reload() } catch { self.error = error.localizedDescription }
    }
}

enum PresetSummary {
    static func line(_ p: HubWorkflowPreset) -> String {
        var parts: [String] = []
        if let planner = p.planner { parts.append("Planner：\(planner.provider.displayName)") }
        parts.append(p.stages.map { "\($0.title)（\($0.provider?.displayName ?? "角色默认")）" }.joined(separator: " → "))
        if p.reviewRounds > 0, let r = p.reviewer {
            parts.append("终审 \(r.provider.displayName) 最多 \(p.reviewRounds) 轮" + (p.independentReview ? "，独立" : ""))
        }
        return parts.joined(separator: " · ")
    }

    static func list(_ values: [String]) -> String { values.joined(separator: ", ") }
    static func parse(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "\n" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    /// One command per line, arguments separated by spaces.
    static func commands(_ text: String) -> [[String]] {
        text.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }.filter { !$0.isEmpty }
    }
    static func commandText(_ values: [[String]]) -> String { values.map { $0.joined(separator: " ") }.joined(separator: "\n") }
}

/// Edits one preset. Lists are comma separated; commands one per line.
struct PresetEditor: View {
    @State var preset: HubWorkflowPreset
    let save: (HubWorkflowPreset) -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("编辑预设").font(.title2.bold())
                Spacer()
                Text("当前 v\(preset.version)，保存后如有改动升为新版本").font(.caption).foregroundStyle(.secondary)
            }.padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TextField("名称", text: $preset.name).textFieldStyle(.roundedBorder).accessibilityIdentifier("preset.name")
                    agentRow("Planner", agent: $preset.planner, optional: true)
                    ForEach($preset.stages) { $stage in stageEditor($stage) }
                    HStack {
                        Button("添加步骤") {
                            preset.stages.append(HubPresetStage(id: "step\(preset.stages.count + 1)", title: "新步骤", role: "backend"))
                        }
                        if preset.stages.count > 1 { Button("删除最后一步", role: .destructive) { preset.stages.removeLast() } }
                    }
                    Divider()
                    labeled("参考文件") {
                        TextField("项目相对路径，逗号分隔", text: Binding(get: { PresetSummary.list(preset.referenceFiles) },
                                                                set: { preset.referenceFiles = PresetSummary.parse($0) }))
                    }
                    labeled("整体验收命令") {
                        TextField("每行一条，留空用项目检查", text: Binding(get: { PresetSummary.commandText(preset.checks) },
                                                                 set: { preset.checks = PresetSummary.commands($0) }), axis: .vertical)
                    }
                    agentRow("终审", agent: $preset.reviewer, optional: true)
                    HStack {
                        Stepper("终审最多 \(preset.reviewRounds) 轮", value: $preset.reviewRounds, in: 0...4)
                        Toggle("审查者须与终稿作者分离", isOn: $preset.independentReview)
                        Toggle("审查者可直接改定", isOn: $preset.reviewerRevises)
                    }.font(.callout)
                    if !error.isEmpty { Text(error).foregroundStyle(HubDesign.amber).font(.callout) }
                }.padding(18)
            }
            Divider()
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { error = save(preset) ?? "" }.buttonStyle(.borderedProminent).accessibilityIdentifier("preset.save")
            }.padding(14)
        }
        .frame(minWidth: 620, minHeight: 560)
    }

    private func labeled<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content().textFieldStyle(.roundedBorder)
        }
    }

    private func agentRow(_ title: String, agent: Binding<HubPresetAgent?>, optional: Bool) -> some View {
        HStack {
            Text(title).frame(width: 64, alignment: .leading)
            Picker(title, selection: Binding(get: { agent.wrappedValue?.provider.rawValue ?? "" },
                                             set: { raw in agent.wrappedValue = ProviderID(rawValue: raw).map {
                                                 HubPresetAgent(provider: $0, model: agent.wrappedValue?.model, effort: agent.wrappedValue?.effort) } })) {
                if optional { Text("不使用").tag("") }
                ForEach(ProviderID.allCases) { Text($0.displayName).tag($0.rawValue) }
            }.labelsHidden().frame(width: 150)
            TextField("模型（留空用默认）", text: Binding(get: { agent.wrappedValue?.model ?? "" },
                                                set: { agent.wrappedValue?.model = $0.isEmpty ? nil : $0 })).textFieldStyle(.roundedBorder)
            effortPicker(Binding(get: { agent.wrappedValue?.effort }, set: { agent.wrappedValue?.effort = $0 }),
                             provider: agent.wrappedValue?.provider)
        }
    }

    private func effortPicker(_ value: Binding<String?>, provider: ProviderID?) -> some View {
        Picker("推理强度", selection: Binding(get: { value.wrappedValue ?? "" }, set: { value.wrappedValue = $0.isEmpty ? nil : $0 })) {
            Text("默认强度").tag("")
            ForEach(HubWorkflowPreset.reasoningEfforts, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden().frame(width: 110).disabled(provider != nil && provider != .codex)
        .help(provider == .codex || provider == nil ? "推理强度（Codex 支持）" : "该连接的强度由模型变体决定，例如 -high")
    }

    private func stageEditor(_ stage: Binding<HubPresetStage>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("ID", text: stage.id).frame(width: 110)
                TextField("标题", text: stage.title)
                Picker("角色", selection: stage.role) {
                    ForEach(PlanRules.roles, id: \.self) { Text(boardRoleName($0)).tag($0) }
                }.labelsHidden().frame(width: 90)
            }.textFieldStyle(.roundedBorder)
            HStack {
                Picker("连接", selection: Binding(get: { stage.wrappedValue.provider?.rawValue ?? "" },
                                               set: { stage.wrappedValue.provider = ProviderID(rawValue: $0) })) {
                    Text("角色默认").tag("")
                    ForEach(ProviderID.allCases) { Text($0.displayName).tag($0.rawValue) }
                }.labelsHidden().frame(width: 150)
                TextField("模型", text: Binding(get: { stage.wrappedValue.model ?? "" }, set: { stage.wrappedValue.model = $0.isEmpty ? nil : $0 }))
                    .textFieldStyle(.roundedBorder)
                effortPicker(stage.effort, provider: stage.wrappedValue.provider)
            }
            HStack {
                TextField("依赖步骤 ID", text: Binding(get: { PresetSummary.list(stage.wrappedValue.dependencies) },
                                                   set: { stage.wrappedValue.dependencies = PresetSummary.parse($0) }))
                TextField("写入范围", text: Binding(get: { PresetSummary.list(stage.wrappedValue.writeScope) },
                                                set: { stage.wrappedValue.writeScope = PresetSummary.parse($0) }))
                    .accessibilityIdentifier("preset.stage.\(stage.wrappedValue.id).write")
                TextField("读取范围", text: Binding(get: { PresetSummary.list(stage.wrappedValue.readScope) },
                                                set: { stage.wrappedValue.readScope = PresetSummary.parse($0) }))
            }.textFieldStyle(.roundedBorder)
            TextField("步骤验收命令，每行一条", text: Binding(get: { PresetSummary.commandText(stage.wrappedValue.checks) },
                                                    set: { stage.wrappedValue.checks = PresetSummary.commands($0) }), axis: .vertical)
                .textFieldStyle(.roundedBorder)
        }
        .padding(10)
        .background(HubDesign.fill, in: RoundedRectangle(cornerRadius: HubDesign.radiusSM, style: .continuous))
    }
}

/// The task pack before dispatch: what will run, who runs each step, what each may write, how it is accepted.
/// Write scopes can be adjusted here for this task only; previewing again shows what changed.
struct TaskPackSheet: View {
    let preview: TaskPackPreview
    let changes: [String]
    @Binding var preset: HubWorkflowPreset?
    let repreview: () -> Void
    let dispatch: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("任务包预览").font(.title2.bold())
                    Text("只预览：没有启动任何 worker，也没有调用模型。").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("配置 \(preview.digest)").font(.caption.monospaced()).foregroundStyle(.secondary)
            }.padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !changes.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("与上次预览相比").font(.caption.weight(.semibold))
                            ForEach(changes, id: \.self) { Text("• " + $0).font(.caption) }
                        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(HubDesign.accentSoft, in: RoundedRectangle(cornerRadius: HubDesign.radiusSM))
                            .accessibilityIdentifier("pack.changes")
                    }
                    row("项目", preview.project)
                    row("目标", preview.goal)
                    if !preview.acceptance.isEmpty { row("验收条件", preview.acceptance.joined(separator: "\n")) }
                    row("参考文件", preview.references.isEmpty ? "无" : preview.references.joined(separator: "、"))
                    row("预设", preview.preset.map { "\($0) v\(preview.presetVersion ?? 1)" } ?? "未指定")
                    if let planner = preview.planner { row("Planner", agent(planner)) }
                    if let note = preview.stepsNote { row("步骤", note) }
                    if let reasons = preview.planReasons, !reasons.isEmpty { row("为什么这样安排", reasons.joined(separator: "\n")) }
                    ForEach(Array(preview.steps.enumerated()), id: \.offset) { index, step in stepView(index, step) }
                    row("整体验收命令", preview.checks.isEmpty ? "无可执行检查，完成时需人工确认" : preview.checks.joined(separator: "\n"))
                    row("终审", preview.finalReview + (preview.reviewer.map { " · " + agent($0) } ?? ""))
                    if !preview.runtimeDecided.isEmpty {
                        row(TaskPackPreview.runtime, preview.runtimeDecided.joined(separator: "；"))
                    }
                }.padding(18)
            }
            Divider()
            HStack {
                Button("返回修改") { dismiss() }
                Spacer()
                if preset != nil { Button("按修改重新预览", action: repreview).accessibilityIdentifier("pack.repreview") }
                Button("正式派发") { dispatch() }.buttonStyle(.borderedProminent).accessibilityIdentifier("pack.dispatch")
            }.padding(14)
        }
        .frame(minWidth: 600, minHeight: 560)
    }

    private func agent(_ a: TaskPackPreview.Agent) -> String { "\(a.provider) · \(a.model) · 推理强度 \(a.effort)" }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 92, alignment: .leading)
            Text(value).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stepView(_ index: Int, _ step: TaskPackPreview.Step) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(index + 1). \(step.title)").font(.callout.weight(.semibold))
            Text("\(boardRoleName(step.role)) · \(step.provider) · \(step.model) · 推理强度 \(step.effort)").font(.caption)
            Text("依赖：" + (step.dependencies.isEmpty ? "无，可并行" : step.dependencies.joined(separator: "、"))).font(.caption)
            HStack {
                Text("写入范围").font(.caption)
                TextField("写入范围", text: Binding(
                    get: { preset?.stages.first { $0.id == step.id }.map { PresetSummary.list($0.writeScope) } ?? PresetSummary.list(step.writeScope) },
                    set: { text in
                        guard let i = preset?.stages.firstIndex(where: { $0.id == step.id }) else { return }
                        preset?.stages[i].writeScope = PresetSummary.parse(text)
                    }))
                    .textFieldStyle(.roundedBorder).font(.caption).disabled(preset == nil)
                    .accessibilityIdentifier("pack.write.\(step.id)")
            }
            Text("读取范围：" + step.readScope.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
            if !step.checks.isEmpty { Text("步骤验收：" + step.checks.joined(separator: "；")).font(.caption) }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(HubDesign.fill, in: RoundedRectangle(cornerRadius: HubDesign.radiusSM, style: .continuous))
    }
}

extension TaskPackPreview: Identifiable {
    public var id: String { digest }
}

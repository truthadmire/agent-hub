import HubProviders
import SwiftUI

/// First-run page. Two concrete steps in the order they are needed, with the real connection state.
struct BoardWelcome: View {
    @EnvironmentObject private var hub: HubController
    let importing: Bool
    let importProject: () -> Void
    let newProject: () -> Void
    let connections: () -> Void

    private var readyCount: Int { hub.connections.values.filter(\.configured).count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(spacing: 14) {
                    HubMark(size: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("开始使用 Agent Hub").font(.title2.weight(.semibold))
                        Text("连接至少一个编码工具，再导入一个 Git 仓库。").foregroundStyle(.secondary)
                    }
                }

                step(1, title: "连接编码工具", done: readyCount > 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(ProviderID.allCases.enumerated()), id: \.element) { index, provider in
                            connectionRow(provider)
                            if index < ProviderID.allCases.count - 1 { Divider().padding(.leading, 12) }
                        }
                    }.modifier(BoardCardSurface())
                    Button("管理连接…", action: connections).controlSize(.small)
                }

                step(2, title: "导入项目", done: false) {
                    Text("选择一个已有提交的 Git 仓库，或在空目录中初始化新仓库。任务在独立的工作树中执行，原项目保持不变。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button(action: importProject) { Text("导入项目…") }
                            .buttonStyle(.borderedProminent).accessibilityIdentifier("board.import")
                        Button(action: newProject) { Text("新建项目…") }
                            .accessibilityIdentifier("board.newProject")
                        if importing { ProgressView().controlSize(.small) }
                    }.disabled(importing)
                }
            }
            .padding(.horizontal, 40).padding(.vertical, 36)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
        }.background(HubDesign.surface)
    }

    private func step<Content: View>(_ number: Int, title: String, done: Bool, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().strokeBorder(done ? Color.clear : HubDesign.border, lineWidth: 1)
                    .background(Circle().fill(done ? HubDesign.green : Color.clear))
                if done { Image(systemName: "checkmark").font(.caption2.bold()).foregroundStyle(.white) }
                else { Text("\(number)").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
            }.frame(width: 20, height: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline)
                content()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("第 \(number) 步，\(title)\(done ? "，已完成" : "")")
    }

    private func connectionRow(_ provider: ProviderID) -> some View {
        let connection = hub.connections[provider]
        let checking = hub.detectingProviders.contains(provider)
        let description: String
        var color = HubDesign.faint
        if checking { description = "正在检测…" }
        else if let connection {
            if connection.configured { description = "已连接"; color = HubDesign.green }
            else if connection.executable == nil { description = "未安装" }
            else if !connection.compatible { description = "版本不兼容"; color = HubDesign.amber }
            else { description = "需要登录或配置"; color = HubDesign.amber }
        } else { description = "待检测" }
        return Button(action: connections) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.displayName).font(.body.weight(.medium))
                    Text(provider == .dsh ? "使用你的 DeepSeek API key" : "使用本机 CLI 已登录的账号")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(color).frame(width: 7, height: 7)
                    Text(description)
                }.font(.callout).foregroundStyle(.secondary)
            }.padding(.horizontal, 12).padding(.vertical, 9).contentShape(Rectangle())
        }.buttonStyle(.plain).help("打开 \(provider.displayName) 连接设置")
    }
}

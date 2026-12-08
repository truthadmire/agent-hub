import SwiftUI

private enum SettingsSection: String, CaseIterable, Identifiable {
    case connections, team, project, general
    var id: Self { self }

    var title: String {
        switch self {
        case .connections: return "工具连接"
        case .team: return "团队与预算"
        case .project: return "项目设置"
        case .general: return "通用与版本"
        }
    }

    var icon: String {
        switch self {
        case .connections: return "cable.connector"
        case .team: return "person.2"
        case .project: return "folder"
        case .general: return "slider.horizontal.3"
        }
    }
}

struct HubSettingsView: View {
    @EnvironmentObject private var hub: HubController
    @AppStorage("settingsSection") private var section = SettingsSection.connections
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                List(selection: Binding<SettingsSection?>(
                    get: { section },
                    set: { if let newValue = $0 { section = newValue } }
                )) {
                    ForEach(SettingsSection.allCases) { item in
                        Label(item.title, systemImage: item.icon).listItemTint(.monochrome).tag(item)
                    }
                }.listStyle(.sidebar).scrollContentBackground(.hidden)
            }
            .frame(width: 168)
            .background(HubDesign.canvas)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(section.title)
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
                switch section {
                case .connections: SettingsConnectionsView()
                case .team: SettingsTeamView()
                case .project: SettingsProjectView()
                case .general: SettingsGeneralView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(HubDesign.surface)
        }
        .navigationTitle("Agent Hub 设置")
        .frame(minWidth: 728, idealWidth: 804, minHeight: 490, idealHeight: 604)
        .tint(HubDesign.accentFill)
        .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
        .accessibilityIdentifier("hub-settings")
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.callout.weight(.medium)).foregroundStyle(.secondary).padding(.leading, 2)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .modifier(BoardCardSurface())
        }
    }
}

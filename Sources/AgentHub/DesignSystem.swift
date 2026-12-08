import AppKit
import HubKit
import HubProviders
import SwiftUI

/// The Clarity design system: near-white and near-black grounds, one blue accent reserved for
/// things you can click, the platform sans, large soft corners, and separation by surface rather
/// than by lines or shadows. Every value below is a Clarity token (light, dark).
enum HubDesign {
    // Grounds
    /// `surface`: panes and the default ground.
    static let surface = adaptive(0xFFFFFF, 0x000000)
    /// `surface-alt`: the working canvas behind cards, lists and the document page.
    static let canvas = adaptive(0xF5F5F7, 0x161617)
    /// `surface-raised`: cards, rows and the page that sit on `canvas`.
    static let sheet = adaptive(0xFFFFFF, 0x1C1C1E)
    static let panel = sheet
    /// `fill`: segmented tracks, gray buttons, search fields.
    static let fill = adaptive(0xE8E8ED, 0x2C2C2E)
    /// `fill-selected`: the selected segment on a `fill` track.
    static let fillSelected = adaptive(0xFFFFFF, 0x636366)
    /// `separator`: hairlines between rows. Decorative only.
    static let hairline = adaptive(0xD2D2D7, 0x424245)
    static let border = hairline
    /// `control-border` / `control-off`: edges and off states that must hold 3:1.
    static let controlBorder = adaptive(0x86868B, 0x6E6E73)
    static let lane = fill.opacity(0.6)

    // Text
    static let ink = adaptive(0x1D1D1F, 0xF5F5F7)
    /// `ink-secondary`.
    static let muted = adaptive(0x636366, 0xA1A1A6)
    static let faint = adaptive(0x86868B, 0x757578)
    /// Work in progress is not clickable, so it is not blue: it reads in `ink`.
    static let activity = ink

    // Accent: links and actions only
    /// `accent`: links and plain text buttons.
    static let accent = adaptive(0x0066CC, 0x2997FF)
    /// `accent-fill`: filled primary buttons and selected controls.
    static let accentFill = adaptive(0x0071E3, 0x0071E3)
    static let accentSoft = adaptive(0xE5F1FB, 0x0A2A4A)

    // Status, always with a word or icon
    static let green = adaptive(0x1F7A35, 0x30D158)
    static let successFill = adaptive(0x248A3D, 0x30D158)
    static let red = adaptive(0xD70015, 0xFF6961)
    /// `highlight`: warnings and "needs you".
    static let amber = adaptive(0xB25000, 0xFFB340)

    // Shape
    static let radiusXS: CGFloat = 6
    static let radiusSM: CGFloat = 8
    static let radiusMD: CGFloat = 12
    static let radiusLG: CGFloat = 18

    /// Clarity spends colour on actions only, so connections are told apart by monogram, not hue.
    static func providerColor(_ provider: ProviderID?) -> Color { provider == nil ? faint : muted }

    static func providerMonogram(_ provider: ProviderID?) -> String {
        switch provider {
        case .codex: return "Cx"
        case .antigravity: return "Ag"
        case .dsh: return "DS"
        case .workbuddy: return "WB"
        case nil: return "·"
        }
    }

    static func severityColor(_ severity: ReviewSeverity) -> Color {
        switch severity {
        case .must: return red
        case .should: return amber
        case .nit: return muted
        }
    }

    static func severityTitle(_ severity: ReviewSeverity) -> String {
        switch severity { case .must: return "必改"; case .should: return "建议"; case .nit: return "细节" }
    }

    static func verdictTitle(_ verdict: ReviewVerdict) -> String {
        switch verdict { case .pass: return "通过"; case .revise: return "需修改"; case .blocked: return "需补充信息" }
    }

    static func verdictColor(_ verdict: ReviewVerdict) -> Color {
        switch verdict { case .pass: return green; case .revise: return red; case .blocked: return amber }
    }

    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255,
                           alpha: 1)
        })
    }

    static func stateColor(_ state: TaskState) -> Color {
        switch state {
        case .running: return activity
        case .completed: return green
        case .needsUser: return amber
        case .pausing, .paused: return muted
        case .queued, .cancelled: return faint
        }
    }

    static func stateTitle(_ state: TaskState) -> String {
        switch state {
        case .queued: return "待开始"
        case .running: return "进行中"
        case .pausing: return "正在暂停"
        case .paused: return "已暂停"
        case .needsUser: return "需要你"
        case .completed: return "已完成"
        case .cancelled: return "已取消"
        }
    }

    static func stateIcon(_ state: TaskState) -> String {
        switch state {
        case .queued: return "circle.dashed"
        case .running: return "play.circle.fill"
        case .pausing, .paused: return "pause.circle.fill"
        case .needsUser: return "exclamationmark.bubble.fill"
        case .completed: return "checkmark.circle.fill"
        case .cancelled: return "xmark.circle"
        }
    }

    static func phaseTitle(_ phase: TaskPhase) -> String {
        switch phase {
        case .planning: return "规划"
        case .implementing: return "开发"
        case .integrating: return "整合"
        case .verifying: return "验证"
        case .repairing: return "修复"
        }
    }
}

struct HubMark: View {
    var size: CGFloat = 34
    private static let bundleIcon = Bundle.main.url(forResource: "AgentHub", withExtension: "icns")
        .flatMap(NSImage.init(contentsOf:))

    var body: some View {
        Group {
            if let icon = Self.bundleIcon {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Canvas { context, box in
                    let u = box.width / 32
                    let tile = CGRect(origin: .zero, size: box)
                    let shape = Path(roundedRect: tile, cornerRadius: 7 * u)
                    context.fill(shape, with: .linearGradient(Gradient(colors: [
                        Color(red: 0.16, green: 0.39, blue: 0.40), Color(red: 0.08, green: 0.19, blue: 0.23)
                    ]), startPoint: .zero, endPoint: CGPoint(x: 32*u, y: 32*u)))
                    var lanes = Path()
                    for y: CGFloat in [9, 23] {
                        lanes.move(to: CGPoint(x: 7*u, y: y*u))
                        lanes.addLine(to: CGPoint(x: 10.5*u, y: y*u))
                        lanes.addLine(to: CGPoint(x: 17*u, y: 16*u))
                    }
                    lanes.move(to: CGPoint(x: 7*u, y: 16*u))
                    lanes.addLine(to: CGPoint(x: 25*u, y: 16*u))
                    context.stroke(lanes, with: .color(.white.opacity(0.93)),
                                   style: StrokeStyle(lineWidth: 1.8*u, lineCap: .round, lineJoin: .round))
                    let junction = Path(ellipseIn: CGRect(x: 14.5*u, y: 13.5*u, width: 5*u, height: 5*u))
                    context.fill(junction, with: .color(Color(red: 0.15, green: 0.30, blue: 0.32)))
                    context.stroke(junction, with: .color(Color(red: 0.92, green: 0.74, blue: 0.41)), lineWidth: 1.3*u)
                }
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// A status dot and its label. Text always carries the meaning; color only reinforces it.
struct HubStateBadge: View {
    let state: TaskState
    var detail: String? = nil
    var body: some View {
        let color = HubDesign.stateColor(state)
        HStack(spacing: 5) {
            ZStack {
                if state == .running { Circle().fill(color.opacity(0.25)).frame(width: 11, height: 11) }
                Circle().fill(color).frame(width: 6, height: 6)
            }.frame(width: 11, height: 11).accessibilityHidden(true)
            Text(detail.map { HubDesign.stateTitle(state) + " · " + $0 } ?? HubDesign.stateTitle(state))
                .foregroundStyle(state == .needsUser ? HubDesign.amber : HubDesign.muted)
        }
        .font(.caption.weight(.medium))
        .accessibilityElement(children: .combine)
    }
}

/// A compact colored label: verdicts, severities, statuses.
struct HubPill: View {
    let text: String
    let color: Color
    var filled = false
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(filled ? Color.white : color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(filled ? color : color.opacity(0.12), in: RoundedRectangle(cornerRadius: HubDesign.radiusXS, style: .continuous))
            .fixedSize()
    }
}

/// A connection's monogram in its identity color. Who did the work is visible at a glance.
struct ProviderAvatar: View {
    let provider: ProviderID?
    var size: CGFloat = 22
    var body: some View {
        let color = HubDesign.providerColor(provider)
        Text(HubDesign.providerMonogram(provider))
            .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
            .foregroundStyle(provider == nil ? color : HubDesign.ink)
            .frame(width: size, height: size)
            .background(HubDesign.fill, in: Circle())
            .help(provider?.displayName ?? "尚未分配连接")
            .accessibilityHidden(true)
    }
}

/// A white sheet on the canvas: soft edge, no heavy border.
/// A `surface-raised` card on the canvas. Static cards have no shadow and no outline:
/// the change of ground is the boundary.
struct HubCard: ViewModifier {
    var radius: CGFloat = HubDesign.radiusLG
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content.padding(padding)
            .background(HubDesign.sheet, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

extension View {
    func hubCard(radius: CGFloat = HubDesign.radiusLG, padding: CGFloat = 16) -> some View { modifier(HubCard(radius: radius, padding: padding)) }
}

/// Tabs drawn as a segmented capsule. They stay buttons, so each keeps its accessible name.
struct HubSegments: View {
    let items: [(id: String, title: String)]
    let selection: String
    let select: (String) -> Void
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.id) { item in
                let on = item.id == selection
                Button { select(item.id) } label: {
                    Text(item.title)
                        .font(.callout.weight(on ? .semibold : .regular))
                        .foregroundStyle(on ? HubDesign.ink : HubDesign.muted)
                        .padding(.horizontal, 12).padding(.vertical, 4)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: HubDesign.radiusXS, style: .continuous).fill(HubDesign.fillSelected)
                                    .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                                    .shadow(color: .black.opacity(0.04), radius: 0.5, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(HubDesign.fill, in: RoundedRectangle(cornerRadius: HubDesign.radiusSM, style: .continuous))
        .fixedSize()
    }
}

struct BoardCardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.background(HubDesign.sheet, in: RoundedRectangle(cornerRadius: HubDesign.radiusMD, style: .continuous))
    }
}

/// Clarity's pill. macOS draws bordered buttons with its own corners whatever border shape is asked for,
/// so the shape is drawn here. One blue fill per area for the primary action; everything else is gray.
struct HubButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let small = size == .small || size == .mini
        let ink = primary ? Color.white : configuration.role == .destructive ? HubDesign.red : HubDesign.ink
        configuration.label
            .font(small ? .caption.weight(.medium) : .callout.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(ink)
            .padding(.horizontal, small ? 10 : 14).padding(.vertical, small ? 3 : 5)
            .background(primary ? HubDesign.accentFill : HubDesign.fill, in: Capsule())
            .overlay { Capsule().fill(HubDesign.ink.opacity(configuration.isPressed ? 0.12 : 0)) }
            .contentShape(Capsule())
            .opacity(enabled ? 1 : 0.4)
    }
}

extension ButtonStyle where Self == HubButtonStyle {
    static var hub: HubButtonStyle { HubButtonStyle() }
    static var hubPrimary: HubButtonStyle { HubButtonStyle(primary: true) }
}

/// Clarity's controls app-wide: pill buttons, the blue fill for the primary action, green switches.
struct ClarityControls: ViewModifier {
    func body(content: Content) -> some View {
        content.tint(HubDesign.accentFill).buttonStyle(.hub)
    }
}

/// How long ago, to the minute. A clock that ticks every second on every card pulls the eye from the content.
struct HubRelativeTime: View {
    let date: Date
    var body: some View {
        TimelineView(.everyMinute) { _ in Text(Self.text(date, now: Date())) }
            .help(date.formatted(date: .complete, time: .standard))
    }

    static func text(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        switch seconds {
        case ..<60: return "刚刚"
        case ..<3600: return "\(Int(seconds / 60)) 分钟前"
        case ..<86_400: return "\(Int(seconds / 3600)) 小时前"
        case ..<604_800: return "\(Int(seconds / 86_400)) 天前"
        default: return date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh-Hans")))
        }
    }
}

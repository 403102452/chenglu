import SwiftUI
import AppKit

enum Style {
    // 澄青玉 · 主强调色（浅色沉稳深青，深色通透青碧）
    static let accent = Color(nsColor: NSColor(name: NSColor.Name("ChengluAccent")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.30, green: 0.78, blue: 0.72, alpha: 1.0) // #4CC7B8
            : NSColor(red: 0.09, green: 0.36, blue: 0.35, alpha: 1.0) // #175C59
    })

    // 宣白雾 / 松烟底 · 主工作区背景
    static let background = Color(nsColor: NSColor(name: NSColor.Name("ChengluBackground")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.06, green: 0.09, blue: 0.10, alpha: 1.0) // #0F171A
            : NSColor(red: 0.955, green: 0.968, blue: 0.968, alpha: 1.0) // #F4F7F7
    })

    // 卡片层表面
    static let surface = Color(nsColor: NSColor(name: NSColor.Name("ChengluSurface")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.10, green: 0.14, blue: 0.16, alpha: 1.0) // #1A2429
            : NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)     // #FFFFFF
    })

    // 次级内嵌表面
    static let surfaceMuted = Color(nsColor: NSColor(name: NSColor.Name("ChengluSurfaceMuted")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.13, green: 0.18, blue: 0.20, alpha: 1.0)
            : NSColor(red: 0.925, green: 0.948, blue: 0.946, alpha: 1.0)
    })

    // 主控仪表舱深青墨底色（唯一视觉记忆点）
    static let consoleBackground = Color(nsColor: NSColor(name: NSColor.Name("ChengluConsoleBg")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.08, green: 0.15, blue: 0.16, alpha: 1.0)
            : NSColor(red: 0.08, green: 0.20, blue: 0.21, alpha: 1.0) // #143336
    })

    static let consoleCard = Color.white.opacity(0.075)
    static let consoleBorder = Color.white.opacity(0.13)

    // 琥珀警 / 朱砂断
    static let caution = Color(nsColor: NSColor(name: NSColor.Name("ChengluCaution")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.95, green: 0.68, blue: 0.33, alpha: 1.0)
            : NSColor(red: 0.72, green: 0.41, blue: 0.08, alpha: 1.0)
    })

    static let danger = Color(nsColor: NSColor(name: NSColor.Name("ChengluDanger")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.95, green: 0.42, blue: 0.38, alpha: 1.0)
            : NSColor(red: 0.76, green: 0.21, blue: 0.17, alpha: 1.0)
    })

    static let separator = Color.primary.opacity(0.09)
}

enum Tone {
    case accent, neutral, caution, danger

    var foreground: Color {
        switch self {
        case .accent: return Style.accent
        case .neutral: return .secondary
        case .caution: return Style.caution
        case .danger: return Style.danger
        }
    }

    var background: Color {
        switch self {
        case .accent: return Style.accent.opacity(0.12)
        case .neutral: return Color.primary.opacity(0.06)
        case .caution: return Style.caution.opacity(0.14)
        case .danger: return Style.danger.opacity(0.13)
        }
    }
}

struct StatusPill: View {
    let text: String
    var icon: String? = nil
    var tone: Tone = .neutral

    var body: some View {
        HStack(spacing: 5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(tone.foreground)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(tone.background, in: Capsule())
    }
}

struct SurfaceCard<Content: View>: View {
    var padding: CGFloat
    var borderTone: Color
    let content: Content

    init(padding: CGFloat = 20, borderTone: Color = Style.separator, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.borderTone = borderTone
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Style.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(borderTone, lineWidth: 1)
            )
    }
}

struct SignalBars: View {
    let delay: Int?
    let alive: Bool

    private var level: Int {
        guard alive else { return 0 }
        guard let d = delay else { return 2 }
        if d < 120 { return 4 }
        if d < 240 { return 3 }
        if d < 450 { return 2 }
        return 1
    }

    private var barColor: Color {
        if !alive { return Style.danger }
        guard let d = delay else { return .secondary }
        return d < 240 ? Style.accent : Style.caution
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(1...4, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(index <= level ? barColor : Color.primary.opacity(0.14))
                    .frame(width: 3.5, height: CGFloat(4 + index * 3))
            }
        }
        .frame(height: 16, alignment: .bottom)
        .accessibilityLabel(!alive ? "不可达" : (delay.map { "延迟 \($0) 毫秒" } ?? "未测延迟"))
    }
}

struct CopyableMonoValue: View {
    let value: String
    var fontSize: CGFloat = 14
    var lightOnDark: Bool = false
    @LocalState private var copied = false

    var body: some View {
        Button {
            guard !value.isEmpty, value != "尚未检测", value != "—" else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                copied = false
            }
        } label: {
            HStack(spacing: 6) {
                Text(value.isEmpty ? "—" : value)
                    .font(.system(size: fontSize, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                if value != "尚未检测" && !value.isEmpty && value != "—" {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(copied ? (lightOnDark ? Color(red: 0.48, green: 0.92, blue: 0.84) : Style.accent) : (lightOnDark ? Color.white.opacity(0.65) : .secondary))
                }
            }
            .foregroundStyle(lightOnDark ? Color.white : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(copied ? "已复制到剪贴板" : "点击复制")
    }
}

enum DurationFormat {
    static func elapsed(from start: Date?, to now: Date) -> String {
        guard let start else { return "" }
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

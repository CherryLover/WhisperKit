import AppKit
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ Theme：设计稿的视觉语言                                             │
// │   米白底 #FBFBFA · 墨色 #1C1C1E · 录音红 #D93A3A                    │
// │   成功绿 #2F7A47 · 错误红 #B3261E · 系统字体 · 安静克制               │
// └──────────────────────────────────────────────────────────────────┘

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

enum Theme {
    static let ground = Color(hex: 0xFBFBFA)
    static let ink = Color(hex: 0x1C1C1E)
    static let red = Color(hex: 0xD93A3A)
    static let green = Color(hex: 0x2F7A47)
    static let toggleGreen = Color(hex: 0x2F9E58)
    static let error = Color(hex: 0xB3261E)
    static let errorInk = Color(hex: 0x8C1D18)
    static let errorWash = Color(hex: 0xFBE9E9)

    static let sidebar = Color(hex: 0xF1F1EE)
    static let sheet = Color(hex: 0xF5F5F2)
    static let field = Color(hex: 0xE5E5E1)
    static let chip = Color(hex: 0xF0F0EC)
    static let track = Color(hex: 0xECECE8)
    static let border = Color(hex: 0xE2E2DE)
    static let control = Color(hex: 0xDADAD4)
    static let line = Color(hex: 0xECECE8)

    static let secondary = Color(hex: 0x6B6B66)
    static let muted = Color(hex: 0x5E5E59)
    static let faint = Color(hex: 0x8A8A84)
    static let pending = Color(hex: 0x9C9C96)
    static let highlight = Color(hex: 0xFFF6DB)
    static let highlightInk = Color(hex: 0x7A5B00)
}

// ─── 按钮样式 ──────────────────────────────────────────────────────

/// 黑底白字主按钮 / 白底描边次按钮 / 文字链接，三种足矣。
struct AXButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, danger, link }
    var kind: Kind = .secondary
    var height: CGFloat = 34

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: kind == .secondary || kind == .link ? .regular : .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, kind == .link ? 0 : 14)
            .frame(height: kind == .link ? nil : height)
            .background(background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(kind == .secondary ? Theme.control : .clear))
            .underline(kind == .link)
            .opacity(kind == .link && configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
            .modifier(Pressable(pressed: configuration.isPressed, lift: lift, scale: kind == .link ? 1 : Motion.pressScale))
    }

    /// 悬停亮度：深底提亮、白底压暗、链接不变。
    private var lift: Double {
        switch kind {
        case .primary, .danger: 0.1
        case .secondary: -0.03
        case .link: 0
        }
    }

    private var foreground: Color {
        switch kind {
        case .primary, .danger: .white
        case .secondary: Theme.ink
        case .link: Theme.muted
        }
    }

    private var background: Color {
        switch kind {
        case .primary: Theme.ink
        case .danger: Theme.error
        case .secondary: .white
        case .link: .clear
        }
    }
}

extension ButtonStyle where Self == AXButtonStyle {
    static var axPrimary: AXButtonStyle { AXButtonStyle(kind: .primary) }
    static var axSecondary: AXButtonStyle { AXButtonStyle(kind: .secondary) }
    static var axDanger: AXButtonStyle { AXButtonStyle(kind: .danger) }
    static var axLink: AXButtonStyle { AXButtonStyle(kind: .link) }
}

// ─── 小部件 ────────────────────────────────────────────────────────

/// 细进度条（下载、转写）：宽度变化统一用 Motion.progress 平滑推进。
struct ProgressTrack: View {
    var fraction: Double
    var tint: Color = Theme.ink
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            Capsule().fill(Theme.track)
                .overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: geo.size.width * min(max(fraction, 0), 1))
                }
        }
        .frame(height: height)
        .motion(Motion.progress, value: fraction)
    }
}

/// 52pt 高的页头，与侧边栏顶部对齐。
struct PageHeader<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 10) { content }
            .padding(.horizontal, 20)
            .frame(height: 52)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

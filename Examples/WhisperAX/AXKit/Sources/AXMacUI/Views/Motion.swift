import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ Motion：全部动效的唯一出处——曲线、过渡、按压 / 悬停反馈               │
// │                                                                  │
// │   曲线    spring（页面 / 列表 / 高亮）· snappy（小部件）· bouncy（录音键）│
// │   过渡    MotionTransition：淡入 + 轻微缩放 / 位移；离场只淡出         │
// │   手势    AXPressStyle：按下缩放 · 悬停提亮 / 底色                    │
// │   接线    .motion(value:) / .morph(_:) 读「减少动态效果」自动退化      │
// │                                                                  │
// │ 减少动态效果：一切位移 / 缩放 / 形变归零，只剩 0.18 s 的淡入淡出。      │
// │ 动画只挂在视图上，AppStore 里没有 withAnimation——测试不受影响。        │
// └──────────────────────────────────────────────────────────────────┘

enum Motion {
    /// 主曲线：页面切换、列表增删、高亮移动。
    static let spring = Animation.spring(response: 0.35, dampingFraction: 0.85).speed(pace)
    /// 小部件：状态胶囊、对勾、提示条——更快、几乎不回弹。
    static let snappy = Animation.spring(response: 0.24, dampingFraction: 0.9).speed(pace)
    /// 录音大按钮：带一点弹性。
    static let bouncy = Animation.spring(response: 0.3, dampingFraction: 0.6).speed(pace)
    /// 按下：要跟手，几乎瞬时。
    static let press = Animation.easeOut(duration: 0.08).speed(pace)
    /// 进度条 / 波形：均匀推进，不过冲。
    static let progress = Animation.easeOut(duration: 0.25).speed(pace)
    /// 电平条：紧跟采样（约 12 帧/秒），只抹平跳变。
    static let level = Animation.linear(duration: 0.08).speed(pace)
    /// 整页离场：旧页快速让位。
    static let leave = Animation.easeOut(duration: 0.12).speed(pace)
    /// 减少动态效果时一律退化为它。
    static let fade = Animation.easeInOut(duration: 0.18).speed(pace)

    /// DEBUG 验证用：`-AXMotionScale 6` 把全部动效放慢 6 倍，方便截到过渡中间帧；Release 恒为 1。
    private static let pace: Double = {
        #if DEBUG
        let scale = UserDefaults.standard.double(forKey: "AXMotionScale")
        return scale > 0 ? 1 / scale : 1
        #else
        return 1
        #endif
    }()

    static let pressScale: CGFloat = 0.97
}

// ─── 接线：动画 + 形变，统一尊重「减少动态效果」──────────────────────

extension View {
    /// `.animation(_:value:)` 的唯一入口：减少动态效果时换成短淡入淡出。
    func motion<V: Equatable>(_ animation: Animation = Motion.spring, value: V) -> some View {
        modifier(MotionAnimation(animation: animation, value: value))
    }

    /// 计时 / 百分比：数字逐位滚动；减少动态效果时只交叉淡化。
    func rollingNumber<V: Equatable>(_ value: V) -> some View { modifier(RollingNumber(value: value)) }

    /// 跨视图形变（matchedGeometryEffect）；没有命名空间或减少动态效果时什么也不做。
    func morph(_ id: String) -> some View { modifier(Morph(id: id)) }
}

private struct MotionAnimation<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    let animation: Animation
    let value: V

    func body(content: Content) -> some View {
        content.animation(reduce ? Motion.fade : animation, value: value)
    }
}

private struct MorphSpaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

private struct RollingNumber<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    let value: V

    func body(content: Content) -> some View {
        content
            .contentTransition(reduce ? .opacity : .numericText())
            .animation(reduce ? Motion.fade : Motion.snappy, value: value)
    }
}

extension EnvironmentValues {
    /// 主区域的形变命名空间（首页录音键 ⇄ 录音页红点）。
    var morphSpace: Namespace.ID? {
        get { self[MorphSpaceKey.self] }
        set { self[MorphSpaceKey.self] = newValue }
    }
}

private struct Morph: ViewModifier {
    @Environment(\.morphSpace) private var space
    @Environment(\.accessibilityReduceMotion) private var reduce
    let id: String

    func body(content: Content) -> some View {
        if let space, !reduce {
            content.matchedGeometryEffect(id: id, in: space)
        } else {
            content
        }
    }
}

// ─── 过渡 ──────────────────────────────────────────────────────────

/// 淡入 + 轻微缩放 / 位移；进场、离场对称。
struct MotionTransition: Transition {
    var scale: CGFloat = 1
    var y: CGFloat = 0

    /// 主区域整页：新页从 0.98 + 下方 8pt 浮上来；旧页只用 0.12 s 淡出，不与新页长时间叠影。
    static var page: AnyTransition {
        .asymmetric(insertion: AnyTransition(MotionTransition(scale: 0.98, y: 8)),
                    removal: .opacity.animation(Motion.leave))
    }
    /// 小部件（对勾、上传状态、提示）：从 0.9 长出来。
    static let item = MotionTransition(scale: 0.9)
    /// 列表行：从上方 6pt 落下。
    static let row = MotionTransition(scale: 0.98, y: -6)
    /// 横幅 / 底部提示：从下方 8pt 浮上来。
    static let rise = MotionTransition(y: 8)

    func body(content: Content, phase: TransitionPhase) -> some View {
        let idle = phase.isIdentity
        content.modifier(TransitionFrame(hidden: !idle, scale: idle ? 1 : scale, y: idle ? 0 : y))
    }
}

private struct TransitionFrame: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    let hidden: Bool
    let scale: CGFloat
    let y: CGFloat

    func body(content: Content) -> some View {
        content
            .opacity(hidden ? 0 : 1)
            .scaleEffect(reduce ? 1 : scale)
            .offset(y: reduce ? 0 : y)
    }
}

// ─── 按压 / 悬停 ───────────────────────────────────────────────────

/// 按下缩放 + 悬停反馈。lift = 悬停时的亮度偏移（深色底为正、浅色底为负）；
/// hoverFill = 悬停时垫一块底色（图标按钮用）。
struct Pressable: ViewModifier {
    let pressed: Bool
    var lift: Double = 0
    var hoverFill: Color?
    var scale: CGFloat = Motion.pressScale
    var hoverScale: CGFloat = 1
    var release: Animation = Motion.snappy
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduce

    func body(content: Content) -> some View {
        let hot = hovering && enabled
        content
            .background(hot ? hoverFill ?? .clear : .clear, in: RoundedRectangle(cornerRadius: 7))
            .brightness(hot ? lift : 0)
            .scaleEffect(reduce ? 1 : pressed ? scale : hot ? hoverScale : 1)
            .opacity(pressed && reduce ? 0.7 : 1)
            .animation(pressed ? Motion.press : release, value: pressed)
            .animation(Motion.snappy, value: hot)
            .onHover { hovering = $0 }
    }
}

/// 没有固定外观、只要反馈的按钮（图标、胶囊、卡片）。
struct AXPressStyle: ButtonStyle {
    var lift: Double = -0.03
    var hoverFill: Color?
    var scale: CGFloat = Motion.pressScale
    var hoverScale: CGFloat = 1
    var release: Animation = Motion.snappy

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(Pressable(pressed: configuration.isPressed, lift: lift, hoverFill: hoverFill,
                                               scale: scale, hoverScale: hoverScale, release: release))
    }
}

extension ButtonStyle where Self == AXPressStyle {
    /// 白底 / 浅底胶囊、卡片：悬停略暗。
    static var axPress: AXPressStyle { AXPressStyle() }
    /// 黑底按钮：悬停略亮。
    static var axPressDark: AXPressStyle { AXPressStyle(lift: 0.1) }
    /// 图标按钮：悬停垫一块浅底，按下缩得更明显。
    static var axIcon: AXPressStyle { AXPressStyle(lift: 0, hoverFill: Theme.field.opacity(0.7), scale: 0.92) }
    /// 录音大按钮：悬停微微放大，松手带弹性。
    static var axRecord: AXPressStyle {
        AXPressStyle(lift: 0.03, scale: 0.92, hoverScale: 1.04, release: Motion.bouncy)
    }
}

/// morph 的 id：跨页形变的两端必须用同一个名字。
enum Morphs {
    /// 首页红色录音键 ⇄ 录音页底栏红点。
    static let recordLight = "recordLight"
    /// 侧栏选中行的白底。
    static let selection = "selection"
    /// 结果页正在播放段落的黄底。
    static let playing = "playing"
}

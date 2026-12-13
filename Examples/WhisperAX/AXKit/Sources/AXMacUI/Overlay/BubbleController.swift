import AppKit
import Observation
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ BubbleController：录音悬浮气泡的显示 / 隐藏 / 摆放                   │
// │                                                                  │
// │   AppStore.live ─┐                                               │
// │   偏好开关 ───────┴► sync ─► 有会话：贴到活跃屏幕底部居中，淡入        │
// │                            无会话：淡出后收起，放掉会话引用          │
// │                                                                  │
// │ 主窗口录音、快速录音都只是 app.live 非空，这里一处跟随，              │
// │ 业务流里没有任何显示 / 隐藏调用。气泡停止按钮 = app.stopRecording，  │
// │ 快速录音由 copyWhenDone 照常复制。                                  │
// └──────────────────────────────────────────────────────────────────┘

@MainActor
final class BubbleController {
    private(set) static var shared: BubbleController?
    /// 距屏幕可见区域底边的距离。
    static let bottomGap: CGFloat = 24

    private let app: AppStore
    private let model = BubbleModel()
    private let panel = BubblePanel()
    private var screen: NSScreen?
    private var size = CGSize(width: BubbleView.width, height: 44)
    private var shown = false
    private var prefsObserver: NSObjectProtocol?

    static func install(_ app: AppStore) {
        guard shared == nil else { return }
        shared = BubbleController(app: app)
    }

    private init(app: AppStore) {
        self.app = app
        let host = BubbleHostingView(rootView: BubbleView(
            model: model,
            stop: { [weak app] in app?.stopRecording() },
            resized: { [weak self] in self?.place($0) }
        ))
        host.onHover = { [model] in model.hovering = $0 }
        panel.contentView = host
        prefsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.sync() } }
        observe()
    }

    // ─── 跟随 AppStore ─────────────────────────────────────────────

    private func observe() {
        withObservationTracking { sync() } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    /// 只读 app.live：会话内部的电平 / 文字由视图自己观察，不惊动这里。
    private func sync() {
        if let session = enabled ? app.live : nil {
            show(session)
        } else {
            hide()
        }
    }

    /// 演示态只在 bubble 里出现，免得混进其他界面的截图。
    private var enabled: Bool {
        guard let state = Demo.state else { return UserDefaults.standard.bool(forKey: Prefs.recordingBubble) }
        return state == "bubble"
    }

    // ─── 显示 / 隐藏 ───────────────────────────────────────────────

    private func show(_ session: LiveSession) {
        model.session = session
        guard !shown else { return }
        shown = true
        screen = Self.activeScreen
        place(size)
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        fade(to: 1)
    }

    private func hide() {
        guard shown else { return }
        shown = false
        model.hovering = false
        fade(to: 0) { [weak self] in
            // 淡出途中又开始了新录音：保持显示
            guard let self, !shown else { return }
            panel.orderOut(nil)
            model.session = nil
        }
    }

    private func fade(to alpha: CGFloat, then done: @escaping @MainActor () -> Void = {}) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated(done)
        }
    }

    // ─── 摆放 ──────────────────────────────────────────────────────

    /// 视图尺寸变化（出字后变高）时重新贴底居中：气泡向上长，底边不动。
    private func place(_ size: CGSize) {
        self.size = size
        guard let area = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let origin = CGPoint(x: (area.midX - size.width / 2).rounded(), y: area.minY + Self.bottomGap)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.invalidateShadow()
    }

    /// 鼠标所在的屏幕；取不到就用 key window 所在的屏幕。
    private static var activeScreen: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }
}

// ─── 面板：不抢焦点、所有桌面可见、全屏 App 之上 ─────────────────────

private final class BubblePanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 自己挂一块悬停区域（App 不在前台也生效），并让第一下点击直接生效。
private final class BubbleHostingView: NSHostingView<BubbleView> {
    var onHover: (Bool) -> Void = { _ in }
    private lazy var hoverArea = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if !trackingAreas.contains(hoverArea) { addTrackingArea(hoverArea) }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHover(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover(false)
    }
}

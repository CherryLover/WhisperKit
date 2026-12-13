import AppKit
import Observation
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ MenuBarController：菜单栏图标 + 快速录音面板 + 全局快捷键             │
// │                                                                  │
// │   NSStatusItem ──click──► NSPopover(QuickPanel)                   │
// │   ⌥Space ──► app.toggleQuick() + 弹出面板                          │
// │   Esc（仅快速录音进行中注册）──► app.cancelQuick()                   │
// │                                                                  │
// │   AppStore 变化 ──► sync：图标（录音中变红）· Esc · 「已复制」2 秒后收起 │
// │                     快速录音真正开始时面板被收起了 ──► 再弹一次       │
// │   UserDefaults 变化 ──► applyPrefs：图标显隐 · ⌥Space 开关          │
// │                                                                  │
// │ 由 App 级的 AppStore 驱动，主窗口关掉之后依然可用。                   │
// └──────────────────────────────────────────────────────────────────┘

@MainActor
final class MenuBarController {
    private(set) static var shared: MenuBarController?

    private let app: AppStore
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var toggleKey: HotKey?
    private var cancelKey: HotKey?
    private var dismiss: Task<Void, Never>?
    private var prefsObserver: NSObjectProtocol?

    /// 只装一次；openMain 用来在主窗口关掉后重新打开它。
    static func install(_ app: AppStore, openMain: @escaping () -> Void) {
        guard shared == nil else { return }
        shared = MenuBarController(app: app, openMain: openMain)
    }

    private init(app: AppStore, openMain: @escaping () -> Void) {
        self.app = app
        // 演示态要截图：面板不因窗口切换而收起
        popover.behavior = Demo.state == nil ? .transient : .applicationDefined
        popover.contentViewController = NSHostingController(rootView: QuickPanel(openMain: { [popover] in
            popover.performClose(nil)
            openMain()
        }).environment(app))
        item.button?.image = Self.idleIcon
        item.button?.setAccessibilityLabel("WhisperAX")
        item.button?.target = self
        item.button?.action = #selector(clicked)
        prefsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.applyPrefs() } }
        applyPrefs()
        observe()
    }

    // ─── 面板 ──────────────────────────────────────────────────────

    @objc private func clicked() {
        popover.isShown ? popover.performClose(nil) : showPanel()
    }

    func showPanel() {
        guard let button = item.button, item.isVisible, !popover.isShown else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func quickToggle() {
        app.toggleQuick()
        showPanel()
    }

    // ─── 偏好 ──────────────────────────────────────────────────────

    private func applyPrefs() {
        let defaults = UserDefaults.standard
        // 只在真的变了才写：设 isVisible 会让 AppKit 写自己的 autosave 默认值，
        // 又触发 didChangeNotification 回到这里——图标关掉时会无限递归崩溃
        let icon = defaults.bool(forKey: Prefs.menuBarIcon)
        if item.isVisible != icon { item.isVisible = icon }
        let wantsKey = defaults.bool(forKey: Prefs.quickHotKey)
        guard wantsKey != (toggleKey != nil) else { return }
        toggleKey?.unregister()
        toggleKey = wantsKey ? HotKey(HotKey.optionSpace) { [weak self] in self?.quickToggle() } : nil
    }

    // ─── 跟随 AppStore ─────────────────────────────────────────────

    private func observe() {
        withObservationTracking { sync() } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func sync() {
        item.button?.image = app.live == nil ? Self.idleIcon : Self.recordingIcon
        setQuickLive(app.live?.copyWhenDone == true)
        // 演示态要截图，「已复制」不自动收起
        if app.quickCopied != nil, dismiss == nil, Demo.state == nil { scheduleDismiss() }
    }

    /// 快速录音进入 / 离开 live：Esc 热键随之注册 / 注销。
    /// 进入时面板若已收起（⌥Space 后权限弹窗等抢走焦点），再弹一次；
    /// 放到下一拍再弹，免得面板里的视图读取被算进这里的观察范围。
    private func setQuickLive(_ on: Bool) {
        guard on != (cancelKey != nil) else { return }
        cancelKey?.unregister()
        cancelKey = on ? HotKey(HotKey.escape) { [weak self] in self?.app.cancelQuick() } : nil
        if on { Task { @MainActor [weak self] in self?.showPanel() } }
    }

    /// 「已复制」提示停留 2 秒，然后收起面板。
    private func scheduleDismiss() {
        dismiss = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            app.quickCopied = nil
            popover.performClose(nil)
            dismiss = nil
        }
    }

    // ─── 图标 ──────────────────────────────────────────────────────

    private static let idleIcon: NSImage = {
        let image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "WhisperAX") ?? NSImage()
        image.isTemplate = true
        return image
    }()

    /// 录音中：红底白色四根声波条（设计稿 08 菜单栏）。
    private static let recordingIcon = NSImage(size: NSSize(width: 30, height: 22), flipped: true) { rect in
        NSColor(Theme.red).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
        NSColor.white.setFill()
        for (x, y, h) in [(7.0, 9.0, 4.0), (11, 6, 10), (15, 8, 6), (19, 5, 12)] {
            NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 2, height: h), xRadius: 1, yRadius: 1).fill()
        }
        return true
    }
}

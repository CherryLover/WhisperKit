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
// │   UserDefaults 变化 ──► applyPrefs：图标显隐 · 快捷键重注册           │
// │   设置里录制新快捷键时（app.capturingShortcut）暂时让出全局热键        │
// │   注册结果写回 app.quickKeyFailed，设置页就地提示                    │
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
    /// 当前想要注册的组合（nil = 不注册）；与偏好相同就不重复注册。
    private var toggleCombo: KeyCombo?
    private var cancelKey: HotKey?
    private var dismiss: Task<Void, Never>?
    private var prefsObserver: NSObjectProtocol?
    /// 最后一次应用的图标可见性；以它为准而不是 item.isVisible（见 applyPrefs）。
    private var shownIcon: Bool?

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
        // NSStatusItem 设 isVisible 时会把可见性写进 UserDefaults，并在 isVisible 真正翻转之前
        // 同步发出 didChangeNotification ─► 重入这里。所以比较的是自己记下的 shownIcon，
        // 且先记再设：重入时已相等，直接跳过（否则关掉图标会无限递归崩溃）。
        let visible = UserDefaults.standard.bool(forKey: Prefs.menuBarIcon)
        if shownIcon != visible {
            shownIcon = visible
            item.isVisible = visible
        }
        applyQuickKey()
    }

    /// 偏好里的组合变了（或录制开始 / 结束）就先注销旧的再注册新的。
    private func applyQuickKey() {
        let wanted = app.capturingShortcut ? nil : Prefs.quickKey
        guard wanted != toggleCombo else { return }
        toggleKey?.unregister()
        toggleCombo = wanted
        toggleKey = wanted.map { HotKey($0) { [weak self] in self?.quickToggle() } }
        app.quickKeyFailed = toggleKey.map { !$0.isRegistered } ?? false
    }

    // ─── 跟随 AppStore ─────────────────────────────────────────────

    private func observe() {
        withObservationTracking { sync() } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func sync() {
        item.button?.image = app.live == nil ? Self.idleIcon : Self.recordingIcon
        applyQuickKey()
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
        cancelKey = on ? HotKey(.escape) { [weak self] in self?.app.cancelQuick() } : nil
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

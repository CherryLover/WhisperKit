import AppKit
import SwiftUI
import UniformTypeIdentifiers

// ┌──────────────────────────────────────────────────────────────────┐
// │ AXMacScene：Mac 端入口（App 只写一行 AXMacScene()）                  │
// │                                                                  │
// │   AppStore（App 级，唯一）─┬─► WindowGroup(main) ─► AXMacRoot       │
// │                           ├─► Settings（⌘, 标准设置窗口）            │
// │                           ├─► Window(usage)（用量与费用）           │
// │                           ├─► AppCommands（文件菜单 ⌘N / ⌘O / ⌘R）   │
// │                           ├─► MenuBarController（菜单栏 + 全局热键）│
// │                           └─► BubbleController（录音悬浮气泡）      │
// │                                                                  │
// │ AppStore 挂在 Scene 上而不是窗口上：主窗口关掉，菜单栏照样能录。      │
// └──────────────────────────────────────────────────────────────────┘

public struct AXMacScene: Scene {
    static let mainWindow = "main"
    @State private var app: AppStore

    public init() {
        Prefs.register()
        _app = State(initialValue: Demo.makeStore())
    }

    public var body: some Scene {
        WindowGroup(id: Self.mainWindow) {
            AXMacRoot()
                .environment(app)
                .frame(minWidth: 960, minHeight: 640)
        }
        .commands { AppCommands(app: app) }
        Settings {
            SettingsView().environment(app)
        }
        Window(L("Usage & cost · cloud"), id: UsageView.windowID) {
            UsageView().environment(app)
        }
        .defaultSize(width: 1180, height: 900)
    }

    /// 把主窗口叫到前台；关掉了就重开一个（菜单栏面板、⌘N / ⌘O 共用）。
    @MainActor static func showMain(_ open: OpenWindowAction) {
        NSApp.activate(ignoringOtherApps: true)
        let existing = NSApp.windows.first { isMain($0) && ($0.isVisible || $0.isMiniaturized) }
        existing.map { $0.makeKeyAndOrderFront(nil) } ?? open(id: mainWindow)
    }

    /// 此刻真正显示在屏幕上的主窗口（关掉 / 最小化的不算）。
    @MainActor static var mainOnScreen: NSWindow? {
        NSApplication.shared.windows.first { isMain($0) && $0.isVisible && !$0.isMiniaturized }
    }

    /// SwiftUI 给 WindowGroup 窗口的 identifier 形如 "main-AppWindow-1"。
    @MainActor private static func isMain(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.hasPrefix(mainWindow) == true
    }
}

// ─── 文件菜单：App 内快捷键的唯一出处（按键定义见 AppShortcuts）──────

/// 换掉 WindowGroup 默认的「新建窗口 ⌘N」。动作自身会挡住忙碌时的误触，菜单项不另做禁用。
private struct AppCommands: Commands {
    let app: AppStore
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(L("New recording")) { run(app.newRecording) }
                .keyboardShortcut(AppShortcuts.newRecording.keyboardShortcut)
            Button(L("Open file")) { run(app.chooseFile) }
                .keyboardShortcut(AppShortcuts.openFile.keyboardShortcut)
            Divider()
            Button(L("Start / stop recording")) { run(app.toggleRecording) }
                .keyboardShortcut(AppShortcuts.toggleRecording.keyboardShortcut)
        }
    }

    private func run(_ action: () -> Void) {
        AXMacScene.showMain(openWindow)
        action()
    }
}

// ┌──────────────────────────────────────────────────────────────────┐
// │ AXMacRoot：主窗口                                                  │
// │                                                                  │
// │   ┌ Sidebar ┐┌ Detail（按 AppStore.route 切换）───────────────┐   │
// │   │ 搜索     ││ Onboarding / Home / Recording / Working /      │   │
// │   │ 历史     ││ Result / MicDenied                             │   │
// │   │ 模型 ⚙   ││                                                │   │
// │   └─────────┘└────────────────────────────────────────────────┘   │
// │                                                                  │
// │ 全窗口可拖入文件（可多个，排队依次转写）；快捷键在 AppCommands。      │
// └──────────────────────────────────────────────────────────────────┘

struct AXMacRoot: View {
    @Environment(AppStore.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var app = app
        HStack(spacing: 0) {
            SidebarView()
            DetailView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.ground)
        .foregroundStyle(Theme.ink)
        .ignoresSafeArea()
        .toolbarBackground(.hidden, for: .windowToolbar)
        .background(WindowChrome())
        .environment(app)
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.contains(where: FileQueue.accepts) else { return false }
            app.openFiles(urls)
            return true
        }
        .sheet(item: $app.sheet) { _ in ModelPickerSheet().environment(app) }
        .sheet(item: Binding(get: { app.gateHost == .sheet ? app.gate : nil }, set: { app.gate = $0 })) {
            CloudGateSheet(gate: $0).environment(app)
        }
        .task { await boot() }
    }

    /// 只在第一个窗口出现时启动一次；之后重开主窗口不再重复。
    private func boot() async {
        guard !app.didBoot else { return }
        app.didBoot = true
        let open = openWindow
        MenuBarController.install(app) { AXMacScene.showMain(open) }
        BubbleController.install(app)
        GatePanel.install(app)
        let settings = openSettings
        app.showSettings = { settings() }
        #if DEBUG
        DemoRemote.install(app, openWindow: openWindow, openSettings: openSettings)
        #endif
        await Demo.boot(app)
        if Demo.opensSettings { openSettings() }
    }
}

// ─── 主区域路由 ────────────────────────────────────────────────────

/// 换页统一走 MotionTransition.page：新页从 0.98 浮上来，旧页只淡出。
/// 以 Page 为身份：换一条记录也算换页；首页录音键与录音页红点共用 morphSpace 做形变。
struct DetailView: View {
    @Environment(AppStore.self) private var app
    @Namespace private var space

    var body: some View {
        let page = Page(app)
        ZStack {
            content(page)
                .id(page)
                .transition(MotionTransition.page)
        }
        .environment(\.morphSpace, space)
        .motion(value: page)
    }

    @ViewBuilder private func content(_ page: Page) -> some View {
        switch page {
        case .onboarding: OnboardingView()
        case .home: HomeView()
        case .recording: RecordingView()
        case .working: WorkingView()
        case .micDenied: MicDeniedView()
        case .record: ResultView()
        }
    }

    /// 主区域此刻是哪一页（route + 是否需要引导，拍平成一个可比较的值）。
    enum Page: Hashable {
        case onboarding, home, recording, working, micDenied
        case record(UUID)

        @MainActor init(_ app: AppStore) {
            switch app.route {
            case .home: self = app.needsOnboarding ? .onboarding : .home
            case .recording: self = .recording
            case .working: self = .working
            case .micDenied: self = .micDenied
            case .record(let id): self = .record(id)
            }
        }
    }
}

// ─── 窗口外观 ──────────────────────────────────────────────────────

/// 透明标题栏 + 内容铺满，红绿灯落在侧边栏顶部，与设计稿一致。
private struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = ChromeView()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    /// 进入窗口时配置一次；SwiftUI 之后不会再改这些属性。
    private final class ChromeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.titlebarSeparatorStyle = .none
            window.styleMask.insert(.fullSizeContentView)
            window.backgroundColor = NSColor(Theme.ground)
            window.toolbar = nil
            // 首次打开给到设计稿尺寸 1120×720
            if window.frame.width < 1120 {
                window.setContentSize(NSSize(width: 1120, height: 720))
                window.center()
            }
            DispatchQueue.main.async { window.makeFirstResponder(nil) }
        }
    }
}

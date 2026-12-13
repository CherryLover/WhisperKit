import AppKit
import SwiftUI
import UniformTypeIdentifiers

// ┌──────────────────────────────────────────────────────────────────┐
// │ AXMacScene：Mac 端入口（App 只写一行 AXMacScene()）                  │
// │                                                                  │
// │   AppStore（App 级，唯一）─┬─► WindowGroup(main) ─► AXMacRoot       │
// │                           ├─► Settings（⌘, 标准设置窗口）            │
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
    }

    /// 把主窗口叫到前台；关掉了就重开一个（菜单栏面板、⌘N / ⌘O 共用）。
    @MainActor static func showMain(_ open: OpenWindowAction) {
        NSApp.activate(ignoringOtherApps: true)
        // SwiftUI 给 WindowGroup 窗口的 identifier 形如 "main-AppWindow-1"；关掉的窗口不算
        let existing = NSApp.windows.first {
            $0.identifier?.rawValue.hasPrefix(mainWindow) == true && ($0.isVisible || $0.isMiniaturized)
        }
        existing.map { $0.makeKeyAndOrderFront(nil) } ?? open(id: mainWindow)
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
        .task { await boot() }
    }

    /// 只在第一个窗口出现时启动一次；之后重开主窗口不再重复。
    private func boot() async {
        guard !app.didBoot else { return }
        app.didBoot = true
        let open = openWindow
        MenuBarController.install(app) { AXMacScene.showMain(open) }
        BubbleController.install(app)
        await Demo.boot(app)
        if Demo.opensSettings { openSettings() }
    }
}

// ─── 主区域路由 ────────────────────────────────────────────────────

struct DetailView: View {
    @Environment(AppStore.self) private var app

    var body: some View {
        switch app.route {
        case .home where app.needsOnboarding: OnboardingView()
        case .home: HomeView()
        case .recording: RecordingView()
        case .working: WorkingView()
        case .micDenied: MicDeniedView()
        case .record: ResultView()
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

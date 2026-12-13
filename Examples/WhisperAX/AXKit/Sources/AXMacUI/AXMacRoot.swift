import AppKit
import SwiftUI
import UniformTypeIdentifiers

// ┌──────────────────────────────────────────────────────────────────┐
// │ AXMacRoot：Mac 端新界面的入口                                       │
// │                                                                  │
// │   ┌ Sidebar ┐┌ Detail（按 AppStore.route 切换）───────────────┐   │
// │   │ 搜索     ││ Onboarding / Home / Recording / Working /      │   │
// │   │ 历史     ││ Result / MicDenied                             │   │
// │   │ 模型 ⚙   ││                                                │   │
// │   └─────────┘└────────────────────────────────────────────────┘   │
// │                                                                  │
// │ 全窗口可拖入文件（可多个，排队依次转写）；⌘R 录音 / 停止，⌘O 打开。  │
// └──────────────────────────────────────────────────────────────────┘

public struct AXMacRoot: View {
    @State private var app: AppStore

    public init() {
        Prefs.register()
        _app = State(initialValue: Demo.makeStore())
    }

    public var body: some View {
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
        .background { shortcuts }
        .sheet(item: $app.sheet) { sheet in
            switch sheet {
            case .models: ModelPickerSheet().environment(app)
            case .settings: SettingsSheet().environment(app)
            }
        }
        .task { await Demo.boot(app) }
    }

    /// 隐藏按钮承载快捷键，不改 App 的 Scene / Commands。
    private var shortcuts: some View {
        ZStack {
            Button("") { app.toggleRecording() }.keyboardShortcut("r", modifiers: .command)
            Button("") { app.chooseFile() }.keyboardShortcut("o", modifiers: .command)
        }
        .opacity(0)
        .allowsHitTesting(false)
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

import AppKit
import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ Demo：截图用的演示态启动参数（仅 DEBUG 生效）                         │
// │                                                                  │
// │   -AXDemoState <名字>   用样例数据直接渲染某个界面，不碰真实数据       │
// │       onboarding · model-failed · home · recording · progress ·   │
// │       finalize · result · export · upload-failed · nospeech ·     │
// │       mic · models · settings · queue ·                          │
// │       menubar · menubar-idle · menubar-done（菜单栏面板，自动弹出） │
// │       bubble（录音悬浮气泡：样例文字 + 波纹；其他演示态不显示气泡）  │
// │   -AXDemoAppearance dark|light   强制深 / 浅色（截图两种外观用）   │
// │   不带 -AXDemoState 时走真实启动，再交给 DemoAuto（-AXAuto* 自动化）  │
// │                                                                  │
// │ Release 构建里 state 恒为 nil，以下逻辑全部短路。                     │
// └──────────────────────────────────────────────────────────────────┘

@MainActor
enum Demo {
    #if DEBUG
    static let state = UserDefaults.standard.string(forKey: "AXDemoState")
    #else
    static let state: String? = nil
    #endif

    static var editingIndex: Int? { state == "result" ? 2 : nil }
    static var playbackTime: Double { state == "result" ? 8 : 0 }
    static var exportOpen: Bool { state == "export" }
    /// 设置是独立窗口：-AXDemoState settings 或 -AXOpenSheet settings 时启动后打开它（停在上次的 tab）。
    static var opensSettings: Bool { state == "settings" || DemoAuto.openSheet == "settings" }

    // ─── 入口 ──────────────────────────────────────────────────────

    static func makeStore() -> AppStore {
        guard state != nil else { return AppStore() }
        // 固定目录、每次启动先清空：演示数据不累积，也不碰真实记录
        let root = FileManager.default.temporaryDirectory.appending(path: "WhisperAX-demo")
        try? FileManager.default.removeItem(at: root)
        return AppStore(store: RecordStore(root: root))
    }

    static func boot(_ app: AppStore) async {
        forceAppearance()
        guard let state else {
            await app.boot()
            app.registry.prepare()
            await DemoAuto.run(app)
            return
        }
        apply(state, to: app)
        guard state.hasPrefix("menubar") else { return }
        try? await Task.sleep(for: .seconds(2))   // 等菜单栏把状态项排好位置
        MenuBarController.shared?.showPanel()
    }

    /// 不跟随系统外观，直接按参数指定深 / 浅色。
    private static func forceAppearance() {
        #if DEBUG
        let names = ["dark": NSAppearance.Name.darkAqua, "light": .aqua]
        guard let name = UserDefaults.standard.string(forKey: "AXDemoAppearance").flatMap({ names[$0] }) else { return }
        NSApp.appearance = NSAppearance(named: name)
        #endif
    }

    // ─── 演示态 ────────────────────────────────────────────────────

    private static func apply(_ state: String, to app: AppStore) {
        let ready = state != "onboarding" && state != "model-failed"
        seedModels(app, ready: ready, failed: state == "model-failed")
        if ready { DemoData.records(now: .now).reversed().forEach { app.insert($0, samples: []) } }
        switch state {
        case "recording", "bubble": app.live = DemoData.liveSession(); app.route = .recording
        case "progress", "finalize": app.work = DemoData.work(finalize: state == "finalize"); app.route = .working
        case "queue": showQueue(app)
        case "result", "export": app.route = .record(app.records[0].id)
        case "upload-failed": app.route = .record(app.records[3].id)
        case "nospeech": showNoSpeech(app)
        case "mic": app.route = .micDenied
        case "models": app.sheet = .models
        case "menubar": app.live = DemoData.quickSession(); app.route = .recording
        case "menubar-done": app.quickCopied = DemoData.quickText
        default: break
        }
    }

    private static func seedModels(_ app: AppStore, ready: Bool, failed: Bool) {
        let turbo = "whisper-large-v3-turbo"
        let turboState: InstallState = ready ? .installed
            : failed ? .failed(message: L("Not enough disk space, about 400 MB more needed"))
            : .downloading(fraction: 0.64)
        app.registry.demo(states: [turbo: turboState, "cohere-transcribe-2-nano": ready ? .downloading(fraction: 0.38) : .notInstalled],
                          selected: ready ? turbo : nil)
    }

    /// 批量队列：第 1 个在跑，2 个排队，1 个失败。
    private static func showQueue(_ app: AppStore) {
        let names = ["播客片段.mp3", "访谈录音 02.m4a", "发布会.mov", "坏文件.mp3"]
        app.queue.add(names.map { URL(fileURLWithPath: "/tmp/\($0)") })
        let first = app.queue.next()!
        app.queue.finish(app.queue.items[3].id, failure: L("This file has no audio track"))
        app.work = DemoData.work(finalize: false, itemID: first.id)
        app.route = .working
    }

    private static func showNoSpeech(_ app: AppStore) {
        let empty = Record(title: L("New recording"), duration: 12, source: .recording, language: nil,
                           modelName: "Whisper Large v3 Turbo", segments: [])
        app.insert(empty, samples: [])
        app.route = .record(empty.id)
    }
}

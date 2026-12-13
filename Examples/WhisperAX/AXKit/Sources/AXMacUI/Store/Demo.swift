import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ Demo：截图与端到端验证用的启动参数（仅 DEBUG 生效）                   │
// │                                                                  │
// │   -AXDemoState <名字>   用样例数据直接渲染某个界面，不碰真实数据       │
// │       onboarding · model-failed · home · recording · progress ·   │
// │       finalize · result · export · upload-failed · nospeech ·     │
// │       mic · models · settings                                    │
// │   -AXAutoModel <id>    启动后自动下载并选中模型                       │
// │   -AXAutoFile <路径>   模型就绪后自动走一遍文件转写                    │
// │   -AXAutoLive <路径>   模型就绪后把文件按真实节奏当麦克风「录」一遍：    │
// │                        录音 → 停止 → 整理全文 → 保存 → 上传           │
// │   -AXOpenSheet models|settings   启动后直接打开某个表单              │
// │                                                                  │
// │ Release 构建里 state 恒为 nil，以下逻辑全部短路。                     │
// └──────────────────────────────────────────────────────────────────┘

@MainActor
enum Demo {
    #if DEBUG
    static let state = UserDefaults.standard.string(forKey: "AXDemoState")
    static let autoModel = UserDefaults.standard.string(forKey: "AXAutoModel")
    static let autoFile = UserDefaults.standard.string(forKey: "AXAutoFile")
    static let autoLive = UserDefaults.standard.string(forKey: "AXAutoLive")
    static let openSheet = UserDefaults.standard.string(forKey: "AXOpenSheet")
    #else
    static let state: String? = nil
    static let autoModel: String? = nil
    static let autoFile: String? = nil
    static let autoLive: String? = nil
    static let openSheet: String? = nil
    #endif

    static var editingIndex: Int? { state == "result" ? 2 : nil }
    static var playbackTime: Double { state == "result" ? 8 : 0 }
    static var exportOpen: Bool { state == "export" }

    // ─── 入口 ──────────────────────────────────────────────────────

    static func makeStore() -> AppStore {
        guard state != nil else { return AppStore() }
        // 固定目录、每次启动先清空：演示数据不累积，也不碰真实记录
        let root = FileManager.default.temporaryDirectory.appending(path: "WhisperAX-demo")
        try? FileManager.default.removeItem(at: root)
        return AppStore(store: RecordStore(root: root))
    }

    static func boot(_ app: AppStore) async {
        guard let state else {
            await app.boot()
            await automate(app)
            return
        }
        apply(state, to: app)
    }

    // ─── 端到端自动化 ──────────────────────────────────────────────

    private static func automate(_ app: AppStore) async {
        app.sheet = openSheet.flatMap(AppStore.Sheet.init(rawValue:))
        if let id = autoModel {
            if app.registry.state(id) != .installed { app.registry.download(id) }
            while case .downloading = app.registry.state(id) { try? await Task.sleep(for: .milliseconds(500)) }
            NSLog("[AXAuto] model %@ → %@", id, String(describing: app.registry.state(id)))
            app.registry.select(id)
        }
        if let path = autoFile { await autoTranscribe(app, path) }
        if let path = autoLive { await autoRecord(app, path) }
    }

    private static func autoTranscribe(_ app: AppStore, _ path: String) async {
        app.openFile(URL(fileURLWithPath: path))
        await settle(app)
    }

    /// 文件回放代替麦克风：等回放送完再停，之后与真实录音完全同一条路径。
    private static func autoRecord(_ app: AppStore, _ path: String) async {
        guard let samples = try? await AudioDecoder.decode(URL(fileURLWithPath: path)) else {
            NSLog("[AXAuto] live: cannot decode %@", path)
            return
        }
        let source = FileAudioSource(samples: samples)
        app.makeSource = { source }
        app.startRecording()
        while !source.isFinished { try? await Task.sleep(for: .milliseconds(500)) }
        try? await Task.sleep(for: .seconds(1))  // 让最后一块采样与最后一轮识别落地
        guard let live = app.live else { return }
        let text = TextJoin.join([live.transcriber.confirmed.joinedText, live.transcriber.hypothesis])
        NSLog("[AXAuto] live text (%d confirmed) : %@", live.transcriber.confirmed.count, text)
        live.transcriber.ticks.forEach {
            NSLog("[AXAuto] tick audio=%.1fs window=%.1fs took=%.3fs", $0.audio, $0.window, $0.seconds)
        }
        app.stopRecording()
        await settle(app)
    }

    private static func settle(_ app: AppStore) async {
        while app.route == .working { try? await Task.sleep(for: .milliseconds(500)) }
        try? await Task.sleep(for: .seconds(3))  // 自动上传
        let record = app.currentRecord
        NSLog("[AXAuto] done → %@ upload=%@ : %@", String(describing: app.route),
              String(describing: record?.upload), record?.text ?? "<none>")
    }

    // ─── 演示态 ────────────────────────────────────────────────────

    private static func apply(_ state: String, to app: AppStore) {
        let ready = state != "onboarding" && state != "model-failed"
        seedModels(app, ready: ready, failed: state == "model-failed")
        if ready { DemoData.records(now: .now).reversed().forEach { app.insert($0, samples: []) } }
        switch state {
        case "recording": app.live = DemoData.liveSession(); app.route = .recording
        case "progress", "finalize": app.work = DemoData.work(finalize: state == "finalize"); app.route = .working
        case "result", "export": app.route = .record(app.records[0].id)
        case "upload-failed": app.route = .record(app.records[3].id)
        case "nospeech": showNoSpeech(app)
        case "mic": app.route = .micDenied
        case "models": app.sheet = .models
        case "settings": app.sheet = .settings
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

    private static func showNoSpeech(_ app: AppStore) {
        let empty = Record(title: L("New recording"), duration: 12, source: .recording, language: nil,
                           modelName: "Whisper Large v3 Turbo", segments: [])
        app.insert(empty, samples: [])
        app.route = .record(empty.id)
    }
}

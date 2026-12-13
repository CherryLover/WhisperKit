import AppKit
import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ Demo：截图与端到端验证用的启动参数（仅 DEBUG 生效）                   │
// │                                                                  │
// │   -AXDemoState <名字>   用样例数据直接渲染某个界面，不碰真实数据       │
// │       onboarding · model-failed · home · recording · progress ·   │
// │       finalize · result · export · upload-failed · nospeech ·     │
// │       mic · models · settings · queue ·                          │
// │       menubar · menubar-idle · menubar-done（菜单栏面板，自动弹出） │
// │   -AXAutoModel <id>    启动后自动下载并选中模型                       │
// │   -AXAutoFile <路径>   模型就绪后自动走一遍文件转写                    │
// │       多个文件：'a.wav|b.wav' 或 plist 数组 '("a.wav","b.wav")'      │
// │   -AXAutoLive <路径>   模型就绪后把文件按真实节奏当麦克风「录」一遍：    │
// │                        录音 → 停止 → 整理全文 → 保存 → 上传           │
// │   -AXAutoQuick <路径>  同上，但走快速录音（⌥Space 同一路径）：         │
// │                        录音 → 识别 → 历史 → 上传 → 剪贴板             │
// │       两者的音频来源都是 FileAudioSource，与麦克风同一条实时链路       │
// │   -AXOpenSheet models|settings   启动后直接打开某个表单              │
// │                                                                  │
// │ Release 构建里 state 恒为 nil，以下逻辑全部短路。                     │
// └──────────────────────────────────────────────────────────────────┘

@MainActor
enum Demo {
    #if DEBUG
    static let state = UserDefaults.standard.string(forKey: "AXDemoState")
    static let autoModel = UserDefaults.standard.string(forKey: "AXAutoModel")
    static let autoFiles = UserDefaults.standard.stringArray(forKey: "AXAutoFile")
        ?? UserDefaults.standard.string(forKey: "AXAutoFile")?.components(separatedBy: "|") ?? []
    static let autoLive = UserDefaults.standard.string(forKey: "AXAutoLive")
    static let openSheet = UserDefaults.standard.string(forKey: "AXOpenSheet")
    static let autoQuick = UserDefaults.standard.string(forKey: "AXAutoQuick")
    #else
    static let state: String? = nil
    static let autoModel: String? = nil
    static let autoFiles: [String] = []
    static let autoLive: String? = nil
    static let openSheet: String? = nil
    static let autoQuick: String? = nil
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
            app.registry.prepare()
            await automate(app)
            return
        }
        apply(state, to: app)
        guard state.hasPrefix("menubar") else { return }
        try? await Task.sleep(for: .seconds(2))   // 等菜单栏把状态项排好位置
        MenuBarController.shared?.showPanel()
    }

    // ─── 端到端自动化 ──────────────────────────────────────────────

    private static func automate(_ app: AppStore) async {
        app.sheet = openSheet.flatMap(AppStore.Sheet.init(rawValue:))
        if let id = autoModel {
            if app.registry.state(id) != .installed { app.registry.download(id) }
            while case .downloading = app.registry.state(id) { try? await Task.sleep(for: .milliseconds(500)) }
            NSLog("[AXAuto] model %@ → %@", id, String(describing: app.registry.state(id)))
            app.registry.use(id)
        }
        if !autoFiles.isEmpty { await autoTranscribe(app, autoFiles) }
        if let path = autoLive { await autoRecord(app, path, quick: false) }
        if let path = autoQuick { await autoRecord(app, path, quick: true) }
    }

    /// 批量文件：全部入队，等队列跑空，每条新记录一行日志。
    private static func autoTranscribe(_ app: AppStore, _ paths: [String]) async {
        let before = Set(app.records.map(\.id))
        app.openFiles(paths.map { URL(fileURLWithPath: $0) })
        while app.route == .working, app.work?.error == nil { try? await Task.sleep(for: .milliseconds(500)) }
        try? await Task.sleep(for: .seconds(3))  // 自动上传
        for record in app.records.reversed() where !before.contains(record.id) {
            NSLog("[AXAuto] record %@ (%@) upload=%@ : %@", record.title, record.id.uuidString,
                  String(describing: record.upload), record.text)
        }
        NSLog("[AXAuto] queue done → %@ · failed %ld", String(describing: app.route), app.queue.items.count)
    }

    /// 文件回放代替麦克风：等回放送完再停，之后与真实录音完全同一条路径。
    /// quick = 快速录音（copyWhenDone），结果另外进剪贴板。
    private static func autoRecord(_ app: AppStore, _ path: String, quick: Bool) async {
        guard let samples = try? await AudioDecoder.decode(URL(fileURLWithPath: path)) else {
            NSLog("[AXAuto] live: cannot decode %@", path)
            return
        }
        let source = FileAudioSource(samples: samples)
        app.makeSource = { source }
        defer { app.makeSource = { AudioCapture() } }
        if quick { MenuBarController.shared?.showPanel() }
        app.startRecording(copyWhenDone: quick)
        while !source.isFinished { try? await Task.sleep(for: .milliseconds(500)) }
        try? await Task.sleep(for: .seconds(1))  // 让最后一块采样与最后一轮识别落地
        guard let live = app.live else { return }
        logLive(live.transcriber)
        app.stopRecording()
        await settle(app)
        guard quick else { return }
        NSLog("[AXAuto] quick done → clipboard: %@", NSPasteboard.general.string(forType: .string) ?? "<none>")
    }

    private static func logLive(_ transcriber: LiveTranscriber) {
        let text = TextJoin.join([transcriber.confirmed.joinedText, transcriber.hypothesis])
        NSLog("[AXAuto] live text (%d confirmed) : %@", transcriber.confirmed.count, text)
        transcriber.ticks.forEach {
            NSLog("[AXAuto] tick audio=%.1fs window=%.1fs took=%.3fs", $0.audio, $0.window, $0.seconds)
        }
    }

    private static func settle(_ app: AppStore) async {
        while app.route == .working { try? await Task.sleep(for: .milliseconds(500)) }
        try? await Task.sleep(for: .seconds(3))  // 自动上传
        let record = app.currentRecord
        NSLog("[AXAuto] done → %@ (%@) upload=%@ : %@", String(describing: app.route), record?.id.uuidString ?? "-",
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
        case "queue": showQueue(app)
        case "result", "export": app.route = .record(app.records[0].id)
        case "upload-failed": app.route = .record(app.records[3].id)
        case "nospeech": showNoSpeech(app)
        case "mic": app.route = .micDenied
        case "models": app.sheet = .models
        case "settings": app.sheet = .settings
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

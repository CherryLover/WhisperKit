import AppKit
import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ DemoAuto：端到端自动化启动参数（仅 DEBUG 生效，真实数据、真实模型）     │
// │                                                                  │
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
// │ 每一步打 [AXAuto] 日志；Release 里参数恒为空，run 什么也不做。          │
// └──────────────────────────────────────────────────────────────────┘

@MainActor
enum DemoAuto {
    #if DEBUG
    static let model = UserDefaults.standard.string(forKey: "AXAutoModel")
    static let files = UserDefaults.standard.stringArray(forKey: "AXAutoFile")
        ?? UserDefaults.standard.string(forKey: "AXAutoFile")?.components(separatedBy: "|") ?? []
    static let live = UserDefaults.standard.string(forKey: "AXAutoLive")
    static let quick = UserDefaults.standard.string(forKey: "AXAutoQuick")
    static let openSheet = UserDefaults.standard.string(forKey: "AXOpenSheet")
    #else
    static let model: String? = nil
    static let files: [String] = []
    static let live: String? = nil
    static let quick: String? = nil
    static let openSheet: String? = nil
    #endif

    // ─── 入口 ──────────────────────────────────────────────────────

    static func run(_ app: AppStore) async {
        app.sheet = openSheet.flatMap(AppStore.Sheet.init(rawValue:))
        if let id = model { await useModel(app, id) }
        if !files.isEmpty { await autoTranscribe(app, files) }
        if let path = live { await autoRecord(app, path, quick: false) }
        if let path = quick { await autoRecord(app, path, quick: true) }
    }

    private static func useModel(_ app: AppStore, _ id: String) async {
        if app.registry.state(id) != .installed { app.registry.download(id) }
        while case .downloading = app.registry.state(id) { try? await Task.sleep(for: .milliseconds(500)) }
        NSLog("[AXAuto] model %@ → %@", id, String(describing: app.registry.state(id)))
        app.registry.use(id)
    }

    // ─── 文件 / 实时 ────────────────────────────────────────────────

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
}

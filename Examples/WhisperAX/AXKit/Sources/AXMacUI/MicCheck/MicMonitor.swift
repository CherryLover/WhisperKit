import AXEngine
import Foundation
import Observation

// ┌──────────────────────────────────────────────────────────────────┐
// │ MicMonitor：设置 › 录音 页的轻量电平监听 + 测试麦克风                 │
// │                                                                  │
// │   AudioSource ──chunk──► receive ──► levels（实时波形）             │
// │   （与录音同一个协议）          └──► test.append（测试录音 ≤ 5 s）     │
// │                                         └─end─► transcribe ─► 文字 │
// │                                                                  │
// │ 只开一路采集：测试录音就是从监听流里截一段，不再开第二路。             │
// │ 换设备走 AudioSource.switchDevice（失败退回原设备，与录音页同一条）。  │
// │ 生死由 AppStore.monitorMic 决定：页可见且没在录音才活着。              │
// └──────────────────────────────────────────────────────────────────┘

/// 测试录音的识别结果：文字 + 哪个模型 + 用时。
struct MicHeard: Equatable {
    var text: String
    var model: String
    var seconds = 0.0
}

/// 测试录音的识别：返回 nil = 没有可用的本机模型。
typealias MicTranscribe = @MainActor (_ samples: [Float]) async throws -> MicHeard?

@MainActor @Observable
final class MicMonitor {
    static let barCount = 48

    private(set) var levels: [Float] = []
    private(set) var device: InputDevice?
    /// 没有麦克风权限：设置页显示权限引导。
    private(set) var denied = false
    private(set) var notice: MicNotice?
    private(set) var test = MicTest()
    /// 回放刚录的测试声音。
    private(set) var player: Playback?
    /// 最近一次测试是哪个模型识别的、用了多久（「始终用本机模型识别：Cohere Nano · 0.4 秒」）。
    private(set) var heardBy: MicHeard?

    @ObservationIgnored let source: any AudioSource
    @ObservationIgnored private let transcribe: MicTranscribe
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var job: Task<Void, Never>?

    init(source: any AudioSource, transcribe: @escaping MicTranscribe) {
        self.source = source
        self.transcribe = transcribe
    }

    // ─── 监听 ──────────────────────────────────────────────────────

    /// 取得权限后开始监听；等权限期间已被 stop 就不再开。
    func start(device: InputDevice?) async {
        let granted = await source.authorize()
        guard !stopped else { return }
        denied = !granted
        guard granted else { return }
        self.device = device
        do {
            try source.start(device: device, onChunk: onChunk)
            NSLog("[AXMic] monitor start %@", device?.name ?? "default")
        } catch {
            notice = MicNotice(name: device?.name ?? "", ok: false)
        }
    }

    /// 换设备：成功才记住；失败退回原设备并提示。返回是否成功。
    @discardableResult
    func switchTo(_ device: InputDevice?) -> Bool {
        guard !denied, !stopped else { return true }
        let ok = source.switchDevice(from: self.device, to: device, onChunk: onChunk)
        if ok { self.device = device }
        notice = MicNotice(name: device?.name ?? L("Default microphone"), ok: ok)
        NSLog("[AXMic] switch %@ → %@", device?.name ?? "default", ok ? "ok" : "failed")
        return ok
    }

    func stop() {
        stopped = true
        source.stop()
        job?.cancel()
        test.cancel()
        player?.stop()
        NSLog("[AXMic] monitor stop")
    }

    /// 来源回调可能在音频线程，统一跳回主线程。
    private var onChunk: AudioChunk {
        { [weak self] samples, level in Task { @MainActor in self?.receive(samples, level) } }
    }

    func receive(_ samples: [Float], _ level: Float) {
        guard !stopped else { return }
        levels = AudioLevel.push(levels, level, cap: Self.barCount)
        if test.append(samples, level: level) { endTest() }
    }

    // ─── 测试麦克风 ────────────────────────────────────────────────

    func toggleTest() {
        test.isRecording ? endTest() : beginTest()
    }

    func beginTest() {
        guard !denied, !stopped else { return }
        player?.stop()
        player = nil
        test.begin()
    }

    /// 结束录音：先准备回放，再用本机模型识别（没有本机模型就停在 needsModel）。
    func endTest() {
        let wants = test.end()
        guard test.canPlay else { return }
        player = Playback(url: Self.writeTake(test.samples), fallbackDuration: test.seconds)
        guard wants else { return }
        endTestRecognition()
    }

    private func endTestRecognition() {
        let samples = test.samples
        job = Task { [weak self, transcribe] in
            do {
                let text = try await transcribe(samples)
                guard !Task.isCancelled else { return }
                self?.settle(text)
            } catch {
                guard !Task.isCancelled else { return }
                self?.test.fail(error.localizedDescription)
            }
        }
    }

    /// 换个模型重新识别刚录的这段（测试结果里的「换个本机模型再识别」）。
    func retranscribe() {
        guard test.canPlay, !test.isBusy else { return }
        test.retry()
        endTestRecognition()
    }

    /// 日志只记字数，不记内容（测试录音可能录到旁人说话）。
    private func settle(_ heard: MicHeard?) {
        NSLog("[AXMic] test %.1fs → %@", test.seconds, heard.map { "\($0.text.count) chars by \($0.model)" } ?? "no model")
        heardBy = heard
        guard let heard else { return test.noModel() }
        test.resolve(heard.text)
    }

    /// 测试录音只落在临时目录（供 AVAudioPlayer 回放），不进历史、不上传。
    private static func writeTake(_ samples: [Float]) -> URL? {
        let url = FileManager.default.temporaryDirectory.appending(path: "WhisperAX-mic-test.wav")
        return (try? Wav.encode(samples).write(to: url)) == nil ? nil : url
    }

    /// 演示态：灌入波形，不开麦克风。
    func demo(levels: [Float]) {
        self.levels = levels
    }
}

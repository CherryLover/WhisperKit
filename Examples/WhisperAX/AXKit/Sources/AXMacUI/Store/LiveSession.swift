import AXEngine
import Foundation
import Observation

// ┌──────────────────────────────────────────────────────────────────┐
// │ LiveSession：一次录音 = 采集 + 实时转写 + 波形                       │
// │                                                                  │
// │   AudioSource ──chunk──► receive ──► transcriber.append           │
// │   （麦克风 AudioCapture / 文件回放 FileAudioSource，二者等价）       │
// │                                  └──► levels（波形，最近 64 格）    │
// │                                                                  │
// │ 暂停 = 停止来源（释放麦克风），继续 = 重新开始；切换麦克风同理。       │
// │ 计时直接取 transcriber.duration，暂停期间自然不计入。                │
// └──────────────────────────────────────────────────────────────────┘

@MainActor @Observable
final class LiveSession {
    static let barCount = 64

    let transcriber: LiveTranscriber
    private(set) var levels: [Float] = []
    private(set) var isPaused = false
    private(set) var isStopped = false
    private(set) var device: InputDevice?
    /// 模型加载失败时的提示；录音本身不受影响。
    var engineError: String?

    @ObservationIgnored let source: any AudioSource
    @ObservationIgnored private var loop: Task<Void, Never>?

    init(options: TranscribeOptions, source: any AudioSource = AudioCapture()) {
        transcriber = LiveTranscriber(options: options)
        self.source = source
    }

    var isTranscribing: Bool { transcriber.engine != nil }

    func start(device: InputDevice?) throws {
        self.device = device
        try source.start(device: device, onChunk: onChunk)
    }

    /// 来源回调可能在音频线程，统一跳回主线程。
    private var onChunk: AudioChunk {
        { [weak self] samples, level in Task { @MainActor in self?.receive(samples, level) } }
    }

    /// 模型加载完成后接上引擎；加载期间已停止录音则不再启动识别循环。
    func attach(_ engine: any TranscriptionEngine) {
        guard !isStopped else { return }
        transcriber.engine = engine
        loop = Task { [transcriber] in await transcriber.run() }
    }

    func pause() {
        source.stop()
        isPaused = true
    }

    func resume() {
        try? source.start(device: device, onChunk: onChunk)
        isPaused = false
    }

    func switchDevice(_ device: InputDevice) {
        self.device = device
        UserDefaults.standard.set(device.uid, forKey: Prefs.micDevice)
        guard !isPaused else { return }
        try? source.start(device: device, onChunk: onChunk)
    }

    func stop() {
        isStopped = true
        source.stop()
        loop?.cancel()
    }

    /// 等实时识别循环真正退出——之后才能把同一个引擎交给整段识别。
    func drained() async {
        await loop?.value
    }

    private func receive(_ samples: [Float], _ level: Float) {
        guard !isPaused else { return }
        transcriber.append(samples)
        levels = Array((levels + [level]).suffix(Self.barCount))
    }

    /// 演示态：灌入波形，不开麦克风。
    func demo(levels: [Float]) {
        self.levels = levels
    }
}

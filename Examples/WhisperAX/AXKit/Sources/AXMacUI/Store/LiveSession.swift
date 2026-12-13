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
// │ 实时出字的方式由 LiveStrategies.for(引擎) 一处决定：窗口重识别 / 原生流式。│
// └──────────────────────────────────────────────────────────────────┘

@MainActor @Observable
final class LiveSession {
    static let barCount = 64

    let transcriber: LiveTranscriber
    private(set) var levels: [Float] = []
    private(set) var isPaused = false
    private(set) var isStopped = false
    private(set) var device: InputDevice?
    /// 最近一次换麦克风的结果（录音页短暂提示）。
    private(set) var notice: MicNotice?
    /// 模型加载失败时的提示；录音本身不受影响。
    var engineError: String?
    /// 结束后把结果复制到剪贴板（菜单栏快速录音发起，或在面板里点了「完成并复制」）。
    var copyWhenDone = false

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
        let strategy = LiveStrategies.for(engine)
        loop = Task { [transcriber] in await strategy.run(transcriber) }
    }

    func pause() {
        source.stop()
        isPaused = true
    }

    func resume() {
        try? source.start(device: device, onChunk: onChunk)
        isPaused = false
    }

    /// 换麦克风；新设备开不起来就退回原设备（AudioSource.switchDevice），录音不会静默中断。
    /// 结果写进 notice，录音页短暂提示「已切换到 xxx」；波形随新设备的电平立刻变化。
    @discardableResult
    func switchDevice(_ device: InputDevice) -> Bool {
        let ok = isPaused || source.switchDevice(from: self.device, to: device, onChunk: onChunk)
        if ok {
            self.device = device
            remember(device)
        }
        notice = MicNotice(name: device.name, ok: ok)
        return ok
    }

    private func remember(_ device: InputDevice) {
        UserDefaults.standard.set(device.uid, forKey: Prefs.micDevice)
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

    /// 来源回调落到主线程后的入口；暂停期间到达的尾包直接丢弃。
    func receive(_ samples: [Float], _ level: Float) {
        guard !isPaused else { return }
        transcriber.append(samples)
        levels = AudioLevel.push(levels, level, cap: Self.barCount)
    }

    /// 演示态：灌入波形，不开麦克风。
    func demo(levels: [Float]) {
        self.levels = levels
    }
}

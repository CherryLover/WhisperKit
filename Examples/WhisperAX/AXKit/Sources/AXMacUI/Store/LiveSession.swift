import AXEngine
import Foundation
import Observation

// ┌──────────────────────────────────────────────────────────────────┐
// │ LiveSession：一次录音 = 采集 + 实时转写 + 波形                       │
// │                                                                  │
// │   AudioCapture ──chunk──► receive ──► transcriber.append          │
// │                                  └──► levels（波形，最近 64 格）    │
// │                                                                  │
// │ 暂停 = 停止采集（释放麦克风），继续 = 重新开始采集；切换麦克风同理。   │
// │ 计时直接取 transcriber.duration，暂停期间自然不计入。                │
// └──────────────────────────────────────────────────────────────────┘

@MainActor @Observable
final class LiveSession {
    static let barCount = 64

    let transcriber: LiveTranscriber
    private(set) var levels: [Float] = []
    private(set) var isPaused = false
    private(set) var device: InputDevice?
    /// 模型加载失败时的提示；录音本身不受影响。
    var engineError: String?
    /// 结束后把结果复制到剪贴板（菜单栏快速录音发起，或在面板里点了「完成并复制」）。
    var copyWhenDone = false

    @ObservationIgnored private var capture: AudioCapture?
    @ObservationIgnored private var loop: Task<Void, Never>?

    init(options: TranscribeOptions) {
        transcriber = LiveTranscriber(options: options)
    }

    var isTranscribing: Bool { transcriber.engine != nil }

    func start(device: InputDevice?) throws {
        let capture = AudioCapture { [weak self] samples, level in
            Task { @MainActor in self?.receive(samples, level) }
        }
        try capture.start(device: device)
        self.capture = capture
        self.device = device
    }

    func attach(_ engine: any TranscriptionEngine) {
        transcriber.engine = engine
        loop = Task { [transcriber] in await transcriber.run() }
    }

    func pause() {
        capture?.stop()
        isPaused = true
    }

    func resume() {
        try? capture?.start(device: device)
        isPaused = false
    }

    /// 换麦克风；新设备开不起来就退回原设备，不让录音静默中断。
    func switchDevice(_ device: InputDevice) {
        let previous = self.device
        self.device = device
        guard !isPaused, let capture else { return remember(device) }
        do {
            try capture.start(device: device)
            remember(device)
        } catch {
            self.device = previous
            try? capture.start(device: previous)
        }
    }

    private func remember(_ device: InputDevice) {
        UserDefaults.standard.set(device.uid, forKey: Prefs.micDevice)
    }

    func stop() {
        capture?.stop()
        loop?.cancel()
    }

    /// 等实时识别循环真正退出——之后才能把同一个引擎交给整段识别。
    func drained() async {
        await loop?.value
    }

    /// 采集回调落到主线程后的入口；暂停期间到达的尾包直接丢弃。
    func receive(_ samples: [Float], _ level: Float) {
        guard !isPaused else { return }
        transcriber.append(samples)
        levels = Array((levels + [level]).suffix(Self.barCount))
    }

    /// 演示 / 验证：用文件采样代替麦克风，与采集回调走同一个入口。
    func feed(_ samples: [Float]) {
        receive(samples, AudioCapture.level(samples))
    }

    /// 演示态：灌入波形，不开麦克风。
    func demo(levels: [Float]) {
        self.levels = levels
    }
}

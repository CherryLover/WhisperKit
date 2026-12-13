import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ AudioSource：实时录音的音频来源（LiveSession 只认这个协议）            │
// │                                                                  │
// │   AudioCapture     麦克风 ──► 16kHz Float（真实录音）               │
// │   FileAudioSource  采样数组 ──按墙钟节奏──► 16kHz Float（回放模拟）   │
// │                                                                  │
// │   authorize ─► start(device, onChunk) ⇄ stop   （暂停 = stop）     │
// │                                                                  │
// │ 两者对上层完全等价：换来源不需要任何 if 分支，                          │
// │ 远程验证 / 集成测试用文件回放走与麦克风一模一样的实时链路。              │
// └──────────────────────────────────────────────────────────────────┘

/// 一块新采样 + 它的电平（0...1，供波形）。
typealias AudioChunk = @Sendable (_ samples: [Float], _ level: Float) -> Void

protocol AudioSource: AnyObject {
    /// 取得使用权：麦克风弹系统授权，文件直接放行。
    func authorize() async -> Bool
    /// 开始（或暂停后继续）送采样；重复调用先停再开。
    func start(device: InputDevice?, onChunk: @escaping AudioChunk) throws
    func stop()
}

enum AudioLevel {
    /// 电平表的底：-60 dBFS 以下算静音。
    static let floor: Float = -60

    /// RMS 按分贝映射到 0...1：-60 dBFS → 0，0 dBFS → 1。
    /// 用分贝而不是线性 RMS：环境声（≈ -50 dB）也能看见起伏，说话不会一下顶满。
    static func of(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))
        let db = 20 * log10(max(rms, 1e-9))
        return min(1, max(0, (db - floor) / -floor))
    }

    /// 滚动波形：追加一格，只留最近 cap 格。
    static func push(_ history: [Float], _ level: Float, cap: Int) -> [Float] {
        Array((history + [level]).suffix(cap))
    }
}

/// 一次换麦克风的结果，供界面短暂提示「已切换到 xxx」/「切换失败，已退回」。
struct MicNotice: Equatable {
    let name: String
    let ok: Bool
    let id = UUID()
}

extension AudioSource {
    /// 换输入设备：新设备开不起来就退回原设备，采集不会静默中断。返回是否换成功。
    /// 录音页（LiveSession）与设置页监听（MicMonitor）共用这一条退回逻辑。
    func switchDevice(from previous: InputDevice?, to device: InputDevice?, onChunk: @escaping AudioChunk) -> Bool {
        do {
            try start(device: device, onChunk: onChunk)
            return true
        } catch {
            try? start(device: previous, onChunk: onChunk)
            return false
        }
    }
}

// ─── 文件回放 ──────────────────────────────────────────────────────

/// 把一段已解码的采样按真实时间节奏「录」出来：每 100 ms 送出这段时间应到的采样。
/// 暂停后从断点继续；送完即停，不循环。只在主线程使用。
final class FileAudioSource: AudioSource, @unchecked Sendable {
    static let period = Duration.milliseconds(100)

    let samples: [Float]
    /// 回放倍速；App 内恒为 1，单元测试可加速。
    let speed: Double
    /// 已送出的采样数。
    private(set) var position = 0
    private var pump: Task<Void, Never>?

    init(samples: [Float], speed: Double = 1) {
        self.samples = samples
        self.speed = speed
    }

    var isFinished: Bool { position >= samples.count }

    func authorize() async -> Bool { true }

    func start(device: InputDevice?, onChunk: @escaping AudioChunk) throws {
        stop()
        pump = Task { @MainActor [weak self] in await self?.run(onChunk) }
    }

    func stop() {
        pump?.cancel()
        pump = nil
    }

    @MainActor
    private func run(_ onChunk: AudioChunk) async {
        let clock = ContinuousClock()
        let (begin, base) = (clock.now, position)
        while !Task.isCancelled, !isFinished {
            try? await Task.sleep(for: Self.period)
            guard !Task.isCancelled else { return }
            let elapsed = (clock.now - begin) / .seconds(1)
            let due = min(samples.count, base + Int(elapsed * speed * Double(axSampleRate)))
            let chunk = Array(samples[position ..< due])
            position = due
            onChunk(chunk, AudioLevel.of(chunk))
        }
    }
}

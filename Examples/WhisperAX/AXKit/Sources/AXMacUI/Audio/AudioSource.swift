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
    /// RMS 电平映射到 0...1。
    static func of(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))
        return min(1, rms * 8)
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

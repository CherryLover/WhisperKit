import Foundation
import MLX

// ┌──────────────────────────────────────────────────────────────────┐
// │ MelFrontend：16 kHz 波形 → 归一化 log-Mel（NeMo / Cohere 风格）      │
// │                                                                  │
// │   dither(1e-5, key=N) → 预加重 0.97 → 两侧补零 256                  │
// │   → 512 点帧 / hop 160 / 对称 Hann(400) 居中补到 512 → |rfft|²       │
// │   → Slaney Mel(128) → log(x + 2⁻²⁴)                               │
// │   → 每个 Mel 通道在前 N/160 帧上做均值/无偏标准差归一化              │
// │   → 超出有效长度的帧置 0                                            │
// │                                                                  │
// │ 与 mlx-audio CohereAudioFrontend 逐步对齐（单测对照 Python 数值）。   │
// └──────────────────────────────────────────────────────────────────┘

struct MelFrontend {
    static let nFFT = 512
    static let hop = 160
    static let windowLength = 400
    static let melCount = 128
    static let preemphasis: Float = 0.97
    static let logGuard: Float = 1.0 / Float(1 << 24)
    static let normEpsilon: Float = 1e-5

    var dither: Float = 1e-5
    let window = MLXArray(Self.paddedHann())
    let filterbank = MLXArray(Self.slaneyFilterbank(), [Self.melCount, Self.nFFT / 2 + 1])

    /// 波形 → (特征 [1, 帧数, 128] float32, 有效帧数)
    func callAsFunction(_ samples: [Float]) -> (MLXArray, Int) {
        let length = samples.count / Self.hop
        let logMel = log(matmul(filterbank, power(prepare(samples)).T) + Self.logGuard)  // [128, 帧]
        return (normalize(logMel, length: length).T[.newAxis], length)
    }

    // 加抖动、预加重
    private func prepare(_ samples: [Float]) -> MLXArray {
        let n = samples.count
        let noise = MLXRandom.normal([n], key: MLXRandom.key(UInt64(n)))
        let x = MLXArray(samples) + dither * noise
        guard n > 1 else { return x }
        return concatenated([x[..<1], x[1...] - Self.preemphasis * x[..<(n - 1)]])
    }

    // 居中补零后分帧，返回功率谱 [帧, 257]
    private func power(_ x: MLXArray) -> MLXArray {
        let pad = Self.nFFT / 2
        let padded = MLX.padded(x, width: IntOrPair(pad))
        let frames = 1 + (padded.dim(0) - Self.nFFT) / Self.hop
        let framed = asStrided(padded, [frames, Self.nFFT], strides: [Self.hop, 1])
        return square(abs(MLXFFT.rfft(framed * window)))
    }

    // 逐通道归一化 + 无效帧置零
    private func normalize(_ mel: MLXArray, length: Int) -> MLXArray {
        let head = mel[0..., ..<length]
        let mean = head.mean(axis: 1, keepDims: true)
        let variance = square(head - mean).sum(axis: 1, keepDims: true) / Float(max(length - 1, 1))
        let normalized = (mel - mean) / (sqrt(variance) + Self.normEpsilon)
        let valid = MLXArray.arange(mel.dim(1)) .< MLXArray(Int32(length))
        return which(valid[.newAxis], normalized, MLXArray(Float(0)))
    }
}

// ─── 常量表（CPU 上用 Double 一次性算好） ───────────────────────────────

extension MelFrontend {
    /// 对称 Hann(400)，两侧补零到 512。
    static func paddedHann() -> [Float] {
        let side = (nFFT - windowLength) / 2
        let hann = (0 ..< windowLength).map { n in
            Float(0.5 * (1 - cos(2 * Double.pi * Double(n) / Double(windowLength - 1))))
        }
        return [Float](repeating: 0, count: side) + hann + [Float](repeating: 0, count: nFFT - windowLength - side)
    }

    /// Slaney 刻度、Slaney 归一化的三角滤波器组，行优先 [128, 257]。
    static func slaneyFilterbank(sampleRate: Double = 16_000) -> [Float] {
        let bins = nFFT / 2 + 1
        let maxMel = hzToMel(sampleRate / 2)
        let edges = (0 ..< melCount + 2).map { melToHz(maxMel * Double($0) / Double(melCount + 1)) }
        let freqs = (0 ..< bins).map { (sampleRate / 2) * Double($0) / Double(bins - 1) }
        return (0 ..< melCount).flatMap { m in
            freqs.map { f in Float(triangle(f, edges[m], edges[m + 1], edges[m + 2])) }
        }
    }

    private static func triangle(_ f: Double, _ lo: Double, _ mid: Double, _ hi: Double) -> Double {
        let rising = (f - lo) / (mid - lo)
        let falling = (hi - f) / (hi - mid)
        return max(0, min(rising, falling)) * 2 / (hi - lo)
    }

    private static let melStep = 200.0 / 3
    private static let logStep = log(6.4) / 27
    private static let breakMel = 1000.0 / melStep

    static func hzToMel(_ hz: Double) -> Double {
        hz < 1000 ? hz / melStep : breakMel + log(hz / 1000) / logStep
    }

    static func melToHz(_ mel: Double) -> Double {
        mel < breakMel ? mel * melStep : 1000 * exp(logStep * (mel - breakMel))
    }
}

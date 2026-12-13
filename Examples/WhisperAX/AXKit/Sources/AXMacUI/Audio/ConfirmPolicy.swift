import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ ConfirmPolicy：实时转写里「哪些字可以定稿」的唯一规则（纯函数）        │
// │                                                                  │
// │ ① 两轮一致：未定稿窗口每秒重识别一次                                 │
// │                                                                  │
// │   上一轮  ┌A┐┌B┐┌C~~                                              │
// │   这一轮  ┌A┐┌B┐┌C'┐┌D~~                                          │
// │           └──┴──┘ 与上一轮逐段一致、且不是最后一段 → 定稿           │
// │   最后一段永远是「正在识别」——它的结尾可能还在说。                   │
// │                                                                  │
// │ ② 切刀：在窗口里找切点，切点之前整段定稿（按 100 ms 帧能量）          │
// │   [头 1 s | ……可切区…… | 尾 1 s]                                   │
// │     · 停顿：最靠后的、连续 3 帧都低于窗口平均能量 2% 的中间帧         │
// │     · 超窗（> maxWindow）且没有停顿：后半可切区里能量最低的帧          │
// │   切在停顿处 → 不劈字；对只给一个分段的引擎（Cohere）也能出黑字。      │
// └──────────────────────────────────────────────────────────────────┘

enum ConfirmPolicy {
    struct Step: Equatable {
        /// 新定稿的分段，时间为相对窗口起点的秒数。
        var confirmed: [TranscriptSegment]
        /// 仍在变化的尾巴。
        var tail: [TranscriptSegment]
        /// 窗口起点应前移的秒数。
        var advance: Double
    }

    /// 灰字最长秒数。M4 Max + Nano 实测：一轮（切刀定稿 + 重识别 ≤ 8 s 窗口）p95 ≈ 0.3 s，
    /// 远小于 1 s 的步长；12 s 只是没有停顿时的兜底，再长只会让黑字来得更晚。
    static let maxWindow = 12.0
    static let frameSamples = axSampleRate / 10
    /// 可切区两端各留 1 s：开头太短不值得单独定稿，结尾可能正在说。
    static let marginFrames = 10
    /// 帧能量低于窗口平均的这个比例算「安静」。
    static let pauseRatio: Float = 0.02

    static func step(previous: [TranscriptSegment], current: [TranscriptSegment]) -> Step {
        let n = agreedPrefix(previous, current)
        let confirmed = Array(current.prefix(n))
        return Step(confirmed: confirmed, tail: Array(current.dropFirst(n)), advance: confirmed.last.map(\.end) ?? 0)
    }

    /// 两轮结果开头逐段文字一致的段数，不含这一轮的最后一段。
    static func agreedPrefix(_ previous: [TranscriptSegment], _ current: [TranscriptSegment]) -> Int {
        zip(previous, current.dropLast())
            .prefix { normalize($0.text) == normalize($1.text) }
            .count
    }

    /// 窗口里的切点（相对窗口起点的采样数）；nil = 这一轮不切。
    static func cut(_ window: ArraySlice<Float>, maxWindow: Double) -> Int? {
        let frames = energies(window)
        let usable = frames.indices.dropFirst(marginFrames).dropLast(marginFrames)
        let quiet = frames.reduce(0, +) / Float(max(frames.count, 1)) * pauseRatio
        if let pause = usable.last(where: { i in frames[i - 1 ... i + 1].allSatisfy { $0 <= quiet } }) {
            return pause * frameSamples
        }
        guard Double(window.count) / Double(axSampleRate) > maxWindow else { return nil }
        let late = usable.filter { $0 >= frames.count / 2 }
        return (late.min { frames[$0] < frames[$1] } ?? frames.count / 2) * frameSamples
    }

    /// 每 100 ms 一帧的能量（平方和），不足一帧的尾巴不计。
    static func energies(_ window: ArraySlice<Float>) -> [Float] {
        stride(from: window.startIndex, through: window.endIndex - frameSamples, by: frameSamples).map { start in
            window[start ..< start + frameSamples].reduce(0) { $0 + $1 * $1 }
        }
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ ConfirmPolicy：实时转写里「哪些字可以定稿」的唯一规则（纯函数）        │
// │                                                                  │
// │   未定稿窗口 [confirmedEnd ..< now] 每秒重识别一次：                 │
// │                                                                  │
// │   上一轮  ┌A┐┌B┐┌C~~                                              │
// │   这一轮  ┌A┐┌B┐┌C'┐┌D~~                                          │
// │           └──┴──┘ 与上一轮逐段一致、且不是最后一段 → 定稿           │
// │                                                                  │
// │   窗口超过 maxWindow：不等一致，除最后一段外全部定稿（至少一段），    │
// │   保证窗口不会无限增长；窗口里什么都没识别出来 → 丢弃静音只留 1 秒。  │
// │ 最后一段永远是「正在识别」——它的结尾可能还在说。                     │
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

    static let maxWindow = 20.0
    static let silenceKeep = 1.0

    static func step(previous: [TranscriptSegment], current: [TranscriptSegment], window: Double) -> Step {
        let overflow = window > maxWindow
        let n = overflow ? max(current.count - 1, min(current.count, 1)) : agreedPrefix(previous, current)
        let confirmed = Array(current.prefix(n))
        let advance = confirmed.last.map(\.end) ?? (overflow ? max(0, window - silenceKeep) : 0)
        return Step(confirmed: confirmed, tail: Array(current.dropFirst(n)), advance: advance)
    }

    /// 两轮结果开头逐段文字一致的段数，不含这一轮的最后一段。
    static func agreedPrefix(_ previous: [TranscriptSegment], _ current: [TranscriptSegment]) -> Int {
        zip(previous, current.dropLast())
            .prefix { normalize($0.text) == normalize($1.text) }
            .count
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

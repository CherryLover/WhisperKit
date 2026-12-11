import AXEngine
import Foundation
import Observation

// ┌──────────────────────────────────────────────────────────────────┐
// │ LiveTranscriber：与引擎无关的「伪流式」转写                          │
// │                                                                  │
// │   append(采样) ──► samples ─┬─ [0 ..< confirmedEnd]  已定稿        │
// │                            └─ [confirmedEnd ..< now] 未定稿窗口    │
// │                                      │ tick()：重识别窗口          │
// │                                      ▼                           │
// │                               ConfirmPolicy.step                 │
// │                                ├─ confirmed += 定稿段（绝对时间）  │
// │                                └─ hypothesis = 尾巴（灰字）        │
// │                                                                  │
// │ 引擎只需实现一次性 transcribe，任何 TranscriptionEngine 都能接。     │
// │ 停止后由上层对全部 samples 再跑一遍完整识别（整理全文）。             │
// └──────────────────────────────────────────────────────────────────┘

@MainActor @Observable
final class LiveTranscriber {
    /// 已录到的全部采样（暂停期间不追加）。
    private(set) var samples: [Float] = []
    /// 已定稿的分段，绝对时间。
    var confirmed: [TranscriptSegment] = []
    /// 正在识别、可能还会变的文字。
    var hypothesis = ""
    var language: String?
    /// 未设置引擎时只录音不出字（例如模型还在加载）。
    var engine: (any TranscriptionEngine)?

    var options: TranscribeOptions
    /// 两次识别之间至少新增多少秒音频。
    let minStep: Double

    private var confirmedEnd = 0
    private var lastPassCount = 0
    private var previous: [TranscriptSegment] = []

    init(options: TranscribeOptions, minStep: Double = 1.0) {
        self.options = options
        self.minStep = minStep
    }

    var duration: Double { Double(samples.count) / Double(axSampleRate) }

    func append(_ chunk: [Float]) {
        samples.append(contentsOf: chunk)
    }

    // ─── 一轮识别 ──────────────────────────────────────────────────

    /// 新音频足够时识别一次未定稿窗口；返回是否真的跑了。
    @discardableResult
    func tick() async -> Bool {
        guard let engine, samples.count - lastPassCount >= Int(minStep * Double(axSampleRate)) else { return false }
        let start = confirmedEnd
        let end = samples.count
        lastPassCount = end
        guard let result = try? await engine.transcribe(Array(samples[start..<end]), options: options,
                                                         progress: nil, onSegment: nil) else { return true }
        apply(result, windowStart: start, windowEnd: end)
        return true
    }

    /// 持续循环，直到所在 Task 被取消。
    func run(interval: Duration = .milliseconds(300)) async {
        while !Task.isCancelled {
            let ran = await tick()
            if !ran { try? await Task.sleep(for: interval) }
        }
    }

    /// 停止后的整段高质量识别。
    func finalPass(progress: @escaping @Sendable (Double) -> Void,
                   onSegment: @escaping @Sendable (TranscriptSegment) -> Void) async throws -> Transcript {
        guard let engine else { throw EngineError.failed("No engine") }
        return try await engine.transcribe(samples, options: options, progress: progress, onSegment: onSegment)
    }

    // ─── 定稿 ──────────────────────────────────────────────────────

    func apply(_ result: Transcript, windowStart: Int, windowEnd: Int) {
        let rate = Double(axSampleRate)
        let window = Double(windowEnd - windowStart) / rate
        let step = ConfirmPolicy.step(previous: previous, current: result.segments, window: window)
        let offset = Double(windowStart) / rate
        confirmed += step.confirmed.map { TranscriptSegment(start: $0.start + offset, end: $0.end + offset, text: $0.text) }
        confirmedEnd = min(windowEnd, windowStart + Int(step.advance * rate))
        previous = step.tail
        hypothesis = step.tail.joinedText
        language = result.language ?? language
    }
}

import AXEngine
import Foundation
import Observation

// ┌──────────────────────────────────────────────────────────────────┐
// │ LiveTranscriber：与引擎无关的「伪流式」转写                          │
// │                                                                  │
// │   append(采样) ──► samples ─┬─ [0 ..< confirmedEnd]  已定稿        │
// │                            └─ [confirmedEnd ..< now] 未定稿窗口    │
// │                                                                  │
// │   tick()：                                                        │
// │     ① ConfirmPolicy.cut 找到停顿（或窗口超 maxWindow）─► 切一刀       │
// │        [起点 ..< 切点] 单独识别、全部定稿（切在停顿，不劈字）           │
// │     ② 识别剩余窗口 ─► ConfirmPolicy.step                           │
// │          ├─ confirmed += 与上一轮一致的前缀段（绝对时间）            │
// │          └─ hypothesis = 尾巴（灰字）                              │
// │                                                                  │
// │ 只有一个分段的引擎（Cohere：≤35 s 一段）靠 ① 出黑字：说话一停顿就定稿，│
// │ 灰字最多约 maxWindow 秒，每 tick 的识别量也就有了上界。               │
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
    /// 原生流式中断的原因（录音继续，停止后照常整理全文）。
    var liveError: CloudError?

    var options: TranscribeOptions
    /// 两次识别之间至少新增多少秒音频。
    let minStep: Double
    /// 未定稿窗口的上限（秒），超过即在安静处强制定稿。
    let maxWindow: Double
    /// 每轮识别的耗时记录（验证「跟得上实时」用）。
    @ObservationIgnored private(set) var ticks: [Tick] = []

    private var confirmedEnd = 0
    private var lastPassCount = 0
    private var previous: [TranscriptSegment] = []

    struct Tick: Sendable {
        /// 本轮识别截至的录音时刻、窗口长度、耗时，单位秒。
        let audio, window, seconds: Double
    }

    init(options: TranscribeOptions, minStep: Double = 1.0, maxWindow: Double = ConfirmPolicy.maxWindow) {
        self.options = options
        self.minStep = minStep
        self.maxWindow = maxWindow
    }

    var duration: Double { Double(samples.count) / Double(axSampleRate) }

    func append(_ chunk: [Float]) {
        samples.append(contentsOf: chunk)
    }

    // ─── 一轮识别 ──────────────────────────────────────────────────

    /// 新音频足够时识别一次未定稿窗口；返回是否真的跑了。
    @discardableResult
    func tick() async -> Bool {
        guard let engine, samples.count - lastPassCount >= Int(minStep * rate) else { return false }
        let end = samples.count
        lastPassCount = end
        let clock = ContinuousClock()
        let began = clock.now
        if let cut = ConfirmPolicy.cut(samples[confirmedEnd ..< end], maxWindow: maxWindow) {
            await commit(upTo: confirmedEnd + cut, engine)
        }
        let start = confirmedEnd
        if let result = await recognize(start ..< end, engine) {
            apply(result, windowStart: start, windowEnd: end)
        }
        let seconds = (clock.now - began) / .seconds(1)
        ticks.append(Tick(audio: Double(end) / rate, window: Double(end - start) / rate, seconds: seconds))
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

    /// 一次识别；失败（含停止时的取消）视为没有文字，实时显示只是预览，整理全文兜底。
    private func recognize(_ range: Range<Int>, _ engine: any TranscriptionEngine) async -> Transcript? {
        try? await engine.transcribe(Array(samples[range]), options: options, progress: nil, onSegment: nil)
    }

    /// [confirmedEnd ..< cut] 整段定稿，窗口起点移到切点。
    private func commit(upTo cut: Int, _ engine: any TranscriptionEngine) async {
        let start = confirmedEnd
        let result = await recognize(start ..< cut, engine)
        confirmed += shifted(result?.segments ?? [], by: start)
        confirmedEnd = cut
        previous = []
        language = result?.language ?? language
    }

    func apply(_ result: Transcript, windowStart: Int, windowEnd: Int) {
        let step = ConfirmPolicy.step(previous: previous, current: result.segments)
        confirmed += shifted(step.confirmed, by: windowStart)
        confirmedEnd = min(windowEnd, windowStart + Int(step.advance * rate))
        previous = step.tail
        hypothesis = step.tail.joinedText
        language = result.language ?? language
    }

    private var rate: Double { Double(axSampleRate) }

    private func shifted(_ segments: [TranscriptSegment], by start: Int) -> [TranscriptSegment] {
        let offset = Double(start) / rate
        return segments.map { TranscriptSegment(start: $0.start + offset, end: $0.end + offset, text: $0.text) }
    }
}

// ─── 实时策略：一处决定怎么出字 ─────────────────────────────────────
//
//   引擎实现 StreamingTranscriptionEngine ─► NativeLive（喂采样，收 partial / final）
//   否则                                  ─► WindowedLive（上面的 tick 循环）
//
// 两者写的是同一组状态（confirmed 黑字 / hypothesis 灰字），录音页与气泡无需区分。

@MainActor
protocol LiveStrategy: Sendable {
    /// 跑到所在 Task 被取消为止。
    func run(_ transcriber: LiveTranscriber) async
}

@MainActor
enum LiveStrategies {
    static func `for`(_ engine: any TranscriptionEngine) -> any LiveStrategy {
        (engine as? any StreamingTranscriptionEngine).map(NativeLive.init) ?? WindowedLive()
    }
}

struct WindowedLive: LiveStrategy {
    func run(_ transcriber: LiveTranscriber) async { await transcriber.run() }
}

/// 原生流式：每 100 ms 把新采样喂给引擎；停止（取消）后送完尾巴、等最后的定稿再退出。
struct NativeLive: LiveStrategy {
    let engine: any StreamingTranscriptionEngine

    func run(_ transcriber: LiveTranscriber) async {
        let stream: any TranscriptionStream
        do {
            stream = try await engine.openStream(options: transcriber.options)
        } catch {
            transcriber.liveError = error as? CloudError ?? .network
            return
        }
        let listener = Task { for await event in stream.events { transcriber.receive(event) } }
        var fed = 0
        while !Task.isCancelled {
            fed = transcriber.feed(stream, from: fed)
            try? await Task.sleep(for: .milliseconds(100))
        }
        let tail = Array(transcriber.samples[fed...])
        await Task { stream.feed(tail); await stream.finish() }.value   // 不继承取消
        await listener.value
    }
}

extension LiveTranscriber {
    /// 把 [from ..< 末尾] 的新采样交给流，返回新的游标。
    func feed(_ stream: any TranscriptionStream, from start: Int) -> Int {
        guard samples.count > start else { return start }
        stream.feed(Array(samples[start...]))
        return samples.count
    }

    /// 流事件 → 黑字 / 灰字。原生流式的定稿没有时间戳：按「上一段结束 → 当前录音时长」记。
    func receive(_ event: StreamEvent) {
        switch event {
        case .partial(let text): hypothesis = text
        case .final(let text):
            confirmed.append(TranscriptSegment(start: confirmed.last?.end ?? 0, end: duration, text: text))
            hypothesis = ""
        case .session: break
        case .failed(let error): liveError = error
        }
    }
}

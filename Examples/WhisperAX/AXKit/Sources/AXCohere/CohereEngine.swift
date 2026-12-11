import AXEngine
import MLX

// ┌──────────────────────────────────────────────────────────────────┐
// │ CohereEngine：TranscriptionEngine 的 Cohere 实现                    │
// │                                                                  │
// │   samples ─Chunker─► [≤35 s 块] ─CohereModel─► 每块一个分段           │
// │                                    │                             │
// │                                    ├─ onSegment(分段)  逐块回调    │
// │                                    └─ progress(已处理/总长)         │
// │                                                                  │
// │ actor 串行化：同一个模型同一时刻只跑一段音频。                         │
// │ 分段时间戳 = 块的起止时间（词级对齐头尚未接入）。                       │
// └──────────────────────────────────────────────────────────────────┘

actor CohereEngine: TranscriptionEngine {
    /// 这些语言的文字不用空格分词，块与块之间直接拼接。
    static let unspacedLanguages: Set<String> = ["zh", "ja"]

    nonisolated let descriptor: ModelDescriptor
    private var model: CohereModel?

    init(descriptor: ModelDescriptor, model: CohereModel) {
        self.descriptor = descriptor
        self.model = model
    }

    func transcribe(
        _ samples: [Float],
        options: TranscribeOptions,
        progress: (@Sendable (Double) -> Void)?,
        onSegment: (@Sendable (TranscriptSegment) -> Void)?
    ) async throws -> Transcript {
        guard let model else { throw EngineError.failed("Model unloaded: \(descriptor.id)") }
        var segments: [TranscriptSegment] = []
        var languages: [String] = []
        for range in Chunker.ranges(samples) {
            try Task.checkCancellation()
            let chunk = model.transcribe(Array(samples[range]), language: options.language)
            languages.append(chunk.language)
            if let segment = Self.segment(chunk, range, isFirst: segments.isEmpty) {
                segments.append(segment)
                onSegment?(segment)
            }
            progress?(Double(range.upperBound) / Double(samples.count))
        }
        return Transcript(segments: segments, language: Self.majority(languages))
    }

    func unload() async {
        model = nil
        Memory.clearCache()
    }

    /// 空块（静音）不产出分段；非首段按语言决定是否以空格开头，
    /// 这样 Transcript.text（直接拼接）就是正确的整段文字。
    static func segment(_ chunk: ChunkResult, _ range: Range<Int>, isFirst: Bool) -> TranscriptSegment? {
        guard !chunk.text.isEmpty else { return nil }
        let gap = isFirst || unspacedLanguages.contains(chunk.language) ? "" : " "
        let rate = Double(axSampleRate)
        return TranscriptSegment(
            start: Double(range.lowerBound) / rate, end: Double(range.upperBound) / rate, text: gap + chunk.text)
    }

    static func majority(_ languages: [String]) -> String? {
        Dictionary(languages.map { ($0, 1) }, uniquingKeysWith: +).max { $0.value < $1.value }?.key
    }
}

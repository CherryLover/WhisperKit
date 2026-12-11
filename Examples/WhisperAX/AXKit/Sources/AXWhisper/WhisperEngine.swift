import AXEngine
import Foundation
import WhisperKit

// ┌──────────────────────────────────────────────────────────────────┐
// │ WhisperEngine：一个已加载的 WhisperKit 实例。                       │
// │                                                                  │
// │   samples ──► DecodingOptions(VAD 分块) ──► WhisperKit.transcribe │
// │                  │ token 回调：上报进度 / 响应取消                  │
// │                  └ segment 回调：逐段上报（时间已是绝对值）         │
// │                                                                  │
// │ 同一个 WhisperKit 不能并发 transcribe（segment 回调挂在实例上）；   │
// │ 调用方（LiveTranscriber / AppStore）保证一次只跑一个。              │
// └──────────────────────────────────────────────────────────────────┘

actor WhisperEngine: TranscriptionEngine {
    nonisolated let descriptor: ModelDescriptor
    private let kit: KitBox
    private let tuning: @Sendable () -> WhisperTuning

    init(descriptor: ModelDescriptor, kit: WhisperKit, tuning: @escaping @Sendable () -> WhisperTuning) {
        self.descriptor = descriptor
        self.kit = KitBox(kit)
        self.tuning = tuning
    }

    func transcribe(
        _ samples: [Float],
        options: TranscribeOptions,
        progress: (@Sendable (Double) -> Void)?,
        onSegment: (@Sendable (TranscriptSegment) -> Void)?
    ) async throws -> Transcript {
        let kit = kit
        let meter = ProgressMeter(report: progress)
        kit.value.segmentDiscoveryCallback = { found in
            found.forEach { onSegment?(TranscriptSegment($0)) }
        }
        defer { kit.value.segmentDiscoveryCallback = nil }

        let results = try await kit.value.transcribe(
            audioArray: samples,
            decodeOptions: decodeOptions(options),
            callback: { _ in
                meter.update(kit.value.progress.fractionCompleted)
                return Task.isCancelled ? false : nil
            }
        )
        try Task.checkCancellation()
        meter.update(1)
        return Transcript(results)
    }

    func unload() async {
        await kit.value.unloadModels()
    }

    private func decodeOptions(_ options: TranscribeOptions) -> DecodingOptions {
        DecodingOptions(
            task: tuning().translate ? .translate : .transcribe,
            language: options.language,
            temperatureFallbackCount: 3,
            usePrefillPrompt: true,
            detectLanguage: options.language == nil,
            skipSpecialTokens: true,
            withoutTimestamps: !options.timestamps,
            chunkingStrategy: .vad
        )
    }
}

// ─── 辅助 ──────────────────────────────────────────────────────────

/// WhisperKit 不是 Sendable；它只在 actor 内部与其自身的回调里被访问。
private final class KitBox: @unchecked Sendable {
    let value: WhisperKit
    init(_ value: WhisperKit) { self.value = value }
}

/// 把 WhisperKit 抖动的进度收敛成单调递增的 0...1。
private final class ProgressMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var best = 0.0
    private let report: (@Sendable (Double) -> Void)?

    init(report: (@Sendable (Double) -> Void)?) { self.report = report }

    func update(_ value: Double) {
        lock.lock()
        let next = max(best, min(value, 1))
        let changed = next > best
        best = next
        lock.unlock()
        if changed { report?(next) }
    }
}

extension TranscriptSegment {
    init(_ s: TranscriptionSegment) {
        self.init(start: Double(s.start), end: Double(s.end), text: s.text)
    }
}

extension Transcript {
    init(_ results: [TranscriptionResult]) {
        let segments = results.flatMap(\.segments).map(TranscriptSegment.init).sorted { $0.start < $1.start }
        self.init(segments: segments, language: results.first?.language)
    }
}

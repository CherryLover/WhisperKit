import AXEngine
import CoreML
import WhisperKit

// ┌──────────────────────────────────────────────────────────────────┐
// │ WhisperCatalog：对外暴露的 Whisper 模型清单 + 运行时调参。          │
// │                                                                  │
// │   id（稳定，持久化）──► variant（whisperkit-coreml 仓库目录名）     │
// │                    └─► tokenizer（决定下载哪个分词器）             │
// └──────────────────────────────────────────────────────────────────┘

enum WhisperCatalog {
    struct Entry: Sendable {
        let descriptor: ModelDescriptor
        let variant: String
        let tokenizer: ModelVariant
    }

    static let all: [Entry] = [
        Entry(
            descriptor: ModelDescriptor(
                id: "whisper-large-v3-turbo", displayName: "Whisper Large v3 Turbo", runtime: .coreML,
                summary: "High accuracy, 99 languages, stable on Chinese",
                approxBytes: 632_000_000, badge: .recommended, languages: nil,
                capabilities: Capabilities(timestamps: .segment)),
            variant: "openai_whisper-large-v3-v20240930_turbo_632MB",
            tokenizer: .largev3
        ),
        Entry(
            descriptor: ModelDescriptor(
                id: "whisper-small", displayName: "Whisper Small", runtime: .coreML,
                summary: "Fastest, fits older Macs, slightly less accurate",
                approxBytes: 487_000_000, badge: .fastest, languages: nil,
                capabilities: Capabilities(timestamps: .segment)),
            variant: "openai_whisper-small",
            tokenizer: .small
        ),
    ]

    static func entry(_ id: String) -> Entry? { all.first { $0.descriptor.id == id } }

    static func require(_ id: String) throws -> Entry {
        guard let entry = entry(id) else { throw EngineError.unknownModel(id) }
        return entry
    }
}

// ─── 调参 ──────────────────────────────────────────────────────────

/// Whisper 专属、契约之外的设置。由 UI 通过闭包注入，引擎每次使用时读取。
public struct WhisperTuning: Sendable {
    /// 运行芯片。
    public enum Compute: String, CaseIterable, Sendable {
        case auto, neuralEngine, gpu, cpu

        /// 映射到 WhisperKit 的 ModelComputeOptions；auto = WhisperKit 默认（ANE 优先）。
        var options: ModelComputeOptions {
            switch self {
            case .auto: ModelComputeOptions()
            case .neuralEngine: Self.uniform(.cpuAndNeuralEngine)
            case .gpu: Self.uniform(.cpuAndGPU)
            case .cpu: Self.uniform(.cpuOnly)
            }
        }

        private static func uniform(_ units: MLComputeUnits) -> ModelComputeOptions {
            ModelComputeOptions(melCompute: units, audioEncoderCompute: units, textDecoderCompute: units)
        }
    }

    public var compute: Compute
    /// 同时翻译成英文（Whisper 的 translate 任务）。
    public var translate: Bool

    public init(compute: Compute = .auto, translate: Bool = false) {
        self.compute = compute
        self.translate = translate
    }
}

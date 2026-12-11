import AXEngine

// ┌──────────────────────────────────────────────────────────────────┐
// │ CohereProvider：Cohere Transcribe 2 / Nano，MLX 推理。              │
// │ 占位实现 —— 由引擎侧 agent 填充；models 列表已是最终形态。            │
// └──────────────────────────────────────────────────────────────────┘

public struct CohereProvider: ModelProvider {
    public init() {}

    static let languages = ["ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"]

    public var models: [ModelDescriptor] {
        [
            ModelDescriptor(id: "cohere-transcribe-2-nano", displayName: "Cohere Transcribe 2 Nano",
                            runtime: .mlx, summary: "Next-gen model, 14 languages, small and fast",
                            approxBytes: nil, badge: .new, languages: Self.languages),
            ModelDescriptor(id: "cohere-transcribe-2", displayName: "Cohere Transcribe 2",
                            runtime: .mlx, summary: "Highest accuracy, best on Mac",
                            approxBytes: nil, badge: nil, languages: Self.languages),
        ]
    }

    public func installState(of id: String) async -> InstallState { .notInstalled }
    public func download(_ id: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        throw EngineError.notImplemented("CohereProvider.download")
    }
    public func delete(_ id: String) async throws {}
    public func load(_ id: String) async throws -> any TranscriptionEngine {
        throw EngineError.notImplemented("CohereProvider.load")
    }
}

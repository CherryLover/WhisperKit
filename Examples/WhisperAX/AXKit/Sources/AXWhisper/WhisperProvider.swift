import AXEngine
import WhisperKit

// ┌──────────────────────────────────────────────────────────────────┐
// │ WhisperProvider：用 WhisperKit（CoreML）实现 AXEngine 协议。       │
// │ 占位实现 —— 由 UI 侧 agent 填充。                                   │
// └──────────────────────────────────────────────────────────────────┘

public struct WhisperProvider: ModelProvider {
    public init() {}

    public var models: [ModelDescriptor] { [] }

    public func installState(of id: String) async -> InstallState { .notInstalled }
    public func download(_ id: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        throw EngineError.notImplemented("WhisperProvider.download")
    }
    public func delete(_ id: String) async throws {}
    public func load(_ id: String) async throws -> any TranscriptionEngine {
        throw EngineError.notImplemented("WhisperProvider.load")
    }
}

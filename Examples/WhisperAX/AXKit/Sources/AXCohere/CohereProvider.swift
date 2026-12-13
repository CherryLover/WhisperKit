import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ CohereProvider：Cohere Transcribe 2 / Nano，MLX 推理。              │
// │                                                                  │
// │   models        ── 描述（体积取自 ModelCatalog）                     │
// │   installState  ── DownloadBoard（进行中/失败）▸ 文件是否齐全          │
// │   download      ── Downloader → Models/<id>/                     │
// │   load          ── CohereModel(目录) 包进 CohereEngine               │
// │   sandboxRoot   ── 沙盒外找已装权重（env ▸ App 沙盒）                 │
// └──────────────────────────────────────────────────────────────────┘

public struct CohereProvider: ModelProvider {
    /// 模型根目录，默认 ~/Library/Application Support/WhisperAX/Models。
    public let root: URL

    public init(root: URL? = nil) {
        self.root = root ?? ModelCatalog.defaultRoot
    }

    /// 沙盒外进程（测试、脚本）找已装权重：AX_COHERE_ROOT ▸ App 沙盒里的 Models ▸ nil（走默认目录）。
    public static var sandboxRoot: URL? {
        if let path = ProcessInfo.processInfo.environment["AX_COHERE_ROOT"] { return URL(fileURLWithPath: path) }
        let sandbox = FileManager.default.homeDirectoryForCurrentUser.appending(
            path: "Library/Containers/com.argmax.whisperkit.WhisperAX/Data/Library/Application Support/WhisperAX/Models")
        return FileManager.default.fileExists(atPath: sandbox.path) ? sandbox : nil
    }

    /// 块级时间戳（≤35 s 一段），实时靠窗口重识别。
    static let capabilities = Capabilities(timestamps: .coarse)

    static let languages = ["ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"]

    public var models: [ModelDescriptor] {
        [
            ModelDescriptor(id: "cohere-transcribe-2-nano", displayName: "Cohere Transcribe 2 Nano",
                            runtime: .mlx, summary: "Next-gen model, 14 languages, small and fast",
                            approxBytes: Self.bytes("cohere-transcribe-2-nano"), badge: .new, languages: Self.languages,
                            capabilities: Self.capabilities),
            ModelDescriptor(id: "cohere-transcribe-2", displayName: "Cohere Transcribe 2",
                            runtime: .mlx, summary: "Highest accuracy, best on Mac",
                            approxBytes: Self.bytes("cohere-transcribe-2"), badge: nil, languages: Self.languages,
                            capabilities: Self.capabilities),
        ]
    }

    public func installState(of id: String) async -> InstallState {
        guard let spec = ModelCatalog.spec(id) else { return .notInstalled }
        if let live = DownloadBoard.shared.state(id) { return live }
        return ModelCatalog.isInstalled(spec, in: root) ? .installed : .notInstalled
    }

    public func download(_ id: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        let spec = try Self.spec(id)
        try await Downloader.install(spec, into: ModelCatalog.directory(id, in: root), progress: progress)
    }

    public func delete(_ id: String) async throws {
        let dir = ModelCatalog.directory(try Self.spec(id).id, in: root)
        let partial = dir.deletingLastPathComponent().appending(path: "\(id).partial")
        for url in [dir, partial] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        DownloadBoard.shared.set(id, nil)
    }

    public func load(_ id: String) async throws -> any TranscriptionEngine {
        let spec = try Self.spec(id)
        guard ModelCatalog.isInstalled(spec, in: root) else { throw EngineError.notInstalled(id) }
        guard let descriptor = models.first(where: { $0.id == id }) else { throw EngineError.unknownModel(id) }
        let model = try CohereModel(directory: ModelCatalog.directory(id, in: root))
        return CohereEngine(descriptor: descriptor, model: model)
    }

    private static func spec(_ id: String) throws -> ModelSpec {
        guard let spec = ModelCatalog.spec(id) else { throw EngineError.unknownModel(id) }
        return spec
    }

    private static func bytes(_ id: String) -> Int64? { ModelCatalog.spec(id)?.totalBytes }
}

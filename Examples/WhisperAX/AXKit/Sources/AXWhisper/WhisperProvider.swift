import AXEngine
import Foundation
import WhisperKit

// ┌──────────────────────────────────────────────────────────────────┐
// │ WhisperProvider：用 WhisperKit（CoreML）实现 AXEngine 协议。       │
// │                                                                  │
// │   root/                                                          │
// │   └── models/argmaxinc/whisperkit-coreml/<variant>/  ← 模型       │
// │       models/openai/whisper-*/                     ← 分词器       │
// │                                                                  │
// │ 「已安装」= 变体目录里有 .ax-installed 标记。下载流程最后一步才写   │
// │ 标记，所以中途取消 / 失败的半成品永远不会被当成可用模型。           │
// └──────────────────────────────────────────────────────────────────┘

public struct WhisperProvider: ModelProvider {
    /// 下载根目录，默认 ~/Library/Application Support/WhisperAX/Models。
    public let root: URL
    /// 运行时调参（算力、翻译），每次 load / transcribe 时读取最新值。
    let tuning: @Sendable () -> WhisperTuning

    public init(root: URL = WhisperProvider.defaultRoot,
                tuning: @escaping @Sendable () -> WhisperTuning = { WhisperTuning() }) {
        self.root = root
        self.tuning = tuning
    }

    public static var defaultRoot: URL {
        URL.applicationSupportDirectory.appending(path: "WhisperAX/Models", directoryHint: .isDirectory)
    }

    public var models: [ModelDescriptor] { WhisperCatalog.all.map(\.descriptor) }

    // ─── 安装状态 ──────────────────────────────────────────────────

    public func installState(of id: String) async -> InstallState {
        guard let entry = WhisperCatalog.entry(id) else { return .notInstalled }
        return FileManager.default.fileExists(atPath: marker(entry).path) ? .installed : .notInstalled
    }

    public func download(_ id: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        let entry = try WhisperCatalog.require(id)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // 模型占 95%，分词器收尾 5%
        _ = try await WhisperKit.download(variant: entry.variant, downloadBase: root) { p in
            progress(p.fractionCompleted * 0.95)
        }
        try Task.checkCancellation()
        _ = try await ModelUtilities.loadTokenizer(for: entry.tokenizer, tokenizerFolder: root)
        try Data().write(to: marker(entry))
        progress(1)
    }

    public func delete(_ id: String) async throws {
        let entry = try WhisperCatalog.require(id)
        let folder = folder(entry)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    public func load(_ id: String) async throws -> any TranscriptionEngine {
        let entry = try WhisperCatalog.require(id)
        guard await installState(of: id) == .installed else { throw EngineError.notInstalled(id) }
        let config = WhisperKitConfig(
            modelFolder: folder(entry).path,
            tokenizerFolder: root,
            computeOptions: tuning().compute.options,
            verbose: false,
            load: true,
            download: false
        )
        let kit = try await WhisperKit(config)
        return WhisperEngine(descriptor: entry.descriptor, kit: kit, tuning: tuning)
    }

    // ─── 路径 ──────────────────────────────────────────────────────

    func folder(_ entry: WhisperCatalog.Entry) -> URL {
        root.appending(path: "models/argmaxinc/whisperkit-coreml/\(entry.variant)", directoryHint: .isDirectory)
    }

    func marker(_ entry: WhisperCatalog.Entry) -> URL {
        folder(entry).appending(path: ".ax-installed")
    }
}

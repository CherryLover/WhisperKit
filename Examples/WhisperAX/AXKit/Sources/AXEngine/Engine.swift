import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ AXEngine：识别引擎的公共契约                                       │
// │                                                                  │
// │   ModelProvider ──list/download/delete──► ModelDescriptor         │
// │        │                                                         │
// │        └──load(id)──► TranscriptionEngine ──transcribe──► Transcript│
// │                                                                  │
// │ 规则：                                                            │
// │  · 引擎是「无状态函数」：给 16kHz 单声道 Float 采样，返回分段文字。   │
// │  · 实时转写由上层（LiveTranscriber）反复调用 transcribe 实现，       │
// │    引擎本身不需要懂流式。                                          │
// │  · 所有类型 Sendable，可跨 actor 传递。                             │
// └──────────────────────────────────────────────────────────────────┘

/// 所有引擎统一的输入采样率。
public let axSampleRate = 16_000

// ─── 模型描述 ──────────────────────────────────────────────────────

public struct ModelDescriptor: Identifiable, Hashable, Sendable {
    public enum Runtime: String, Sendable { case coreML = "CoreML", mlx = "MLX" }
    public enum Badge: String, Sendable { case recommended, new, fastest }

    /// 稳定 id，持久化用，例如 "whisper-large-v3-turbo"、"cohere-transcribe-2-nano"。
    public let id: String
    public let displayName: String
    public let runtime: Runtime
    /// 一句话卖点，例如 "准确度高，99 种语言"（英文 key，UI 负责本地化）。
    public let summary: String
    /// 下载体积（字节），未知为 nil。
    public let approxBytes: Int64?
    public let badge: Badge?
    /// 支持的语言代码；nil 表示「几乎所有语言」。
    public let languages: [String]?

    public init(id: String, displayName: String, runtime: Runtime, summary: String,
                approxBytes: Int64?, badge: Badge?, languages: [String]?) {
        self.id = id
        self.displayName = displayName
        self.runtime = runtime
        self.summary = summary
        self.approxBytes = approxBytes
        self.badge = badge
        self.languages = languages
    }
}

public enum InstallState: Equatable, Sendable {
    case notInstalled
    case downloading(fraction: Double)
    case installed
    case failed(message: String)
}

// ─── 识别结果 ──────────────────────────────────────────────────────

public struct TranscriptSegment: Codable, Hashable, Sendable {
    public var start: Double   // 秒
    public var end: Double     // 秒
    public var text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

public struct Transcript: Codable, Hashable, Sendable {
    public var segments: [TranscriptSegment]
    /// 检测到 / 使用的语言代码，如 "zh"。
    public var language: String?

    public init(segments: [TranscriptSegment], language: String?) {
        self.segments = segments
        self.language = language
    }

    public var text: String { segments.map(\.text).joined() }
}

public struct TranscribeOptions: Sendable {
    /// nil = 自动检测。
    public var language: String?
    public var timestamps: Bool

    public init(language: String? = nil, timestamps: Bool = true) {
        self.language = language
        self.timestamps = timestamps
    }
}

// ─── 协议 ──────────────────────────────────────────────────────────

/// 一个已加载、可直接推理的模型。
public protocol TranscriptionEngine: AnyObject, Sendable {
    var descriptor: ModelDescriptor { get }

    /// 一次性识别一段音频。
    /// - Parameters:
    ///   - samples: 16kHz 单声道，范围 [-1, 1]。
    ///   - progress: 0...1，长音频时用于进度条；可以不调用。
    ///   - onSegment: 每确定一个分段就回调一次，用于「边转边看」；可以不调用。
    func transcribe(
        _ samples: [Float],
        options: TranscribeOptions,
        progress: (@Sendable (Double) -> Void)?,
        onSegment: (@Sendable (TranscriptSegment) -> Void)?
    ) async throws -> Transcript

    /// 释放显存 / 内存。
    func unload() async
}

/// 一类模型的提供者：负责列出、下载、删除、加载。
public protocol ModelProvider: Sendable {
    var models: [ModelDescriptor] { get }
    func installState(of id: String) async -> InstallState
    func download(_ id: String, progress: @escaping @Sendable (Double) -> Void) async throws
    func delete(_ id: String) async throws
    func load(_ id: String) async throws -> any TranscriptionEngine
}

public enum EngineError: LocalizedError, Sendable {
    case unknownModel(String)
    case notInstalled(String)
    case notImplemented(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .unknownModel(let id): "Unknown model: \(id)"
        case .notInstalled(let id): "Model not installed: \(id)"
        case .notImplemented(let what): "Not implemented: \(what)"
        case .failed(let message): message
        }
    }
}

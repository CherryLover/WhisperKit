import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ AXEngine：识别引擎的公共契约                                       │
// │                                                                  │
// │   ModelProvider ──list/download/delete──► ModelDescriptor         │
// │        │                                                         │
// │        └──load(id)──► TranscriptionEngine ──transcribe──► Transcript│
// │                          └─(可选) StreamingTranscriptionEngine     │
// │                                ──openStream──► TranscriptionStream │
// │                                                                  │
// │ 规则：                                                            │
// │  · 引擎是「无状态函数」：给 16kHz 单声道 Float 采样，返回分段文字。   │
// │  · 实时转写默认由上层（LiveTranscriber）反复调用 transcribe 实现；   │
// │    原生流式的引擎（云端）另外实现 StreamingTranscriptionEngine。     │
// │  · 所有类型 Sendable，可跨 actor 传递。                             │
// │                                                                  │
// │ 本文件：识别结果 + 选项 + 协议。模型描述见 Model.swift，            │
// │ 流式见 Streaming.swift，云端错误 / 密钥 / 价格见 Cloud.swift，     │
// │ 用量见 Usage.swift。                                              │
// └──────────────────────────────────────────────────────────────────┘

/// 所有引擎统一的输入采样率。
public let axSampleRate = 16_000

// ─── 识别结果 ──────────────────────────────────────────────────────

public struct TranscriptSegment: Codable, Hashable, Sendable {
    public var start: Double   // 秒
    public var end: Double     // 秒
    public var text: String
    /// 说话人标签（如 "spk:0"）；引擎不区分说话人时为 nil。
    public var speaker: String?

    public init(start: Double, end: Double, text: String, speaker: String? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.speaker = speaker
    }
}

/// 识别结果的附注：引擎按选项本该做、但这次没做的事，UI 据此提示。
public enum TranscriptNote: String, Codable, Hashable, Sendable {
    /// 音频超过引擎的说话人区分上限，已跳过区分。
    case diarizationSkipped
    /// 没有逐词时间，分段时间按字数均分估算。
    case timesEstimated
}

public struct Transcript: Codable, Hashable, Sendable {
    public var segments: [TranscriptSegment]
    /// 检测到 / 使用的语言代码，如 "zh"。
    public var language: String?
    public var notes: [TranscriptNote]

    public init(segments: [TranscriptSegment], language: String?, notes: [TranscriptNote] = []) {
        self.segments = segments
        self.language = language
        self.notes = notes
    }

    public var text: String { segments.map(\.text).joined() }
}

public struct TranscribeOptions: Sendable {
    /// 逐字（保留语气词，可带词级时间与说话人） / 智能整理（去语气词、补标点，无时间戳）。
    public enum Mode: String, Codable, Sendable { case verbatim, smart }

    /// nil = 自动检测。
    public var language: String?
    public var timestamps: Bool
    public var mode: Mode
    /// 区分说话人；引擎不支持或超出上限时忽略（并在 Transcript.notes 里注明）。
    public var diarize: Bool
    /// 自定义词汇（专有名词偏置）；本地引擎忽略。
    public var vocabulary: [String]
    /// 这次调用的用量归属（只有计费引擎关心）。
    public var usage: UsageContext

    public init(language: String? = nil, timestamps: Bool = true, mode: Mode = .verbatim, diarize: Bool = false,
                vocabulary: [String] = [], usage: UsageContext = UsageContext()) {
        self.language = language
        self.timestamps = timestamps
        self.mode = mode
        self.diarize = diarize
        self.vocabulary = vocabulary
        self.usage = usage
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

/// 一类模型的提供者：负责列出、下载（云端 = 验证 Key）、删除（云端 = 移除 Key）、加载。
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

import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ 模型描述：是什么（ModelDescriptor）· 能做什么（Capabilities）·      │
// │ 现在能不能用（InstallState）                                        │
// │                                                                  │
// │ UI 只看这三样渲染卡片与能力标签，不认识任何具体引擎：               │
// │   本地模型 ── notInstalled → downloading → installed / failed       │
// │   云端模型 ── needsSetup(没 Key) → verifying → installed /          │
// │               unavailable(CloudError)                            │
// └──────────────────────────────────────────────────────────────────┘

public struct ModelDescriptor: Identifiable, Hashable, Sendable {
    public enum Runtime: String, Sendable { case coreML = "CoreML", mlx = "MLX", cloud = "Cloud" }
    public enum Badge: String, Sendable { case recommended, new, fastest }

    /// 稳定 id，持久化用，例如 "whisper-large-v3-turbo"、"cohere-transcribe-2-nano"、"gemini-transcribe-1"。
    public let id: String
    public let displayName: String
    public let runtime: Runtime
    /// 一句话卖点，例如 "准确度高，99 种语言"（英文 key，UI 负责本地化）。
    public let summary: String
    /// 下载体积（字节），未知或云端为 nil。
    public let approxBytes: Int64?
    public let badge: Badge?
    /// 支持的语言代码；nil 表示「几乎所有语言」。
    public let languages: [String]?
    public let capabilities: Capabilities

    public init(id: String, displayName: String, runtime: Runtime, summary: String,
                approxBytes: Int64?, badge: Badge?, languages: [String]?,
                capabilities: Capabilities = Capabilities()) {
        self.id = id
        self.displayName = displayName
        self.runtime = runtime
        self.summary = summary
        self.approxBytes = approxBytes
        self.badge = badge
        self.languages = languages
        self.capabilities = capabilities
    }

    /// 需要 Key 而不是下载的模型。
    public var isCloud: Bool { capabilities.keyAccount != nil }
}

// ─── 能力 ──────────────────────────────────────────────────────────

/// 一个模型能做什么；UI 统一据此画能力标签（实时 / 时间戳 / 说话人 / 离线 / 上传 / 计费）。
public struct Capabilities: Hashable, Sendable {
    /// 时间戳粒度：none 无 · coarse 粗粒度块（≈35 s）· segment 句段 · word 词级。
    public enum Timestamps: String, Sendable { case none, coarse, segment, word }
    /// 实时出字的方式：windowed = 上层反复识别窗口；native = 引擎原生流式（StreamingTranscriptionEngine）。
    public enum LiveMode: String, Sendable { case windowed, native }

    public var timestamps: Timestamps
    /// 实时出字阶段是否带时间戳（原生流式通常没有，停止后整理才补上）。
    public var liveTimestamps: Bool
    /// 最多区分几位说话人；0 = 不支持。
    public var maxSpeakers: Int
    /// 说话人区分的音频时长上限（秒）；nil = 无上限。
    public var diarizationLimit: Double?
    public var liveMode: LiveMode
    /// 断网可用。
    public var offline: Bool
    /// 音频会离开本机。
    public var uploadsAudio: Bool
    /// 需要的 API Key 在 SecretStore 里的账户名；nil = 不需要 Key（本地模型）。
    public var keyAccount: String?
    /// 计费单价；nil = 免费（本地）。
    public var pricing: Pricing?
    /// 云端：实时 / 整段各由哪个 API 模型负责（模型卡片的角色说明、用量明细的显示名）；nil = 一个模型全包。
    public var roles: Roles?

    public init(timestamps: Timestamps = .segment, liveTimestamps: Bool = true, maxSpeakers: Int = 0,
                diarizationLimit: Double? = nil, liveMode: LiveMode = .windowed, offline: Bool = true,
                uploadsAudio: Bool = false, keyAccount: String? = nil, pricing: Pricing? = nil, roles: Roles? = nil) {
        self.timestamps = timestamps
        self.liveTimestamps = liveTimestamps
        self.maxSpeakers = maxSpeakers
        self.diarizationLimit = diarizationLimit
        self.liveMode = liveMode
        self.offline = offline
        self.uploadsAudio = uploadsAudio
        self.keyAccount = keyAccount
        self.pricing = pricing
        self.roles = roles
    }

    /// 两个角色：录音时实时出字 · 整理全文与导入文件。id = UsageEvent.model，name = 界面显示名。
    public struct Roles: Hashable, Sendable {
        public var liveID: String
        public var liveName: String
        public var batchID: String
        public var batchName: String
        /// 实时单个连接的时长（秒）：到点自动续接、不中断录音；nil = 不需要续接。
        public var liveSession: Double?

        public init(liveID: String, liveName: String, batchID: String, batchName: String, liveSession: Double? = nil) {
            self.liveID = liveID
            self.liveName = liveName
            self.batchID = batchID
            self.batchName = batchName
            self.liveSession = liveSession
        }

        /// API 模型 id → 显示名；不认识的原样返回。
        public func name(of model: String) -> String {
            [liveID: liveName, batchID: batchName][model] ?? model
        }
    }
}

// ─── 状态 ──────────────────────────────────────────────────────────

public enum InstallState: Equatable, Sendable {
    case notInstalled
    case downloading(fraction: Double)
    /// 可用：本地 = 文件齐全；云端 = 有 Key 且没有已知的硬性错误。
    case installed
    case failed(message: String)
    /// 云端：还没有 Key。
    case needsSetup
    /// 云端：正在验证 Key。
    case verifying
    /// 云端：Key / 账户 / 地区有硬性问题，修好前不可用（但仍保持选中，不自动换模型）。
    case unavailable(CloudError)

    /// 下载中 / 验证中。
    public var isBusy: Bool {
        switch self {
        case .downloading, .verifying: true
        default: false
        }
    }

    /// 选中后保持选中的状态：可用，或云端暂时不可用（让用户在错误卡片里自己决定下一步）。
    public var keepsSelection: Bool {
        switch self {
        case .installed, .verifying, .unavailable: true
        default: false
        }
    }
}

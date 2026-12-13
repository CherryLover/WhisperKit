import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ 云端引擎的公共部件（与具体云厂商无关）                              │
// │                                                                  │
// │   SecretStore ── Key 存取（UI 层用 Keychain 实现，引擎只读）          │
// │   CloudError  ── 用户能理解、能据此行动的失败原因（UI 负责翻译）       │
// │   Pricing     ── 每百万 token 单价 → 每次请求的预估费用               │
// └──────────────────────────────────────────────────────────────────┘

// ─── 密钥 ──────────────────────────────────────────────────────────

/// Key 的存取；account 取自 Capabilities.keyAccount。实现必须线程安全。
public protocol SecretStore: Sendable {
    func secret(_ account: String) -> String?
    /// nil = 删除。
    func setSecret(_ value: String?, for account: String) throws
}

/// 内存实现：测试与预览用。
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var values: [String: String]
    private let lock = NSLock()

    public init(_ values: [String: String] = [:]) { self.values = values }

    public func secret(_ account: String) -> String? { lock.withLock { values[account] } }
    public func setSecret(_ value: String?, for account: String) throws { lock.withLock { values[account] = value } }
}

// ─── 错误 ──────────────────────────────────────────────────────────

/// 云端请求失败的原因。errorDescription 是英文契约文案；UI 按 case 自己本地化。
public enum CloudError: LocalizedError, Hashable, Sendable {
    case missingKey
    case invalidKey
    /// 请求来自不开放的地区（FAILED_PRECONDITION · User location is not supported）。
    case regionUnavailable
    /// 预付额度用完 / 未开通计费（402 payment_required）。
    case paymentRequired
    /// 项目里没启用这个 API（SERVICE_DISABLED）。
    case serviceDisabled
    case permissionDenied
    case modelUnavailable
    /// 429；retryAfter = 服务端建议的等待秒数。
    case rateLimited(retryAfter: Double?)
    case network
    case timeout
    /// 音频超过单次请求上限。
    case audioTooLong
    /// 连接被服务端中断（WebSocket 关闭）。
    case disconnected(code: Int)
    case server(status: Int)
    /// 其它 4xx：原样带回状态码与服务端错误码。
    case rejected(status: Int, code: String)
    case badResponse

    /// 稳定的机器可读代码（写进用量明细）。
    public var code: String {
        switch self {
        case .missingKey: "MISSING_KEY"
        case .invalidKey: "API_KEY_INVALID"
        case .regionUnavailable: "LOCATION_UNSUPPORTED"
        case .paymentRequired: "PAYMENT_REQUIRED"
        case .serviceDisabled: "SERVICE_DISABLED"
        case .permissionDenied: "PERMISSION_DENIED"
        case .modelUnavailable: "MODEL_NOT_FOUND"
        case .rateLimited: "RESOURCE_EXHAUSTED"
        case .network: "NETWORK"
        case .timeout: "TIMEOUT"
        case .audioTooLong: "AUDIO_TOO_LONG"
        case .disconnected(let code): "WS_\(code)"
        case .server(let status): "HTTP_\(status)"
        case .rejected(let status, let code): "\(status) \(code)"
        case .badResponse: "BAD_RESPONSE"
        }
    }

    /// 值得自动重试（有限次退避）：限流与服务端 5xx。
    public var isRetryable: Bool {
        switch self {
        case .rateLimited, .server: true
        default: false
        }
    }

    /// Key / 账户层面的硬性问题：修好之前这个模型都不可用。
    public var isAccountProblem: Bool {
        switch self {
        case .missingKey, .invalidKey, .regionUnavailable, .paymentRequired, .serviceDisabled, .permissionDenied: true
        default: false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .missingKey: "No API key configured"
        case .invalidKey: "The API key was rejected"
        case .regionUnavailable: "The service isn't available in your region"
        case .paymentRequired: "Billing credits are depleted"
        case .serviceDisabled: "The API isn't enabled for this key's project"
        case .permissionDenied: "Permission denied"
        case .modelUnavailable: "The model isn't available for this key"
        case .rateLimited: "Rate limited — try again later"
        case .network: "Network unavailable"
        case .timeout: "The request timed out"
        case .audioTooLong: "The audio is too long for one request"
        case .disconnected(let code): "Connection closed (\(code))"
        case .server(let status): "Server error (\(status))"
        case .rejected(let status, let code): "Request rejected (\(status) \(code))"
        case .badResponse: "Unexpected response from the server"
        }
    }
}

// ─── 价格 ──────────────────────────────────────────────────────────

/// 一种请求的 token 单价（USD / 每百万 token）。
public struct TokenRate: Hashable, Sendable {
    public var inputPerMillion: Double
    public var outputPerMillion: Double

    /// 官方估算口径：音频输入 25 token/秒，文字输出约 175 token/分钟。
    public static let audioTokensPerSecond = 25.0
    public static let outputTokensPerMinute = 175.0

    public init(inputPerMillion: Double, outputPerMillion: Double) {
        self.inputPerMillion = inputPerMillion
        self.outputPerMillion = outputPerMillion
    }

    public func cost(input: Int, output: Int) -> Double {
        (Double(input) * inputPerMillion + Double(output) * outputPerMillion) / 1_000_000
    }

    /// 没有服务端用量时，按时长估算 token。
    public static func estimatedTokens(seconds: Double) -> (input: Int, output: Int) {
        (Int((seconds * audioTokensPerSecond).rounded()), Int((seconds / 60 * outputTokensPerMinute).rounded()))
    }

    /// 每小时音频的预估费用（UI 展示「约 $0.19/小时」）。
    public var perHour: Double {
        let t = Self.estimatedTokens(seconds: 3600)
        return cost(input: t.input, output: t.output)
    }
}

/// 一个云端模型的计费：整段识别一种单价，原生实时另一种。
public struct Pricing: Hashable, Sendable {
    public var batch: TokenRate
    public var live: TokenRate?
    /// 单价取自官方价格页的日期（YYYY-MM-DD）与地址。
    public var asOf: String
    public var source: URL

    public init(batch: TokenRate, live: TokenRate?, asOf: String, source: URL) {
        self.batch = batch
        self.live = live
        self.asOf = asOf
        self.source = source
    }
}

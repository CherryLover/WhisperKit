import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ 用量：计费引擎每发一次请求（成功或失败）产出一条 UsageEvent           │
// │                                                                  │
// │   TranscribeOptions.usage (来源 + 记录 id) ─► 引擎 ─► UsageEvent    │
// │                                              └─► onUsage 回调 ─► 上层落盘 │
// │                                                                  │
// │ 引擎不落盘、不汇总；token 优先取服务端返回，没有就按时长估算并标注。   │
// └──────────────────────────────────────────────────────────────────┘

/// 用量的来源。
public enum UsageSource: String, Codable, Hashable, Sendable { case recording, file, test }

/// 一次识别调用的归属：哪个来源、哪条记录（可选）。
public struct UsageContext: Hashable, Sendable {
    public var source: UsageSource
    public var recordID: UUID?

    public init(source: UsageSource = .recording, recordID: UUID? = nil) {
        self.source = source
        self.recordID = recordID
    }
}

/// 用量回调；可能在任意线程被调用。
public typealias UsageHandler = @Sendable (UsageEvent) -> Void

public struct UsageEvent: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case batch, live }
    public enum Status: String, Codable, Sendable { case success, failed }

    public var id: UUID
    public var at: Date
    /// 实际计费的模型（API 模型名），如 "gemini-transcribe-1" / "gemini-transcribe-live-1"。
    public var model: String
    public var kind: Kind
    public var source: UsageSource
    public var recordID: UUID?
    public var audioSeconds: Double
    public var requests: Int
    public var inputTokens: Int
    public var outputTokens: Int
    /// token 是按时长估算的（服务端没返回用量）。
    public var estimated: Bool
    public var costUSD: Double
    public var status: Status
    public var billed: Bool
    public var errorCode: String?
    /// 请求耗时（秒）。
    public var latency: Double?

    public init(id: UUID = UUID(), at: Date = Date(), model: String, kind: Kind, source: UsageSource,
                recordID: UUID?, audioSeconds: Double, requests: Int = 1, inputTokens: Int, outputTokens: Int,
                estimated: Bool, costUSD: Double, status: Status, billed: Bool, errorCode: String? = nil,
                latency: Double? = nil) {
        self.id = id
        self.at = at
        self.model = model
        self.kind = kind
        self.source = source
        self.recordID = recordID
        self.audioSeconds = audioSeconds
        self.requests = requests
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.estimated = estimated
        self.costUSD = costUSD
        self.status = status
        self.billed = billed
        self.errorCode = errorCode
        self.latency = latency
    }

    /// 由一次请求的结果算出一条用量：tokens 为 nil 时按时长估算；不计费时费用为 0。
    public static func make(model: String, kind: Kind, context: UsageContext, seconds: Double, rate: TokenRate,
                            tokens: (input: Int, output: Int)?, error: CloudError?, billed: Bool,
                            latency: Double?) -> UsageEvent {
        let used = tokens ?? TokenRate.estimatedTokens(seconds: seconds)
        return UsageEvent(model: model, kind: kind, source: context.source, recordID: context.recordID,
                          audioSeconds: seconds, inputTokens: billed ? used.input : 0,
                          outputTokens: billed ? used.output : 0, estimated: tokens == nil,
                          costUSD: billed ? rate.cost(input: used.input, output: used.output) : 0,
                          status: error == nil ? .success : .failed, billed: billed,
                          errorCode: error?.code, latency: latency)
    }
}

import AXEngine
import CryptoKit
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ GeminiProvider：Google Gemini 云端识别，用用户自己的 API Key          │
// │                                                                  │
// │   installState ── 没 Key → needsSetup                              │
// │                   这个 Key 有已知的账户问题 → unavailable(原因)       │
// │                   否则 → installed（网络问题不改变状态，不会被换掉）   │
// │   download     ── 验证 Key（GET 两个模型，免费）：通过即 installed     │
// │   delete       ── 移除 Key                                         │
// │   load         ── GeminiEngine（整段 + 原生流式）                     │
// │                                                                  │
// │ 账户问题记在 GeminiStatus（按 Key 指纹）：验证与每次真实请求都会更新，  │
// │ 换了 Key 自然清零。用量经 onUsage 交给上层，这里不落盘。              │
// └──────────────────────────────────────────────────────────────────┘

public struct GeminiProvider: ModelProvider {
    let keys: any SecretStore
    let endpoint: @Sendable () -> URL
    let onUsage: UsageHandler
    let transport: GeminiTransport
    let sockets: LiveSocketFactory
    let status: GeminiStatus

    /// - Parameters:
    ///   - keys: Key 存取（UI 层用 Keychain 实现）。
    ///   - endpoint: 服务根地址，每次请求现读；自定义中转时替换 generativelanguage.googleapis.com。
    ///   - onUsage: 每次请求一条用量（任意线程）。
    public init(keys: any SecretStore, endpoint: @escaping @Sendable () -> URL = { GeminiCatalog.defaultEndpoint },
                onUsage: @escaping UsageHandler = { _ in }, transport: @escaping GeminiTransport = GeminiTransports.urlSession,
                sockets: @escaping LiveSocketFactory = URLSessionLiveSocket.make, status: GeminiStatus = .shared) {
        self.keys = keys
        self.endpoint = endpoint
        self.onUsage = onUsage
        self.transport = transport
        self.sockets = sockets
        self.status = status
    }

    public var models: [ModelDescriptor] { [GeminiCatalog.descriptor] }

    public func installState(of id: String) async -> InstallState {
        guard id == GeminiCatalog.modelID else { return .notInstalled }
        guard let key else { return .needsSetup }
        return status.problem(key).map(InstallState.unavailable) ?? .installed
    }

    /// 云端的「下载」= 验证 Key；失败抛 CloudError（ModelRegistry 据此显示 unavailable）。
    public func download(_ id: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        try Self.require(id)
        if let problem = await validate() { throw problem }
        progress(1)
    }

    /// 云端的「删除」= 移除 Key。
    public func delete(_ id: String) async throws {
        try Self.require(id)
        try keys.setSecret(nil, for: GeminiCatalog.keyAccount)
    }

    public func load(_ id: String) async throws -> any TranscriptionEngine {
        try Self.require(id)
        guard let key else { throw CloudError.missingKey }
        if let problem = status.problem(key) { throw problem }
        return GeminiEngine(http: http(key), sockets: sockets, onUsage: onUsage,
                            onOutcome: { [status] in status.record($0, for: key) })
    }

    // ─── 验证 ──────────────────────────────────────────────────────

    /// 查两个模型是否对这个 Key 可用（GET，不计费）。nil = 通过。
    /// 注意：额度用尽（402）只有真实识别请求才会暴露，验证查不出来。
    public func validate() async -> CloudError? {
        guard let key else { return .missingKey }
        let http = http(key)
        var problem: CloudError?
        do {
            for model in [GeminiCatalog.batchModel, GeminiCatalog.liveModel] {
                _ = try await http.json("v1beta/models/\(model)", timeout: 20)
            }
        } catch {
            problem = error as? CloudError ?? .network
        }
        status.record(problem, for: key)
        return problem
    }

    // ─── 内部 ──────────────────────────────────────────────────────

    private var key: String? {
        let value = keys.secret(GeminiCatalog.keyAccount)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }

    private func http(_ key: String) -> GeminiHTTP {
        GeminiHTTP(base: endpoint(), key: key, transport: transport)
    }

    private static func require(_ id: String) throws {
        guard id == GeminiCatalog.modelID else { throw EngineError.unknownModel(id) }
    }
}

// ─── 账户状态 ──────────────────────────────────────────────────────

/// 按 Key 指纹记住最近一次「账户层面」的问题；内存里，不落盘（重启后重新验证）。
public final class GeminiStatus: @unchecked Sendable {
    public static let shared = GeminiStatus()

    private var problems: [String: CloudError] = [:]
    private let lock = NSLock()

    public init() {}

    func problem(_ key: String) -> CloudError? {
        lock.withLock { problems[Self.fingerprint(key)] }
    }

    /// 成功 → 清除；账户问题 → 记下；网络 / 限流等临时问题 → 不变。
    func record(_ outcome: CloudError?, for key: String) {
        let id = Self.fingerprint(key)
        lock.withLock {
            if let outcome, outcome.isAccountProblem { problems[id] = outcome }
            if outcome == nil { problems[id] = nil }
        }
    }

    static func fingerprint(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

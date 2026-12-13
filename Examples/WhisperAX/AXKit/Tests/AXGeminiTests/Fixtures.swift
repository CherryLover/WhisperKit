@testable import AXGemini
import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ 测试夹具：响应体 + 假传输 + 假 WebSocket                            │
// │                                                                  │
// │ 成功响应：结构取自官方转写指南的示例（2026-12-13）；真实账户额度耗尽，  │
// │ 未能抓到真实成功响应——见 AXGemini/CLAUDE.md「待验证」。               │
// │ 错误体：2026-12-13 在 Studio 上真实抓取（不含 Key）。                 │
// └──────────────────────────────────────────────────────────────────┘

enum Fixtures {
    /// 中文、带词级时间与 UTF-8 字节偏移（每个汉字 3 字节）：
    /// 你好(0..<6) ，世界(9..<15) 。今天(18..<24) 天气(24..<30) 很好(30..<36) 。
    static let chineseWords = """
    {"id":"interactions/abc","status":"completed","steps":[{"id":"s1","type":"model_output","content":[
      {"type":"text","text":"你好，世界。今天天气很好。","annotations":[
        {"type":"word_info","text":"你好","speaker":"spk:0","language_code":"cmn-Hans-CN","start_offset":"0.100s","end_offset":"0.400s","start_index":0,"end_index":6},
        {"type":"word_info","text":"世界","speaker":"spk:0","language_code":"cmn-Hans-CN","start_offset":"0.500s","end_offset":"0.900s","start_index":9,"end_index":15},
        {"type":"word_info","text":"今天","speaker":"spk:1","language_code":"cmn-Hans-CN","start_offset":"1.200s","end_offset":"1.500s","start_index":18,"end_index":24},
        {"type":"word_info","text":"天气","speaker":"spk:1","language_code":"cmn-Hans-CN","start_offset":"1.500s","end_offset":"1.800s","start_index":24,"end_index":30},
        {"type":"word_info","text":"很好","speaker":"spk:1","language_code":"cmn-Hans-CN","start_offset":"1.800s","end_offset":"2.200s","start_index":30,"end_index":36}
      ]}]}],
     "usage":{"total_input_tokens":55,"total_output_tokens":12,"total_tokens":67}}
    """

    /// 官方示例原样：英文、无字节偏移（按文字定位）。
    static let docSample = """
    {"id":"interactions/abc123xyz","status":"completed","steps":[{"id":"step_001","type":"model_output","content":[
      {"type":"text","text":"Hello world","annotations":[
        {"type":"word_info","text":"Hello","speaker":"spk:0","language_code":"en","start_offset":"0.100s","end_offset":"0.400s"},
        {"type":"word_info","text":"world","speaker":"spk:0","language_code":"en","start_offset":"0.500s","end_offset":"0.800s"}]}]}]}
    """

    /// 智能整理：只有文字。
    static let smart = """
    {"id":"interactions/s","status":"completed","steps":[{"type":"model_output","content":[{"type":"text","text":"第一句。第二句话更长一些。"}]}]}
    """

    // ─── 真实错误体（Studio 2026-12-13） ───────────────────────────
    static let paymentRequired = #"{"error":{"message":"Your prepayment credits are depleted. Please go to AI Studio at https://ai.studio/projects to manage your project and billing. Learn more at https://ai.google.dev/gemini-api/docs/billing#prepay. ","code":"payment_required"}}"#
    static let invalidKey = #"[{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT","details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"API_KEY_INVALID","domain":"googleapis.com","metadata":{"service":"generativelanguage.googleapis.com"}}]}}]"#
    static let modelNotFound = #"{"error":{"message":"Model 'gemini-transcribe-nope' not found. Did you mean 'gemini-transcribe-1'?","code":"not_found"}}"#
    /// 官方文档描述的地区限制（未实测）。
    static let region = #"{"error":{"code":400,"message":"User location is not supported for the API use.","status":"FAILED_PRECONDITION"}}"#
    static let rateLimited = #"{"error":{"code":429,"message":"Resource has been exhausted","status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"40s"}]}}"#

    static func object(_ json: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
    }
}

// ─── 假传输 ────────────────────────────────────────────────────────

/// 按顺序回放 (状态码, 响应体)；记下每个请求。
final class FakeTransport: @unchecked Sendable {
    private var replies: [(Int, String)]
    private(set) var requests: [URLRequest] = []
    private let lock = NSLock()

    init(_ replies: [(Int, String)]) { self.replies = replies }

    var transport: GeminiTransport {
        { request in
            let (status, body) = self.lock.withLock { () -> (Int, String) in
                self.requests.append(request)
                return self.replies.isEmpty ? (500, "{}") : self.replies.removeFirst()
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: [:])!
            return (Data(body.utf8), response)
        }
    }

    func body(_ index: Int) -> [String: Any] {
        lock.withLock { (try? JSONSerialization.jsonObject(with: requests[index].httpBody ?? Data())) as? [String: Any] ?? [:] }
    }
}

/// 收集用量事件。
final class UsageBox: @unchecked Sendable {
    private var items: [UsageEvent] = []
    private let lock = NSLock()
    var events: [UsageEvent] { lock.withLock { items } }
    var handler: UsageHandler { { e in self.lock.withLock { self.items.append(e) } } }
}

// ─── 假 WebSocket ──────────────────────────────────────────────────

/// 脚本化的 Live 服务端：收到 setup → setupComplete（或按 closeOnSetup 关闭）；
/// 每收到 audioEvery 帧音频 → 一条 interim；收到 audioStreamEnd → final + usage + turnComplete。
final class FakeSocket: LiveSocket, @unchecked Sendable {
    let index: Int
    var closeOnSetup: CloudError?
    var finalText: String
    private(set) var sent: [[String: Any]] = []
    private var inbox: [String] = []
    private var waiter: CheckedContinuation<String, Error>?
    private var closed = false
    private var failure: CloudError?
    private let lock = NSLock()

    init(index: Int, finalText: String, closeOnSetup: CloudError? = nil) {
        self.index = index
        self.finalText = finalText
        self.closeOnSetup = closeOnSetup
    }

    var audioFrames: Int { lock.withLock { sent.filter { ($0["realtimeInput"] as? [String: Any])?["audio"] != nil }.count } }

    func send(_ text: String) async throws {
        let message = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
        let input = message["realtimeInput"] as? [String: Any]
        lock.withLock { sent.append(message) }
        if message["setup"] != nil {
            if let error = closeOnSetup { fail(error) } else { push(#"{"setupComplete":{}}"#) }
        } else if input?["audio"] != nil, audioFrames % 5 == 0 {
            push(#"{"serverContent":{"interimInputTranscription":{"text":"partial \#(index)"}}}"#)
        } else if input?["audioStreamEnd"] != nil {
            push(#"{"serverContent":{"inputTranscription":{"text":"\#(finalText)"}}}"#)
            push(#"{"usageMetadata":{"promptTokenCount":100,"responseTokenCount":7,"totalTokenCount":107}}"#)
            push(#"{"serverContent":{"turnComplete":true}}"#)
        }
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                if !inbox.isEmpty { continuation.resume(returning: inbox.removeFirst()) }
                else if closed { continuation.resume(throwing: failure ?? CloudError.disconnected(code: 1000)) }
                else { waiter = continuation }
            }
        }
    }

    func close() {
        lock.withLock {
            closed = true
            waiter?.resume(throwing: CloudError.disconnected(code: 1000))
            waiter = nil
        }
    }

    func push(_ text: String) {
        lock.withLock {
            if let waiter { self.waiter = nil; waiter.resume(returning: text) } else { inbox.append(text) }
        }
    }

    private func fail(_ error: CloudError) {
        lock.withLock {
            closed = true
            failure = error
            waiter?.resume(throwing: error)
            waiter = nil
        }
    }
}

/// 每次连接新建一个 FakeSocket，记下来供断言。
final class FakeSockets: @unchecked Sendable {
    private(set) var made: [FakeSocket] = []
    var closeOnSetup: CloudError?
    private let lock = NSLock()

    var factory: LiveSocketFactory {
        { _ in
            self.lock.withLock {
                let socket = FakeSocket(index: self.made.count, finalText: "final \(self.made.count)",
                                        closeOnSetup: self.closeOnSetup)
                self.made.append(socket)
                return socket
            }
        }
    }
}

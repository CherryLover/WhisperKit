import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ GeminiLiveSession：Live 1 原生流式 + 到点自动续接                     │
// │                                                                  │
// │   feed(Float) ─► input(有序) ─► run ─► PCM16 100 ms 一帧 ─► 当前连接  │
// │                                   │                              │
// │                                   └─ RotationPolicy：单连接 ≈ 10 分钟上限 │
// │                                      9:00 后遇到安静处（或 9:45 强制）│
// │                                      或收到 goAway → 先连好新连接，   │
// │                                      新音频改发新连接；旧连接发        │
// │                                      audioStreamEnd、等完最后定稿再关  │
// │                                                                  │
// │   每个连接 = 一次请求 = 一条 UsageEvent（关闭或失败时上报一次）。       │
// │   setupComplete 之前失败不计费；之后按已发送音频计费（有 usageMetadata  │
// │   就用它，没有按 25 token/秒估算）。                                 │
// │                                                                  │
// │ 服务端消息（camelCase）：setupComplete · serverContent.               │
// │   interimInputTranscription.text（灰字，整体替换）·                   │
// │   inputTranscription.text（定稿，追加）· turnComplete ·               │
// │   usageMetadata{promptTokenCount,responseTokenCount} · goAway        │
// └──────────────────────────────────────────────────────────────────┘

/// 什么时候换连接：软上限之后挑安静的一块切（不劈字），硬上限必须切。
struct RotationPolicy: Sendable {
    var soft = 540.0
    var hard = 585.0
    var quiet: Float = 0.01

    func shouldRotate(elapsed: Double, rms: Float) -> Bool {
        elapsed >= hard || (elapsed >= soft && rms < quiet)
    }
}

final class GeminiLiveSession: TranscriptionStream, @unchecked Sendable {
    /// 16 kHz × 16 bit × 100 ms。
    static let frameBytes = 3200

    let events: AsyncStream<StreamEvent>
    private let out: AsyncStream<StreamEvent>.Continuation
    private let input: AsyncStream<[Float]>
    private let sink: AsyncStream<[Float]>.Continuation
    private let setup: String
    private let request: URLRequest
    private let sockets: LiveSocketFactory
    private let context: UsageContext
    private let onUsage: UsageHandler
    private let onOutcome: @Sendable (CloudError?) -> Void
    var policy = RotationPolicy()
    var setupTimeout = 10.0
    var drainTimeout = 6.0

    private let lock = NSLock()
    private var failure: CloudError?
    private var pump: Task<Void, Never>?

    init(setup: [String: Any], request: URLRequest, sockets: @escaping LiveSocketFactory, context: UsageContext,
         onUsage: @escaping UsageHandler, onOutcome: @escaping @Sendable (CloudError?) -> Void) {
        (events, out) = AsyncStream.makeStream(of: StreamEvent.self)
        (input, sink) = AsyncStream.makeStream(of: [Float].self)
        self.setup = String(decoding: (try? JSONSerialization.data(withJSONObject: setup)) ?? Data(), as: UTF8.self)
        self.request = request
        self.sockets = sockets
        self.context = context
        self.onUsage = onUsage
        self.onOutcome = onOutcome
    }

    /// 连上第一个连接（失败直接抛给调用方），然后开始转发音频。
    func start() async throws {
        let first = try await connect(0)
        pump = Task { await self.run(first) }
    }

    func feed(_ samples: [Float]) { sink.yield(samples) }

    func finish() async {
        sink.finish()
        await pump?.value
    }

    var failed: CloudError? { lock.withLock { failure } }

    // ─── 主循环 ────────────────────────────────────────────────────

    private func run(_ first: LiveConnection) async {
        var current = first
        var draining: [Task<Void, Never>] = []
        var pending = Data()
        for await chunk in input where failed == nil {
            pending.append(PCM.int16(chunk))
            do {
                pending = try await send(pending, to: current)
                if await rotationDue(current, chunk) {
                    let next = try await connect(await current.index + 1)
                    let old = current
                    draining.append(Task { await old.end(timeout: self.drainTimeout) })
                    current = next
                }
            } catch {
                fail(error)
                await current.abort(error)
            }
        }
        if failed == nil {
            if !pending.isEmpty { _ = try? await current.sendAudio(pending) }
            await current.end(timeout: drainTimeout)
        }
        for task in draining { await task.value }
        out.finish()
    }

    /// 发出整帧，返回不足一帧的余数。
    private func send(_ pending: Data, to connection: LiveConnection) async throws -> Data {
        var rest = pending
        while rest.count >= Self.frameBytes {
            try await connection.sendAudio(rest.prefix(Self.frameBytes))
            rest = Data(rest.dropFirst(Self.frameBytes))
        }
        return rest
    }

    private func rotationDue(_ connection: LiveConnection, _ chunk: [Float]) async -> Bool {
        let elapsed = await connection.sentSeconds
        return await connection.goAway || policy.shouldRotate(elapsed: elapsed, rms: PCM.rms(chunk))
    }

    private func connect(_ index: Int) async throws -> LiveConnection {
        let connection = LiveConnection(index: index, socket: sockets(request), emit: { [out] in out.yield($0) },
                                        onFailure: { [weak self] in self?.fail($0) },
                                        report: { [weak self] in self?.report($0) })
        do {
            try await connection.open(setup, timeout: setupTimeout)
        } catch {
            await connection.abort(error)
            throw error
        }
        out.yield(.session(index: index))
        return connection
    }

    private func fail(_ error: Error) {
        let cloud = error as? CloudError ?? .network
        let first = lock.withLock { () -> Bool in
            guard failure == nil else { return false }
            failure = cloud
            return true
        }
        if first { out.yield(.failed(cloud)) }
    }

    /// 一个连接结束：一条用量。
    private func report(_ summary: LiveConnection.Summary) {
        onOutcome(summary.error)
        onUsage(UsageEvent.make(model: GeminiCatalog.liveModel, kind: .live, context: context, seconds: summary.seconds,
                                rate: GeminiCatalog.pricing.live!, tokens: summary.tokens, error: summary.error,
                                billed: summary.billed, latency: summary.duration))
    }
}

// ─── 单个连接 ──────────────────────────────────────────────────────

actor LiveConnection {
    struct Summary: Sendable {
        var seconds: Double
        var tokens: (input: Int, output: Int)?
        var error: CloudError?
        var billed: Bool
        var duration: Double
    }

    let index: Int
    private let socket: any LiveSocket
    private let emit: @Sendable (StreamEvent) -> Void
    private let onFailure: @Sendable (Error) -> Void
    private let report: @Sendable (Summary) -> Void
    private let opened = Date()

    private(set) var sentBytes = 0
    private(set) var goAway = false
    private var ready = false
    private var closing = false
    private var turnDone = false
    private var lastMessage = Date()
    private var failure: CloudError?
    private var tokens: (input: Int, output: Int)?
    private var reported = false

    init(index: Int, socket: any LiveSocket, emit: @escaping @Sendable (StreamEvent) -> Void,
         onFailure: @escaping @Sendable (Error) -> Void, report: @escaping @Sendable (Summary) -> Void) {
        self.index = index
        self.socket = socket
        self.emit = emit
        self.onFailure = onFailure
        self.report = report
    }

    var sentSeconds: Double { Double(sentBytes) / Double(GeminiLiveSession.frameBytes) / 10 }

    func open(_ setup: String, timeout: Double) async throws {
        Task { await self.receiveLoop() }
        try await socket.send(setup)
        await wait(timeout) { $0.ready || $0.failure != nil }
        if let failure { throw failure }
        guard ready else { throw CloudError.timeout }
    }

    func sendAudio(_ pcm: Data) async throws {
        let message = ["realtimeInput": ["audio": ["data": pcm.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]]]
        try await socket.send(Self.text(message))
        sentBytes += pcm.count
    }

    /// 音频结束：发 audioStreamEnd，等到 turnComplete / 安静 2 s / 超时，关闭并上报。
    func end(timeout: Double) async {
        guard !closing else { return }
        closing = true
        lastMessage = Date()
        try? await socket.send(Self.text(["realtimeInput": ["audioStreamEnd": true]]))
        await wait(timeout) { $0.turnDone || $0.failure != nil || Date().timeIntervalSince($0.lastMessage) >= 2 }
        socket.close()
        finish(failure)
    }

    func abort(_ error: Error) {
        closing = true
        socket.close()
        finish(error as? CloudError ?? .network)
    }

    // ─── 收消息 ────────────────────────────────────────────────────

    private func receiveLoop() async {
        while true {
            do {
                handle(try await socket.receive())
            } catch {
                guard !closing else { return }
                failure = error as? CloudError ?? .network
                onFailure(failure!)
                finish(failure)
                return
            }
        }
    }

    func handle(_ text: String) {
        lastMessage = Date()
        guard let message = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return }
        if message["setupComplete"] != nil { ready = true }
        if message["goAway"] != nil { goAway = true }
        if let usage = message["usageMetadata"] as? [String: Any] { add(usage) }
        guard let content = message["serverContent"] as? [String: Any] else { return }
        if let interim = (content["interimInputTranscription"] as? [String: Any])?["text"] as? String, !closing {
            emit(.partial(interim))
        }
        if let final = (content["inputTranscription"] as? [String: Any])?["text"] as? String, !final.isEmpty {
            emit(.final(final))
        }
        if content["turnComplete"] as? Bool == true, closing { turnDone = true }
    }

    /// usageMetadata 按条累加（每轮一条）。
    private func add(_ usage: [String: Any]) {
        let input = GeminiParse.int(usage["promptTokenCount"]) ?? 0
        let output = GeminiParse.int(usage["responseTokenCount"] ?? usage["candidatesTokenCount"]) ?? 0
        tokens = ((tokens?.input ?? 0) + input, (tokens?.output ?? 0) + output)
    }

    private func finish(_ error: CloudError?) {
        guard !reported else { return }
        reported = true
        report(Summary(seconds: sentSeconds, tokens: tokens, error: error, billed: ready && sentBytes > 0,
                       duration: Date().timeIntervalSince(opened)))
    }

    private func wait(_ timeout: Double, until done: (isolated LiveConnection) -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !done(self), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    static func text(_ object: [String: Any]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self)
    }
}

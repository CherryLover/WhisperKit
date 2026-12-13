import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ GeminiEngine：整段识别（Transcribe 1）+ 原生流式（Live 1）            │
// │                                                                  │
// │ transcribe:                                                       │
// │   samples ─PCM.wav─► ≤20 MB 内联 base64 / 否则 Files API 上传        │
// │     ─► POST v1beta/interactions（>1 h 用 background + 轮询）          │
// │     ─► GeminiParse ─► Segmenter ─► Transcript                    │
// │   每次请求（含失败、含重试）各上报一条 UsageEvent。                    │
// │   重试只针对 429 / 5xx，最多 3 次，指数退避（服务端给了等待时间就用它）。│
// │                                                                  │
// │ openStream ─► GeminiLiveSession（见 GeminiLive.swift）               │
// └──────────────────────────────────────────────────────────────────┘

actor GeminiEngine: StreamingTranscriptionEngine {
    nonisolated let descriptor = GeminiCatalog.descriptor
    let http: GeminiHTTP
    let sockets: LiveSocketFactory
    let onUsage: UsageHandler
    /// 请求结果回报给 Provider：账户层面的错误让模型状态变成 unavailable，成功则清除。
    let onOutcome: @Sendable (CloudError?) -> Void
    /// 重试等待（测试里换成 0）。
    var backoff: @Sendable (Int, CloudError) -> Double = { GeminiEngine.backoff($0, $1) }

    init(http: GeminiHTTP, sockets: @escaping LiveSocketFactory, onUsage: @escaping UsageHandler,
         onOutcome: @escaping @Sendable (CloudError?) -> Void) {
        self.http = http
        self.sockets = sockets
        self.onUsage = onUsage
        self.onOutcome = onOutcome
    }

    func setBackoff(_ backoff: @escaping @Sendable (Int, CloudError) -> Double) { self.backoff = backoff }

    // ─── 整段识别 ──────────────────────────────────────────────────

    func transcribe(_ samples: [Float], options: TranscribeOptions, progress: (@Sendable (Double) -> Void)?,
                    onSegment: (@Sendable (TranscriptSegment) -> Void)?) async throws -> Transcript {
        let seconds = Double(samples.count) / Double(axSampleRate)
        guard seconds > 0 else { return Transcript(segments: [], language: options.language) }
        guard seconds <= GeminiCatalog.maxSeconds else { throw CloudError.audioTooLong }
        let audio: (item: [String: Any], file: String?)
        do {
            audio = try await stage(PCM.wav(samples))
        } catch let error as CloudError {
            report(seconds, options.usage, tokens: nil, error: error, Date())   // 上传失败也记一笔（未计费）
            throw error
        }
        defer { if let name = audio.file { Task { [http] in await http.deleteFile(name) } } }
        progress?(0.2)
        let plan = GeminiRequest.batch(audio: audio.item, options: options, seconds: seconds)
        let result = try await retrying(seconds: seconds, context: options.usage) {
            try await self.interact(plan.body, seconds: seconds)
        }
        let (segments, estimated) = Segmenter.segments(text: result.text, words: result.words, duration: seconds)
        segments.forEach { onSegment?($0) }
        progress?(1)
        let language = Segmenter.language(result.words) ?? GeminiCatalog.appLanguage(plan.language) ?? options.language
        return Transcript(segments: segments, language: language,
                          notes: plan.notes + (estimated && !segments.isEmpty ? [.timesEstimated] : []))
    }

    func unload() async {}

    /// 小文件内联，大文件先上传；返回请求里的 audio 项与（需要删除的）文件名。
    private func stage(_ wav: Data) async throws -> (item: [String: Any], file: String?) {
        guard wav.count > GeminiCatalog.inlineBytes else {
            return (["type": "audio", "data": wav.base64EncodedString(), "mime_type": "audio/wav"], nil)
        }
        let file = try await http.upload(wav, mimeType: "audio/wav", name: "whisperax-\(UUID().uuidString)")
        return (["type": "audio", "uri": file.uri, "mime_type": "audio/wav"], file.name)
    }

    /// 一次请求；background 模式下轮询到完成。
    private func interact(_ body: [String: Any], seconds: Double) async throws -> InteractionResult {
        let timeout = min(3600, 60 + seconds)
        var result = GeminiParse.interaction(try await http.json("v1beta/interactions", method: "POST", body: body,
                                                                 timeout: timeout))
        while result.isRunning, let id = result.id {
            try await Task.sleep(for: .seconds(5))
            let path = id.hasPrefix("interactions/") ? "v1beta/\(id)" : "v1beta/interactions/\(id)"
            result = GeminiParse.interaction(try await http.json(path))
        }
        guard !result.isFailed else { throw CloudError.server(status: 500) }
        return result
    }

    // ─── 重试 + 用量 ───────────────────────────────────────────────

    private func retrying(seconds: Double, context: UsageContext,
                          _ attempt: () async throws -> InteractionResult) async throws -> InteractionResult {
        for round in 1 ... 3 {
            let started = Date()
            do {
                let result = try await attempt()
                report(seconds, context, tokens: result.tokens, error: nil, started)
                return result
            } catch let error as CloudError {
                report(seconds, context, tokens: nil, error: error, started)
                let wait = backoff(round, error)
                guard error.isRetryable, round < 3, wait <= 60 else { throw error }
                try await Task.sleep(for: .seconds(wait))
            }
        }
        throw CloudError.badResponse  // 不可达：第 3 次一定 return 或 throw
    }

    private func report(_ seconds: Double, _ context: UsageContext, tokens: (input: Int, output: Int)?,
                        error: CloudError?, _ started: Date) {
        onOutcome(error)
        onUsage(UsageEvent.make(model: GeminiCatalog.batchModel, kind: .batch, context: context, seconds: seconds,
                                rate: GeminiCatalog.pricing.batch, tokens: tokens, error: error,
                                billed: error == nil, latency: Date().timeIntervalSince(started)))
    }

    static func backoff(_ round: Int, _ error: CloudError) -> Double {
        if case .rateLimited(let after?) = error { return after }
        return pow(2, Double(round))  // 2 s, 4 s
    }

    // ─── 原生流式 ──────────────────────────────────────────────────

    nonisolated func openStream(options: TranscribeOptions) async throws -> any TranscriptionStream {
        let session = GeminiLiveSession(setup: GeminiRequest.liveSetup(options: options), request: liveRequest(),
                                        sockets: sockets, context: options.usage, onUsage: onUsage, onOutcome: onOutcome)
        try await session.start()
        return session
    }

    nonisolated func liveRequest() -> URLRequest {
        var components = URLComponents(url: http.base, resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "http" ? "ws" : "wss"
        var request = URLRequest(url: components.url!.appending(
            path: "ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"))
        request.setValue(http.key, forHTTPHeaderField: "x-goog-api-key")
        return request
    }
}

// ─── 请求体 ────────────────────────────────────────────────────────

enum GeminiRequest {
    struct Batch {
        var body: [String: Any]
        var language: String?
        var notes: [TranscriptNote]
    }

    /// 整段识别的请求体。说话人区分只在逐字模式且 ≤ 15 分钟时打开，否则跳过并注明。
    static func batch(audio: [String: Any], options: TranscribeOptions, seconds: Double) -> Batch {
        let codes = GeminiCatalog.languageCodes(options.language)
        let diarize = options.diarize && options.mode == .verbatim && seconds <= GeminiCatalog.diarizationLimit
        var config: [String: Any] = ["mode": mode(options, diarize: diarize)]
        if !codes.isEmpty { config["language_codes"] = codes }
        if !options.vocabulary.isEmpty { config["custom_vocabulary"] = Array(options.vocabulary.prefix(1000)) }
        var body: [String: Any] = ["model": GeminiCatalog.batchModel, "input": [audio],
                                   "generation_config": ["transcription_config": config]]
        if seconds > GeminiCatalog.backgroundSeconds { body["background"] = true }
        let skipped = options.diarize && !diarize && options.mode == .verbatim
        return Batch(body: body, language: codes.first, notes: skipped ? [.diarizationSkipped] : [])
    }

    static func mode(_ options: TranscribeOptions, diarize: Bool) -> Any {
        guard options.mode == .verbatim else { return "smart" }
        var mode: [String: Any] = ["type": "verbatim"]
        if options.timestamps { mode["timestamp_granularities"] = ["word"] }
        if diarize { mode["diarization_mode"] = "speaker" }
        return mode
    }

    /// Live 的 setup 消息：实时永远逐字（智能模式的定稿是「全量替换」语义，与黑字追加不合）。
    static func liveSetup(options: TranscribeOptions) -> [String: Any] {
        var transcription: [String: Any] = ["languageCodes": GeminiCatalog.languageCodes(options.language)]
        if !options.vocabulary.isEmpty { transcription["customVocabulary"] = Array(options.vocabulary.prefix(1000)) }
        return ["setup": ["model": "models/\(GeminiCatalog.liveModel)",
                          "generationConfig": ["responseModalities": ["TEXT"]],
                          "inputAudioTranscription": transcription]]
    }
}

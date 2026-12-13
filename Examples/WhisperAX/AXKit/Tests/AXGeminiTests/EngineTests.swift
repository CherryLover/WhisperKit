@testable import AXGemini
import AXEngine
import XCTest

/// Provider 状态流转 + 整段识别（假传输）：请求体、重试、用量、账户问题。
final class EngineTests: XCTestCase {
    private let id = GeminiCatalog.modelID

    private func provider(_ replies: [(Int, String)], key: String? = "test-key",
                          usage: UsageBox = UsageBox()) -> (GeminiProvider, FakeTransport) {
        let fake = FakeTransport(replies)
        let keys = MemorySecretStore(key.map { [GeminiCatalog.keyAccount: $0] } ?? [:])
        return (GeminiProvider(keys: keys, onUsage: usage.handler, transport: fake.transport, status: GeminiStatus()), fake)
    }

    private func engine(_ p: GeminiProvider) async throws -> GeminiEngine {
        let engine = try await p.load(id) as! GeminiEngine
        await engine.setBackoff { _, _ in 0 }
        return engine
    }

    private let second = [Float](repeating: 0.1, count: axSampleRate)

    // ─── 状态 ──────────────────────────────────────────────────────

    func testStatesFollowKeyAndValidation() async throws {
        let (noKey, _) = provider([], key: nil)
        let state = await noKey.installState(of: id)
        XCTAssertEqual(state, .needsSetup)
        do { _ = try await noKey.load(id); XCTFail() } catch { XCTAssertEqual(error as? CloudError, .missingKey) }

        let (bad, _) = provider([(400, Fixtures.invalidKey)])
        do { try await bad.download(id) { _ in }; XCTFail() } catch { XCTAssertEqual(error as? CloudError, .invalidKey) }
        let badState = await bad.installState(of: id)
        XCTAssertEqual(badState, .unavailable(.invalidKey))

        let (good, fake) = provider([(200, "{}"), (200, "{}")])
        try await good.download(id) { _ in }
        let goodState = await good.installState(of: id)
        XCTAssertEqual(goodState, .installed)
        XCTAssertEqual(fake.requests.map(\.url!.path), ["/v1beta/models/gemini-transcribe-1", "/v1beta/models/gemini-transcribe-live-1"])
        XCTAssertEqual(fake.requests[0].value(forHTTPHeaderField: "x-goog-api-key"), "test-key")
        XCTAssertFalse(fake.requests[0].url!.absoluteString.contains("test-key"))
    }

    func testNetworkTroubleKeepsModelInstalled() async {
        let (p, _) = provider([(503, "{}"), (503, "{}")])
        let problem = await p.validate()
        XCTAssertEqual(problem, .server(status: 503))
        let state = await p.installState(of: id)
        XCTAssertEqual(state, .installed)
    }

    func testDescriptorCapabilities() {
        let caps = GeminiCatalog.descriptor.capabilities
        XCTAssertEqual(GeminiCatalog.descriptor.runtime, .cloud)
        XCTAssertTrue(GeminiCatalog.descriptor.isCloud)
        XCTAssertEqual(caps.liveMode, .native)
        XCTAssertEqual(caps.timestamps, .word)
        XCTAssertFalse(caps.liveTimestamps)
        XCTAssertEqual(caps.maxSpeakers, 8)
        XCTAssertTrue(caps.uploadsAudio)
        XCTAssertFalse(caps.offline)
    }

    // ─── 整段识别 ──────────────────────────────────────────────────

    func testTranscribeBuildsRequestAndReportsUsage() async throws {
        let usage = UsageBox()
        let (p, fake) = provider([(200, Fixtures.chineseWords)], usage: usage)
        let record = UUID()
        let options = TranscribeOptions(language: "zh", diarize: true, vocabulary: ["WhisperAX"],
                                        usage: UsageContext(source: .file, recordID: record))
        let transcript = try await engine(p).transcribe(second, options: options, progress: nil, onSegment: nil)
        XCTAssertEqual(transcript.text, "你好，世界。今天天气很好。")
        XCTAssertEqual(transcript.language, "zh")
        XCTAssertEqual(transcript.notes, [])

        let body = fake.body(0)
        XCTAssertEqual(body["model"] as? String, "gemini-transcribe-1")
        let audio = (body["input"] as? [[String: Any]])?.first
        XCTAssertEqual(audio?["mime_type"] as? String, "audio/wav")
        XCTAssertEqual(Data(base64Encoded: audio?["data"] as? String ?? "")?.count, 44 + axSampleRate * 2)
        let config = (body["generation_config"] as? [String: Any])?["transcription_config"] as? [String: Any]
        XCTAssertEqual(config?["language_codes"] as? [String], ["cmn-Hans-CN"])
        XCTAssertEqual(config?["custom_vocabulary"] as? [String], ["WhisperAX"])
        let mode = config?["mode"] as? [String: Any]
        XCTAssertEqual(mode?["type"] as? String, "verbatim")
        XCTAssertEqual(mode?["timestamp_granularities"] as? [String], ["word"])
        XCTAssertEqual(mode?["diarization_mode"] as? String, "speaker")

        let event = try XCTUnwrap(usage.events.first)
        XCTAssertEqual(usage.events.count, 1)
        XCTAssertEqual(event.model, "gemini-transcribe-1")
        XCTAssertEqual(event.recordID, record)
        XCTAssertEqual(event.source, .file)
        XCTAssertFalse(event.estimated)
        XCTAssertEqual(event.inputTokens, 55)
        XCTAssertEqual(event.costUSD, (55 * 1.25 + 12 * 7.5) / 1e6, accuracy: 1e-12)
        XCTAssertTrue(event.billed)
    }

    func testDiarizationSkippedOverFifteenMinutesAndSmartMode() {
        var options = TranscribeOptions(diarize: true)
        let long = GeminiRequest.batch(audio: [:], options: options, seconds: 16 * 60)
        XCTAssertEqual(long.notes, [.diarizationSkipped])
        XCTAssertNil(((long.body["generation_config"] as? [String: Any])?["transcription_config"] as? [String: Any])
            .flatMap { ($0["mode"] as? [String: Any])?["diarization_mode"] })
        options.mode = .smart
        let smart = GeminiRequest.batch(audio: [:], options: options, seconds: 60)
        XCTAssertEqual((smart.body["generation_config"] as? [String: Any]).flatMap { ($0["transcription_config"] as? [String: Any])?["mode"] as? String }, "smart")
        XCTAssertNil(GeminiRequest.batch(audio: [:], options: options, seconds: 60).body["background"])
        XCTAssertEqual(GeminiRequest.batch(audio: [:], options: options, seconds: 7200).body["background"] as? Bool, true)
    }

    func testRetriesRateLimitThenSucceeds() async throws {
        let usage = UsageBox()
        let (p, fake) = provider([(429, Fixtures.rateLimited), (503, "{}"), (200, Fixtures.docSample)], usage: usage)
        let transcript = try await engine(p).transcribe(second, options: TranscribeOptions(), progress: nil, onSegment: nil)
        XCTAssertEqual(transcript.text, "Hello world")
        XCTAssertEqual(fake.requests.count, 3)
        XCTAssertEqual(usage.events.map(\.status), [.failed, .failed, .success])
        XCTAssertEqual(usage.events.map(\.billed), [false, false, true])
        XCTAssertEqual(usage.events[0].errorCode, "RESOURCE_EXHAUSTED")
        XCTAssertTrue(usage.events[2].estimated)  // 示例响应没有 usage
    }

    func testAccountProblemIsNotRetriedAndMarksModel() async throws {
        let usage = UsageBox()
        let (p, fake) = provider([(402, Fixtures.paymentRequired)], usage: usage)
        let engine = try await engine(p)
        do {
            _ = try await engine.transcribe(second, options: TranscribeOptions(), progress: nil, onSegment: nil)
            XCTFail()
        } catch {
            XCTAssertEqual(error as? CloudError, .paymentRequired)
        }
        XCTAssertEqual(fake.requests.count, 1)
        XCTAssertEqual(usage.events.count, 1)
        XCTAssertEqual(usage.events[0].costUSD, 0)
        let state = await p.installState(of: id)
        XCTAssertEqual(state, .unavailable(.paymentRequired))
    }

    func testCustomEndpointIsUsed() async throws {
        let fake = FakeTransport([(200, "{}"), (200, "{}")])
        let p = GeminiProvider(keys: MemorySecretStore([GeminiCatalog.keyAccount: "k"]),
                               endpoint: { URL(string: "https://relay.example.com/gem")! }, transport: fake.transport,
                               status: GeminiStatus())
        _ = await p.validate()
        XCTAssertEqual(fake.requests.first?.url?.absoluteString, "https://relay.example.com/gem/v1beta/models/gemini-transcribe-1")
    }

    func testWavEncoding() {
        let wav = PCM.wav([0, 1, -1])
        XCTAssertEqual(wav.count, 44 + 6)
        XCTAssertEqual(String(decoding: wav.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(wav.suffix(6).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }, [0, 32767, -32767])
    }
}

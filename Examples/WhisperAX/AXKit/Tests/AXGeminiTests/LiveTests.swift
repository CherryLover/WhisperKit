@testable import AXGemini
import AXEngine
import XCTest

/// Live 会话（假 WebSocket）：出字、结束、用量、到点续接、setup 失败。
final class LiveTests: XCTestCase {
    private func session(_ sockets: FakeSockets, usage: UsageBox, policy: RotationPolicy = RotationPolicy()) -> GeminiLiveSession {
        let s = GeminiLiveSession(setup: GeminiRequest.liveSetup(options: TranscribeOptions(language: "en")),
                                  request: URLRequest(url: URL(string: "wss://example.com/ws")!),
                                  sockets: sockets.factory, context: UsageContext(source: .recording),
                                  onUsage: usage.handler, onOutcome: { _ in })
        s.policy = policy
        s.drainTimeout = 2
        return s
    }

    private func collect(_ stream: GeminiLiveSession) -> Task<[StreamEvent], Never> {
        Task { var all: [StreamEvent] = []; for await e in stream.events { all.append(e) }; return all }
    }

    /// 100 ms 一块的「语音」（非静音）。
    private func chunks(_ seconds: Double, level: Float = 0.2) -> [[Float]] {
        Array(repeating: [Float](repeating: level, count: axSampleRate / 10), count: Int(seconds * 10))
    }

    func testSetupStreamFinishAndUsage() async throws {
        let sockets = FakeSockets()
        let usage = UsageBox()
        let s = session(sockets, usage: usage)
        try await s.start()
        let events = collect(s)
        chunks(1).forEach(s.feed)
        await s.finish()
        let all = await events.value

        let setup = sockets.made[0].sent.first?["setup"] as? [String: Any]
        XCTAssertEqual(setup?["model"] as? String, "models/gemini-transcribe-live-1")
        XCTAssertEqual((setup?["inputAudioTranscription"] as? [String: Any])?["languageCodes"] as? [String], ["en-US"])
        XCTAssertEqual(sockets.made[0].audioFrames, 10)
        XCTAssertTrue(all.contains(.partial("partial 0")))
        XCTAssertTrue(all.contains(.final("final 0")))
        XCTAssertEqual(usage.events.count, 1)
        let e = usage.events[0]
        XCTAssertEqual(e.model, "gemini-transcribe-live-1")
        XCTAssertEqual(e.kind, .live)
        XCTAssertEqual(e.audioSeconds, 1, accuracy: 1e-9)
        XCTAssertEqual(e.inputTokens, 100)
        XCTAssertEqual(e.outputTokens, 7)
        XCTAssertFalse(e.estimated)
        XCTAssertEqual(e.costUSD, (100 * 2.5 + 7 * 15) / 1e6, accuracy: 1e-12)
        XCTAssertEqual(e.status, .success)
    }

    /// 软上限后遇到安静块就换连接：两个连接各一条用量，两段定稿都收到，音频不丢。
    func testRotatesAtQuietPointWithoutLosingAudio() async throws {
        let sockets = FakeSockets()
        let usage = UsageBox()
        let s = session(sockets, usage: usage, policy: RotationPolicy(soft: 1.0, hard: 3.0, quiet: 0.01))
        try await s.start()
        let events = collect(s)
        chunks(1.5).forEach(s.feed)
        s.feed([Float](repeating: 0, count: axSampleRate / 10))  // 安静 → 换
        chunks(0.5).forEach(s.feed)
        await s.finish()
        let all = await events.value

        XCTAssertEqual(sockets.made.count, 2)
        XCTAssertEqual(sockets.made[0].audioFrames + sockets.made[1].audioFrames, 21)
        XCTAssertEqual(sockets.made[1].audioFrames, 5)
        XCTAssertTrue(all.contains(.session(index: 1)))
        XCTAssertTrue(all.contains(.final("final 0")))
        XCTAssertTrue(all.contains(.final("final 1")))
        XCTAssertEqual(usage.events.count, 2)
        XCTAssertEqual(usage.events.reduce(0) { $0 + $1.audioSeconds }, 2.1, accuracy: 1e-9)
        XCTAssertTrue(usage.events.allSatisfy { $0.status == .success })
    }

    func testHardLimitRotatesEvenWhenLoud() async throws {
        let sockets = FakeSockets()
        let s = session(sockets, usage: UsageBox(), policy: RotationPolicy(soft: 0.5, hard: 1.0, quiet: 0.01))
        try await s.start()
        let events = collect(s)
        chunks(2.5).forEach(s.feed)
        await s.finish()
        _ = await events.value
        XCTAssertEqual(sockets.made.count, 3)
    }

    /// 2026-12-13 实测的形态：额度耗尽时 setup 后被 1011 关闭 → 抛 paymentRequired，记一条未计费用量。
    func testSetupFailureThrowsAndRecordsUnbilledUsage() async {
        let sockets = FakeSockets()
        sockets.closeOnSetup = .paymentRequired
        let usage = UsageBox()
        let s = session(sockets, usage: usage)
        do {
            try await s.start()
            XCTFail()
        } catch {
            XCTAssertEqual(error as? CloudError, .paymentRequired)
        }
        XCTAssertEqual(usage.events.count, 1)
        XCTAssertEqual(usage.events[0].status, .failed)
        XCTAssertFalse(usage.events[0].billed)
        XCTAssertEqual(usage.events[0].errorCode, "PAYMENT_REQUIRED")
    }

    func testRotationPolicy() {
        let p = RotationPolicy()
        XCTAssertFalse(p.shouldRotate(elapsed: 100, rms: 0))
        XCTAssertFalse(p.shouldRotate(elapsed: 550, rms: 0.2))
        XCTAssertTrue(p.shouldRotate(elapsed: 550, rms: 0.001))
        XCTAssertTrue(p.shouldRotate(elapsed: 590, rms: 0.5))
        XCTAssertLessThan(p.hard, GeminiCatalog.liveSessionLimit)
    }
}

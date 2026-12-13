@testable import AXGemini
import AXEngine
import XCTest

/// 真实 API（会向 Key 的账户计费）。Key 文件路径取 AX_GEMINI_KEY_FILE（xcodebuild 用 TEST_RUNNER_AX_GEMINI_KEY_FILE），
/// 缺失即跳过；账户额度耗尽（402 / 1011）也跳过并说明。每个测试 1 次请求、音频 ≤ 11 s。
final class IntegrationTests: XCTestCase {
    private var provider: GeminiProvider!
    private let usage = UsageBox()

    override func setUpWithError() throws {
        guard let path = ProcessInfo.processInfo.environment["AX_GEMINI_KEY_FILE"],
              let key = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw XCTSkip("AX_GEMINI_KEY_FILE not set")
        }
        provider = GeminiProvider(keys: MemorySecretStore([GeminiCatalog.keyAccount: key]), onUsage: usage.handler,
                                  status: GeminiStatus())
    }

    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let zh = repo.appending(path: "Examples/WhisperAX/AXKit/Tests/AXCohereTests/Resources/zh_tingting.wav")
    static let jfk = repo.appending(path: "Tests/WhisperKitTests/Resources/jfk.wav")

    /// 只认本仓库的 16k 单声道 16-bit WAV。
    static func samples(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        let start = try XCTUnwrap(data.range(of: Data("data".utf8))).upperBound + 4
        return data[start...].withUnsafeBytes { Array($0.bindMemory(to: Int16.self)).map { Float($0) / 32767 } }
    }

    private func skipIfBilling(_ error: Error) throws {
        if error as? CloudError == .paymentRequired { throw XCTSkip("Gemini account has no credits (402) — not verified") }
    }

    private func transcribe(_ url: URL, language: String) async throws -> Transcript {
        let engine = try await provider.load(GeminiCatalog.modelID)
        do {
            return try await engine.transcribe(try Self.samples(url), options: TranscribeOptions(language: language),
                                               progress: nil, onSegment: nil)
        } catch {
            try skipIfBilling(error)
            throw error
        }
    }

    func testBatchChinese() async throws {
        let t = try await transcribe(Self.zh, language: "zh")
        print("[gemini] zh:", t.text, t.segments.map { ($0.start, $0.end) }, usage.events)
        XCTAssertGreaterThan(t.text.count, 10)
        XCTAssertEqual(t.language, "zh")
        XCTAssertEqual(usage.events.last?.status, .success)
    }

    func testBatchEnglish() async throws {
        let t = try await transcribe(Self.jfk, language: "en")
        print("[gemini] jfk:", t.text, usage.events)
        XCTAssertTrue(t.text.lowercased().contains("ask not what your country"))
        XCTAssertGreaterThan(t.segments.first?.end ?? 0, 0)
    }

    /// jfk.wav 按实时节奏喂给 Live 1：应收到 partial 与 final。
    func testLiveRealtime() async throws {
        let engine = try await provider.load(GeminiCatalog.modelID) as! GeminiEngine
        let stream: any TranscriptionStream
        do { stream = try await engine.openStream(options: TranscribeOptions(language: "en")) } catch {
            try skipIfBilling(error)
            throw error
        }
        let events = Task { var all: [StreamEvent] = []; for await e in stream.events { all.append(e) }; return all }
        let samples = try Self.samples(Self.jfk)
        for start in stride(from: 0, to: samples.count, by: 1600) {
            stream.feed(Array(samples[start ..< min(start + 1600, samples.count)]))
            try await Task.sleep(for: .milliseconds(100))
        }
        await stream.finish()
        let all = await events.value
        print("[gemini] live events:", all, usage.events)
        XCTAssertTrue(all.contains { if case .partial = $0 { true } else { false } })
        let finals = all.compactMap { if case .final(let t) = $0 { t } else { nil } }.joined(separator: " ")
        XCTAssertTrue(finals.lowercased().contains("country"))
    }
}

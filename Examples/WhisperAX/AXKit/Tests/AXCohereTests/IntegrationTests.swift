@testable import AXCohere
import AXEngine
import XCTest

// ┌──────────────────────────────────────────────────────────────────┐
// │ IntegrationTests：真实权重端到端（未安装则跳过）                       │
// │                                                                  │
// │   CohereProvider.load → transcribe(真实音频) → 对照 Python 文本       │
// │   两个模型都与 Python 用同一份 8-bit 权重，要求近乎逐字一致。           │
// │   基线键：Nano 为 "jfk:en"，2B 为 "large/jfk:en"。                   │
// │ 每个用例打印一行 COHERE| 结果（文本 + RTF），便于在日志里比对。          │
// └──────────────────────────────────────────────────────────────────┘

final class IntegrationTests: XCTestCase {
    struct Case {
        let name: String
        let audio: URL
        let language: String?
        let expected: String  // 期望的（检测出的）语言
        let reference: String
        let tolerance: Double
    }

    static func cases(prefix: String) throws -> [Case] {
        let ref = Fixtures.reference.transcripts.mapValues(\.text)
        let jfk = Fixtures.repoAudio("jfk.wav")
        let zh = try Fixtures.resource("zh_tingting.wav")
        let ted = Fixtures.repoAudio("ted_60.m4a")
        return [
            Case(name: "jfk:en", audio: jfk, language: "en", expected: "en", reference: ref[prefix + "jfk:en"]!, tolerance: 0.01),
            Case(name: "jfk:auto", audio: jfk, language: nil, expected: "en", reference: ref[prefix + "jfk:auto"]!, tolerance: 0.01),
            Case(name: "zh:zh", audio: zh, language: "zh", expected: "zh", reference: ref[prefix + "zh:zh"]!, tolerance: 0.04),
            Case(name: "zh:auto", audio: zh, language: nil, expected: "zh", reference: ref[prefix + "zh:auto"]!, tolerance: 0.04),
            Case(name: "ted:en", audio: ted, language: "en", expected: "en", reference: ref[prefix + "ted:en"]!, tolerance: 0.03),
        ]
    }

    func testNanoMatchesPythonReference() async throws {
        try await run("cohere-transcribe-2-nano", cases: try Self.cases(prefix: ""))
    }

    func testLargeMatchesPythonReference() async throws {
        try await run("cohere-transcribe-2", cases: try Self.cases(prefix: "large/"))
    }

    // ─── 公共流程 ───────────────────────────────────────────────────

    private func run(_ id: String, cases: [Case]) async throws {
        let provider = CohereProvider(root: CohereProvider.sandboxRoot)
        guard await provider.installState(of: id) == .installed else {
            throw XCTSkip("\(id) not installed under \(provider.root.path)")
        }
        let engine = try await provider.load(id)
        _ = try await engine.transcribe(try Fixtures.audio(cases[0].audio), options: .init(language: "en"),
                                        progress: nil, onSegment: nil)  // 预热
        for item in cases {
            try await check(engine, item)
        }
        await engine.unload()
    }

    private func check(_ engine: any TranscriptionEngine, _ item: Case) async throws {
        let samples = try Fixtures.audio(item.audio)
        let streamed = Box()
        let started = Date()
        let transcript = try await engine.transcribe(
            samples, options: .init(language: item.language),
            progress: { streamed.progress = $0 }, onSegment: { streamed.segments.append($0) })
        let rtf = Date().timeIntervalSince(started) / (Double(samples.count) / Double(axSampleRate))
        let cer = Fixtures.cer(transcript.text, item.reference)
        print("COHERE|\(engine.descriptor.id)|\(item.name)|rtf=\(String(format: "%.4f", rtf))|cer=\(String(format: "%.4f", cer))|lang=\(transcript.language ?? "-")|\(transcript.text)")
        XCTAssertLessThanOrEqual(cer, item.tolerance, "\(item.name): \(transcript.text)")
        XCTAssertEqual(streamed.segments, transcript.segments)
        XCTAssertEqual(streamed.progress, 1)
        XCTAssertEqual(transcript.language, item.expected)
    }
}

/// onSegment / progress 回调的收集器（测试里串行调用，无并发写）。
private final class Box: @unchecked Sendable {
    var segments: [TranscriptSegment] = []
    var progress: Double = 0
}

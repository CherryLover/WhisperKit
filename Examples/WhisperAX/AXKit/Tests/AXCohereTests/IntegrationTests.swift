@testable import AXCohere
import AXEngine
import XCTest

// ┌──────────────────────────────────────────────────────────────────┐
// │ IntegrationTests：真实权重端到端（未安装则跳过）                       │
// │                                                                  │
// │   CohereProvider.load → transcribe(真实音频) → 对照 Python 文本       │
// │   Nano 与 Python 同一份 8-bit 权重，要求近乎逐字一致；                 │
// │   2B 没有自己的 Python 基线，只要求与 Nano 基线大体一致。               │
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

    static func cases(tolerance scale: Double) -> [Case] {
        let ref = Fixtures.reference.transcripts
        let jfk = Fixtures.repoAudio("jfk.wav")
        let zh = Fixtures.resource("zh_tingting.wav")
        let ted = Fixtures.repoAudio("ted_60.m4a")
        return [
            Case(name: "jfk:en", audio: jfk, language: "en", expected: "en", reference: ref["jfk:en"]!.text, tolerance: 0.01 * scale),
            Case(name: "jfk:auto", audio: jfk, language: nil, expected: "en", reference: ref["jfk:auto"]!.text, tolerance: 0.01 * scale),
            Case(name: "zh:zh", audio: zh, language: "zh", expected: "zh", reference: ref["zh:zh"]!.text, tolerance: 0.04 * scale),
            Case(name: "zh:auto", audio: zh, language: nil, expected: "zh", reference: ref["zh:auto"]!.text, tolerance: 0.04 * scale),
            Case(name: "ted:en", audio: ted, language: "en", expected: "en", reference: ref["ted:en"]!.text, tolerance: 0.03 * scale),
        ]
    }

    func testNanoMatchesPythonReference() async throws {
        try await run("cohere-transcribe-2-nano", cases: Self.cases(tolerance: 1))
    }

    func testLargeRoughlyMatchesNanoReference() async throws {
        try await run("cohere-transcribe-2", cases: Self.cases(tolerance: 5))
    }

    // ─── 公共流程 ───────────────────────────────────────────────────

    private func run(_ id: String, cases: [Case]) async throws {
        let provider = CohereProvider()
        guard await provider.installState(of: id) == .installed else {
            throw XCTSkip("\(id) not installed under \(ModelCatalog.directory(id).path)")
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

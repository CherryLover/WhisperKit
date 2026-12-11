@testable import AXCohere
import AXEngine
import XCTest

// ┌──────────────────────────────────────────────────────────────────┐
// │ ChunkingTests：切块与分段拼接（纯逻辑，无需模型权重）                   │
// └──────────────────────────────────────────────────────────────────┘

final class ChunkingTests: XCTestCase {
    private func noise(seconds: Int) -> [Float] {
        var state: UInt32 = 12_345
        return (0 ..< seconds * 16_000).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return Float(state >> 8) / Float(1 << 24) - 0.5
        }
    }

    func testShortAudioIsOneChunk() {
        XCTAssertEqual(Chunker.ranges(noise(seconds: 10)), [0 ..< 160_000])
        XCTAssertEqual(Chunker.ranges([]), [])
    }

    func testCutsAtQuietestWindowInLastFiveSeconds() {
        var samples = noise(seconds: 80)
        let quiet = 32 * 16_000 + 3 * 1_600  // 落在搜索区（30–35 s）内、与 100 ms 窗对齐
        for i in quiet ..< quiet + 1_600 { samples[i] = 0 }
        let ranges = Chunker.ranges(samples)
        XCTAssertEqual(ranges.first, 0 ..< quiet)
        XCTAssertEqual(ranges.last?.upperBound, samples.count)
        XCTAssertTrue(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        XCTAssertTrue(ranges.allSatisfy { $0.count <= Chunker.maxSamples })
    }

    func testSegmentsJoinWithSpacesOnlyForSpacedLanguages() {
        let en = CohereEngine.segment(.init(text: "Hello.", language: "en"), 16_000 ..< 32_000, isFirst: false)
        XCTAssertEqual(en, TranscriptSegment(start: 1, end: 2, text: " Hello."))
        let zh = CohereEngine.segment(.init(text: "你好。", language: "zh"), 0 ..< 16_000, isFirst: false)
        XCTAssertEqual(zh?.text, "你好。")
        let first = CohereEngine.segment(.init(text: "Hi", language: "en"), 0 ..< 16_000, isFirst: true)
        XCTAssertEqual(first?.text, "Hi")
        XCTAssertNil(CohereEngine.segment(.init(text: "", language: "en"), 0 ..< 16_000, isFirst: true))
    }

    func testMajorityLanguage() {
        XCTAssertEqual(CohereEngine.majority(["en", "zh", "en"]), "en")
        XCTAssertNil(CohereEngine.majority([]))
    }

    func testCatalogSizesAreExposed() {
        let models = CohereProvider().models
        XCTAssertEqual(models.map(\.id), ["cohere-transcribe-2-nano", "cohere-transcribe-2"])
        XCTAssertEqual(models[0].approxBytes, 566_575_463)
        XCTAssertEqual(models[1].approxBytes, 2_569_484_167)
    }
}

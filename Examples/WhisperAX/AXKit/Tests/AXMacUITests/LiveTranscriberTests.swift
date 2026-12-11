@testable import AXMacUI
import AXEngine
import XCTest

/// 按脚本依次返回结果的假引擎，并记录每次收到的采样数。
final class ScriptedEngine: TranscriptionEngine, @unchecked Sendable {
    let descriptor = ModelDescriptor(id: "fake", displayName: "Fake", runtime: .coreML, summary: "",
                                     approxBytes: nil, badge: nil, languages: nil)
    private var script: [[TranscriptSegment]]
    private(set) var received: [Int] = []

    init(_ script: [[TranscriptSegment]]) { self.script = script }

    func transcribe(_ samples: [Float], options: TranscribeOptions, progress: (@Sendable (Double) -> Void)?,
                    onSegment: (@Sendable (TranscriptSegment) -> Void)?) async throws -> Transcript {
        received.append(samples.count)
        let segments = script.isEmpty ? [] : script.removeFirst()
        segments.forEach { onSegment?($0) }
        return Transcript(segments: segments, language: "en")
    }

    func unload() async {}
}

private func seg(_ start: Double, _ end: Double, _ text: String) -> TranscriptSegment {
    TranscriptSegment(start: start, end: end, text: text)
}

final class ConfirmPolicyTests: XCTestCase {
    func testFirstPassConfirmsNothing() {
        let step = ConfirmPolicy.step(previous: [], current: [seg(0, 2, "a"), seg(2, 3, "b")], window: 3)
        XCTAssertEqual(step.confirmed, [])
        XCTAssertEqual(step.tail.map(\.text), ["a", "b"])
        XCTAssertEqual(step.advance, 0)
    }

    func testAgreedPrefixExceptLastIsConfirmed() {
        let previous = [seg(0, 2, "Hello,"), seg(2, 3, "wor")]
        let current = [seg(0, 2, "hello"), seg(2, 4, "world."), seg(4, 5, "And")]
        let step = ConfirmPolicy.step(previous: previous, current: current, window: 5)
        XCTAssertEqual(step.confirmed.map(\.text), ["hello"])
        XCTAssertEqual(step.tail.map(\.text), ["world.", "And"])
        XCTAssertEqual(step.advance, 2)
    }

    func testLastSegmentNeverConfirmedEvenIfStable() {
        let same = [seg(0, 2, "only")]
        XCTAssertEqual(ConfirmPolicy.step(previous: same, current: same, window: 3).confirmed, [])
    }

    func testOverflowForcesAllButLast() {
        let current = [seg(0, 8, "a"), seg(8, 16, "b"), seg(16, 21, "c")]
        let step = ConfirmPolicy.step(previous: [], current: current, window: 21)
        XCTAssertEqual(step.confirmed.map(\.text), ["a", "b"])
        XCTAssertEqual(step.advance, 16)
    }

    func testOverflowSingleSegmentEngineStillAdvances() {
        let step = ConfirmPolicy.step(previous: [], current: [seg(0, 21, "whole")], window: 21)
        XCTAssertEqual(step.confirmed.map(\.text), ["whole"])
        XCTAssertEqual(step.advance, 21)
    }

    func testOverflowSilenceDropsAudio() {
        let step = ConfirmPolicy.step(previous: [], current: [], window: 25)
        XCTAssertEqual(step.advance, 24)
    }
}

@MainActor
final class LiveTranscriberTests: XCTestCase {
    private func second(_ n: Double = 1) -> [Float] { [Float](repeating: 0, count: Int(n * Double(axSampleRate))) }

    func testConfirmsAcrossPassesAndShiftsWindow() async {
        let engine = ScriptedEngine([
            [seg(0, 1, "Hi"), seg(1, 2, "the")],
            [seg(0, 1, "Hi"), seg(1, 2, "there"), seg(2, 3, "fr")],
            [seg(0, 1, "there"), seg(1, 3, "friend")],
        ])
        let live = LiveTranscriber(options: TranscribeOptions())
        live.engine = engine

        live.append(second(2))
        await live.tick()
        XCTAssertEqual(live.confirmed, [])
        XCTAssertEqual(live.hypothesis, "Hi the")

        live.append(second())
        await live.tick()
        XCTAssertEqual(live.confirmed, [seg(0, 1, "Hi")])
        XCTAssertEqual(live.hypothesis, "there fr")

        live.append(second())
        await live.tick()
        // 窗口从 1s 开始：第三轮相对时间 0..1 → 绝对 1..2
        XCTAssertEqual(live.confirmed, [seg(0, 1, "Hi"), seg(1, 2, "there")])
        XCTAssertEqual(live.hypothesis, "friend")
        XCTAssertEqual(engine.received, [2, 3, 3].map { $0 * axSampleRate })
    }

    func testTickWaitsForEnoughNewAudio() async {
        let engine = ScriptedEngine([[seg(0, 1, "x")]])
        let live = LiveTranscriber(options: TranscribeOptions())
        live.engine = engine
        live.append(second(0.5))
        let ranEarly = await live.tick()
        XCTAssertFalse(ranEarly)
        live.append(second(0.5))
        let ran = await live.tick()
        XCTAssertTrue(ran)
        XCTAssertEqual(engine.received.count, 1)
    }

    func testNoEngineRecordsOnly() async {
        let live = LiveTranscriber(options: TranscribeOptions())
        live.append(second(3))
        let ran = await live.tick()
        XCTAssertFalse(ran)
        XCTAssertEqual(live.duration, 3)
    }

    func testFinalPassUsesAllSamples() async throws {
        let engine = ScriptedEngine([[seg(0, 4, "full")]])
        let live = LiveTranscriber(options: TranscribeOptions())
        live.engine = engine
        live.append(second(4))
        let result = try await live.finalPass(progress: { _ in }, onSegment: { _ in })
        XCTAssertEqual(result.text, "full")
        XCTAssertEqual(engine.received, [4 * axSampleRate])
    }
}

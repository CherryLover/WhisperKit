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

func seg(_ start: Double, _ end: Double, _ text: String) -> TranscriptSegment {
    TranscriptSegment(start: start, end: end, text: text)
}

/// 确定性的「有声」信号。
func tone(_ seconds: Double) -> [Float] {
    (0 ..< Int(seconds * Double(axSampleRate))).map { Float(sin(Double($0) * 0.3)) * 0.5 }
}

func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * Double(axSampleRate))) }

final class ConfirmPolicyTests: XCTestCase {
    func testFirstPassConfirmsNothing() {
        let step = ConfirmPolicy.step(previous: [], current: [seg(0, 2, "a"), seg(2, 3, "b")])
        XCTAssertEqual(step.confirmed, [])
        XCTAssertEqual(step.tail.map(\.text), ["a", "b"])
        XCTAssertEqual(step.advance, 0)
    }

    func testAgreedPrefixExceptLastIsConfirmed() {
        let previous = [seg(0, 2, "Hello,"), seg(2, 3, "wor")]
        let current = [seg(0, 2, "hello"), seg(2, 4, "world."), seg(4, 5, "And")]
        let step = ConfirmPolicy.step(previous: previous, current: current)
        XCTAssertEqual(step.confirmed.map(\.text), ["hello"])
        XCTAssertEqual(step.tail.map(\.text), ["world.", "And"])
        XCTAssertEqual(step.advance, 2)
    }

    func testLastSegmentNeverConfirmedEvenIfStable() {
        let same = [seg(0, 2, "only")]
        XCTAssertEqual(ConfirmPolicy.step(previous: same, current: same).confirmed, [])
    }

    func testCutAtMiddleOfPause() {
        // 3.0–3.3 s 停顿 = 第 30–32 帧 → 切在第 31 帧
        let window = tone(3) + silence(0.3) + tone(1.7)
        XCTAssertEqual(ConfirmPolicy.cut(window[...], maxWindow: 100), 31 * ConfirmPolicy.frameSamples)
    }

    func testNoPauseNoOverflowNoCut() {
        XCTAssertNil(ConfirmPolicy.cut(tone(5)[...], maxWindow: 100))
    }

    func testPauseInLastSecondIsIgnored() {
        XCTAssertNil(ConfirmPolicy.cut((tone(4) + silence(0.5) + tone(0.5))[...], maxWindow: 100))
    }

    func testOverflowCutsInSecondHalfRelativeToSlice() throws {
        let all = tone(1) + tone(5)
        let cut = try XCTUnwrap(ConfirmPolicy.cut(all[axSampleRate...], maxWindow: 4))
        XCTAssertGreaterThanOrEqual(cut, 5 * axSampleRate / 2)
        XCTAssertLessThan(cut, 4 * axSampleRate)
    }

    func testSilentWindowIsCutAway() {
        XCTAssertEqual(ConfirmPolicy.cut(silence(3)[...], maxWindow: 100), 19 * ConfirmPolicy.frameSamples)
    }
}

@MainActor
final class LiveTranscriberTests: XCTestCase {
    private func second(_ n: Double = 1) -> [Float] { tone(n) }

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

    func testPauseCommitsThenRecognizesRest() async {
        let engine = ScriptedEngine([[seg(0, 2, "one")], [seg(0, 2, "two")]])
        let live = LiveTranscriber(options: TranscribeOptions())
        live.engine = engine
        live.append(tone(2) + silence(0.3) + tone(1.7))
        await live.tick()
        // 停顿 2.0–2.3 s → 切在 2.1 s：前段整段定稿，后段成为新的灰字
        XCTAssertEqual(live.confirmed, [seg(0, 2, "one")])
        XCTAssertEqual(live.hypothesis, "two")
        XCTAssertEqual(engine.received, [33_600, 30_400])
        XCTAssertEqual(live.ticks.map(\.window), [1.9])
    }

    func testSingleSegmentEngineKeepsWindowBounded() async {
        // 像 Cohere 一样每次只返回一段、又没有停顿：靠超窗切刀定稿
        let engine = ScriptedEngine((0 ..< 40).map { _ in [seg(0, 1, "x")] })
        let live = LiveTranscriber(options: TranscribeOptions(), maxWindow: 4)
        live.engine = engine
        for _ in 0 ..< 12 {
            live.append(tone(1))
            await live.tick()
        }
        XCTAssertFalse(live.confirmed.isEmpty)
        XCTAssertLessThanOrEqual(live.ticks.map(\.window).max() ?? 0, 4)
        let starts = live.confirmed.map(\.start)
        XCTAssertEqual(starts, starts.sorted())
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

// ─── 音频来源 ──────────────────────────────────────────────────────

/// 收集回调（回放在主线程送出，无并发写）。
private final class Collected: @unchecked Sendable {
    var samples: [Float] = []
    var chunks = 0
}

@MainActor
final class FileAudioSourceTests: XCTestCase {
    func testReplaysEverySampleInOrderAcrossPause() async throws {
        let audio = tone(3)
        let source = FileAudioSource(samples: audio, speed: 10)
        let got = Collected()
        let sink: AudioChunk = { samples, _ in got.samples += samples; got.chunks += 1 }
        try source.start(device: nil, onChunk: sink)
        try await Task.sleep(for: .milliseconds(150))
        source.stop()
        let paused = source.position
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(source.position, paused)
        XCTAssertFalse(source.isFinished)
        try source.start(device: nil, onChunk: sink)
        while !source.isFinished { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(got.samples, audio)
        XCTAssertGreaterThanOrEqual(got.chunks, 2)
    }

    func testPacesAtRealTime() async throws {
        let source = FileAudioSource(samples: tone(10))
        let got = Collected()
        try source.start(device: nil) { samples, _ in got.samples += samples }
        try await Task.sleep(for: .milliseconds(1000))
        source.stop()
        XCTAssertEqual(Double(got.samples.count) / Double(axSampleRate), 1, accuracy: 0.25)
    }

    func testSessionFeedsTranscriberAndStopsBeforeLateEngine() async throws {
        let session = LiveSession(options: TranscribeOptions(), source: FileAudioSource(samples: tone(1), speed: 10))
        try session.start(device: nil)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(session.transcriber.samples.count, axSampleRate)
        XCTAssertFalse(session.levels.isEmpty)
        // 模型加载比录音结束还慢：停止后才 attach，不应再启动识别循环
        session.stop()
        session.attach(ScriptedEngine([]))
        XCTAssertFalse(session.isTranscribing)
        await session.drained()
    }
}

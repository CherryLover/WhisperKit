@testable import AXMacUI
import AXEngine
import XCTest

// ┌──────────────────────────────────────────────────────────────────┐
// │ 麦克风检查：电平计算 · 测试流程状态机 · 监听（文件回放代替麦克风）      │
// │ · 换设备失败退回（录音页与设置页共用的 AudioSource.switchDevice）      │
// └──────────────────────────────────────────────────────────────────┘

/// 指定 UID 的设备开不起来；记录每次 start 用的设备。
private final class PickySource: AudioSource, @unchecked Sendable {
    var started: [String?] = []
    func authorize() async -> Bool { true }
    func start(device: InputDevice?, onChunk: @escaping AudioChunk) throws {
        started.append(device?.uid)
        if device?.uid == "bad" { throw EngineError.failed("busy") }
    }
    func stop() {}
}

private final class Heard: @unchecked Sendable {
    var samples: [Float] = []
    var chunks = 0
}

private func device(_ uid: String) -> InputDevice { InputDevice(id: 0, uid: uid, name: uid.uppercased()) }

private func constant(_ value: Float, _ count: Int = 1600) -> [Float] { [Float](repeating: value, count: count) }

// ─── 电平 ──────────────────────────────────────────────────────────

final class AudioLevelTests: XCTestCase {
    func testDecibelMapping() {
        XCTAssertEqual(AudioLevel.of([]), 0)
        XCTAssertEqual(AudioLevel.of(constant(0)), 0)
        XCTAssertEqual(AudioLevel.of(constant(1)), 1, accuracy: 1e-5)
        XCTAssertEqual(AudioLevel.of(constant(0.1)), 2.0 / 3, accuracy: 1e-4)       // -20 dBFS
        XCTAssertEqual(AudioLevel.of(constant(0.001)), 0, accuracy: 1e-4)           // -60 dBFS = 底
        XCTAssertEqual(AudioLevel.of(constant(-0.1)), AudioLevel.of(constant(0.1)))  // 只看能量
    }

    func testQuietRoomIsVisibleAndLouderIsHigher() {
        let ambient = AudioLevel.of(constant(0.003))      // ≈ -50 dB 环境声
        let speech = AudioLevel.of(constant(0.05))
        XCTAssertGreaterThan(ambient, 0.1)
        XCTAssertGreaterThan(speech, ambient)
        XCTAssertLessThan(speech, 1)
    }

    func testEngineAggregateIsNotAMicrophone() {
        XCTAssertTrue(AudioDevices.isInternal("CADefaultDeviceAggregate-91770-0"))
        XCTAssertFalse(AudioDevices.isInternal("AppleUSBAudioEngine:DJI:Wireless Mic Rx"))
        XCTAssertFalse(AudioDevices.inputs().contains { AudioDevices.isInternal($0.uid) })
    }

    func testPushKeepsNewestWithinCap() {
        var history: [Float] = []
        for i in 0..<10 { history = AudioLevel.push(history, Float(i), cap: 4) }
        XCTAssertEqual(history, [6, 7, 8, 9])
    }
}

// ─── 测试流程状态机 ─────────────────────────────────────────────────

final class MicTestTests: XCTestCase {
    func testHappyPath() {
        var test = MicTest()
        test.begin()
        XCTAssertTrue(test.isRecording)
        XCTAssertFalse(test.append(constant(0.1), level: 0.5))
        XCTAssertTrue(test.end())
        XCTAssertEqual(test.phase, .transcribing)
        XCTAssertTrue(test.canPlay)
        test.resolve("  hello \n")
        XCTAssertEqual(test.phase, .heard("hello"))
        XCTAssertEqual(test.levels, [0.5])
    }

    func testStopsAtFiveSecondsAndTrims() {
        var test = MicTest()
        test.begin()
        XCTAssertFalse(test.append(constant(0, 4 * axSampleRate), level: 0))
        XCTAssertTrue(test.append(constant(0, 2 * axSampleRate), level: 0))
        XCTAssertEqual(test.samples.count, MicTest.limit)
        XCTAssertEqual(test.seconds, 5)
        XCTAssertTrue(test.end())
        XCTAssertFalse(test.append(constant(0), level: 0), "结束后的尾包不再收")
        XCTAssertEqual(test.samples.count, MicTest.limit)
    }

    func testNothingRecordedGoesBackToIdle() {
        var test = MicTest()
        test.begin()
        XCTAssertFalse(test.end())
        XCTAssertEqual(test.phase, .idle)
        XCTAssertFalse(test.canPlay)
    }

    func testNoModelAndFailureKeepTheTake() {
        var test = MicTest()
        test.begin(); _ = test.append(constant(0.1), level: 0.4); _ = test.end()
        test.noModel()
        XCTAssertEqual(test.phase, .needsModel)
        XCTAssertTrue(test.canPlay)

        test.begin(); _ = test.append(constant(0.1), level: 0.4); _ = test.end()
        test.fail("boom")
        XCTAssertEqual(test.phase, .failed("boom"))
        XCTAssertTrue(test.canPlay)
    }

    func testIllegalTransitionsAreIgnored() {
        var test = MicTest()
        test.resolve("late")
        test.fail("late")
        test.noModel()
        XCTAssertFalse(test.end())
        XCTAssertEqual(test, MicTest())

        test.begin(); _ = test.append(constant(0.1), level: 0.4); _ = test.end()
        test.begin()                                         // 识别中不能重开
        XCTAssertEqual(test.phase, .transcribing)
        test.cancel()                                        // 离开页面：直接丢掉
        XCTAssertEqual(test, MicTest())
        test.resolve("late")                                 // 晚到的结果不会复活
        XCTAssertEqual(test.phase, .idle)
    }
}

// ─── 监听 + 换设备 ──────────────────────────────────────────────────

@MainActor
final class MicMonitorTests: XCTestCase {
    func testLevelsFlowAndTestTakeIsTranscribed() async throws {
        let heard = Heard()
        let source = FileAudioSource(samples: tone(8), speed: 20)
        let monitor = MicMonitor(source: source) { samples in heard.chunks += 1; heard.samples = samples; return MicHeard(text: "hi", model: "Local") }
        await monitor.start(device: nil)
        monitor.beginTest()
        while case .recording = monitor.test.phase { try await Task.sleep(for: .milliseconds(20)) }
        while case .transcribing = monitor.test.phase { try await Task.sleep(for: .milliseconds(20)) }
        monitor.stop()
        XCTAssertFalse(monitor.levels.isEmpty)
        XCTAssertLessThanOrEqual(monitor.levels.count, MicMonitor.barCount)
        XCTAssertEqual(heard.chunks, 1)
        XCTAssertEqual(heard.samples.count, MicTest.limit, "满 5 秒自动结束并识别")
        XCTAssertEqual(monitor.test.phase, .heard("hi"))
        XCTAssertEqual(monitor.heardBy?.model, "Local", "记下是哪个本机模型识别的")
        XCTAssertEqual(monitor.player?.canPlay, true)
    }

    func testNoModelShowsDownloadHint() async throws {
        let monitor = MicMonitor(source: FileAudioSource(samples: tone(2), speed: 10)) { _ in nil }
        await monitor.start(device: nil)
        monitor.beginTest()
        try await Task.sleep(for: .milliseconds(200))
        monitor.endTest()
        while case .transcribing = monitor.test.phase { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(monitor.test.phase, .needsModel)
        monitor.stop()
    }

    func testStopReleasesAndDropsLateChunks() async {
        let monitor = MicMonitor(source: FileAudioSource(samples: tone(1))) { _ in MicHeard(text: "x", model: "Local") }
        monitor.stop()
        await monitor.start(device: nil)                    // 等权限期间已 stop：不再开
        monitor.receive(constant(0.1), 0.5)
        XCTAssertEqual(monitor.levels, [])
    }

    func testFailedSwitchFallsBackToPreviousDevice() async {
        let source = PickySource()
        let monitor = MicMonitor(source: source) { _ in nil }
        await monitor.start(device: device("good"))
        XCTAssertFalse(monitor.switchTo(device("bad")))
        XCTAssertEqual(monitor.device?.uid, "good")
        XCTAssertEqual(source.started, ["good", "bad", "good"])
        XCTAssertEqual(monitor.notice?.ok, false)
        XCTAssertTrue(monitor.switchTo(device("other")))
        XCTAssertEqual(monitor.device?.uid, "other")
        XCTAssertEqual(monitor.notice?.name, "OTHER")
    }

    func testLiveSessionSwitchNotices() throws {
        let source = PickySource()
        let session = LiveSession(options: TranscribeOptions(), source: source)
        try session.start(device: device("good"))
        XCTAssertFalse(session.switchDevice(device("bad")))
        XCTAssertEqual(session.device?.uid, "good")
        XCTAssertEqual(session.notice?.ok, false)
        XCTAssertTrue(session.switchDevice(device("other")))
        XCTAssertEqual(session.notice?.name, "OTHER")
        XCTAssertEqual(source.started, ["good", "bad", "good", "other"])
        session.stop()
    }
}

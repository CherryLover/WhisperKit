@testable import AXMacUI
import AXCohere
import AXEngine
import XCTest

// ┌──────────────────────────────────────────────────────────────────┐
// │ CohereLiveIntegrationTests：真实 Nano 跑完整实时链路（未安装则跳过）    │
// │                                                                  │
// │   FileAudioSource(真实节奏) ─► LiveSession ─► LiveTranscriber.run   │
// │        每 50 ms 取一次快照 ──► 定稿只增不改、时间不重叠                │
// │   stop ─► drained ─► finalPass  ==  engine.transcribe(全部)（离线）  │
// │   实时全文（黑 + 灰）与整理全文的字符差异 ≤ 15%（重复 / 丢字都会超）    │
// │                                                                  │
// │ 每轮识别打印一行 LIVE|tick，便于在日志里看「跟不跟得上实时」。          │
// │ 权重：AX_COHERE_ROOT ▸ App 沙盒里已装好的 Models 目录。              │
// └──────────────────────────────────────────────────────────────────┘

@MainActor
final class CohereLiveIntegrationTests: XCTestCase {
    static let id = "cohere-transcribe-2-nano"

    func testChineseClip() async throws {
        try await replay("zh", try await clip("zh"), language: "zh")
    }

    /// zh ×9 ≈ 66 s：跨多次切刀定稿，整理全文跨 35 s 块边界。
    func testLongChinese() async throws {
        try await replay("zh-long", Self.repeated(try await clip("zh"), times: 9), language: "zh")
    }

    /// jfk ×6 ≈ 68 s，英文（空格拼接）路径。
    func testLongEnglish() async throws {
        try await replay("en-long", Self.repeated(try await clip("en"), times: 6), language: "en")
    }

    // ─── 公共流程 ───────────────────────────────────────────────────

    private func replay(_ name: String, _ samples: [Float], language: String) async throws {
        let engine = try await Self.engine()
        let source = FileAudioSource(samples: samples)
        let session = LiveSession(options: TranscribeOptions(language: language), source: source)
        try session.start(device: nil)
        session.attach(engine)

        let history = try await watch(session, until: { source.isFinished })
        session.stop()
        await session.drained()
        let live = session.transcriber
        XCTAssertEqual(live.samples, samples, "回放必须一个采样不差")

        report(name, live, duration: Double(samples.count) / Double(axSampleRate))
        checkMonotonic(history)
        checkTimeline(live.confirmed, expectSome: samples.count > Int(live.maxWindow) * axSampleRate)
        checkKeepsUp(live, duration: Double(samples.count) / Double(axSampleRate))

        let final = try await live.finalPass(progress: { _ in }, onSegment: { _ in })
        let offline = try await engine.transcribe(samples, options: TranscribeOptions(language: language),
                                                  progress: nil, onSegment: nil)
        XCTAssertEqual(final.text, offline.text, "整理全文必须与离线转写一致")
        let liveText = TextJoin.join([live.confirmed.joinedText, live.hypothesis])
        let distance = Self.cer(liveText, final.text)
        print("LIVE|\(name)|cer=\(String(format: "%.3f", distance))|live=\(liveText)")
        print("LIVE|\(name)|final=\(final.text)")
        XCTAssertLessThanOrEqual(distance, 0.15)
        await engine.unload()
    }

    /// 回放期间每 50 ms 记录一次定稿；送完后再等 2 s 让最后一轮落地。
    private func watch(_ session: LiveSession, until done: () -> Bool) async throws -> [[TranscriptSegment]] {
        var history: [[TranscriptSegment]] = [[]]
        var settle = 40
        while settle > 0 {
            if done() { settle -= 1 }
            if session.transcriber.confirmed != history.last { history.append(session.transcriber.confirmed) }
            try await Task.sleep(for: .milliseconds(50))
        }
        return history
    }

    // ─── 断言 ──────────────────────────────────────────────────────

    private func checkMonotonic(_ history: [[TranscriptSegment]]) {
        for (before, after) in zip(history, history.dropFirst()) {
            XCTAssertEqual(Array(after.prefix(before.count)), before, "已定稿的文字被改写")
            XCTAssertGreaterThan(after.count, before.count)
        }
    }

    private func checkTimeline(_ confirmed: [TranscriptSegment], expectSome: Bool) {
        XCTAssertTrue(!expectSome || !confirmed.isEmpty, "长录音应该出现黑字")
        for (a, b) in zip(confirmed, confirmed.dropFirst()) {
            XCTAssertLessThanOrEqual(a.end, b.start + 0.001, "定稿分段时间重叠：\(a) / \(b)")
        }
    }

    /// 跟得上实时：最后一轮覆盖到录音结尾附近，单轮耗时远小于 1 s 的步长。
    private func checkKeepsUp(_ live: LiveTranscriber, duration: Double) {
        let ticks = live.ticks
        XCTAssertGreaterThan(ticks.count, Int(duration / 3))
        XCTAssertGreaterThanOrEqual(ticks.last?.audio ?? 0, duration - live.minStep - 0.5)
        XCTAssertLessThan(ticks.map(\.seconds).max() ?? 99, 1.0)
        XCTAssertLessThanOrEqual(ticks.map(\.window).max() ?? 99, live.maxWindow + 2)
    }

    private func report(_ name: String, _ live: LiveTranscriber, duration: Double) {
        let seconds = live.ticks.map(\.seconds).sorted()
        let p50 = seconds.isEmpty ? 0 : seconds[seconds.count / 2]
        let p95 = seconds.isEmpty ? 0 : seconds[min(seconds.count - 1, seconds.count * 95 / 100)]
        print(String(format: "LIVE|%@|audio=%.1fs ticks=%d confirmed=%d p50=%.3fs p95=%.3fs max=%.3fs",
                     name, duration, live.ticks.count, live.confirmed.count, p50, p95, seconds.last ?? 0))
        for t in live.ticks {
            print(String(format: "LIVE|%@|tick audio=%6.2fs window=%5.2fs took=%.3fs", name, t.audio, t.window, t.seconds))
        }
    }

    // ─── 数据 ──────────────────────────────────────────────────────

    private static func engine() async throws -> any TranscriptionEngine {
        let provider = CohereProvider(root: modelRoot)
        guard await provider.installState(of: id) == .installed else {
            throw XCTSkip("\(id) not installed under \(provider.root.path)")
        }
        let engine = try await provider.load(id)
        _ = try await engine.transcribe(silence(1), options: .init(language: "en"), progress: nil, onSegment: nil)
        return engine
    }

    private static var modelRoot: URL? {
        if let path = ProcessInfo.processInfo.environment["AX_COHERE_ROOT"] { return URL(fileURLWithPath: path) }
        let sandbox = FileManager.default.homeDirectoryForCurrentUser.appending(
            path: "Library/Containers/com.argmax.whisperkit.WhisperAX/Data/Library/Application Support/WhisperAX/Models")
        return FileManager.default.fileExists(atPath: sandbox.path) ? sandbox : nil
    }

    private func clip(_ language: String) async throws -> [Float] {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = language == "zh"
            ? tests.appending(path: "AXCohereTests/Resources/zh_tingting.wav")
            : tests.appending(path: "../../../../Tests/WhisperKitTests/Resources/jfk.wav").standardizedFileURL
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "missing \(url.path)")
        return try await AudioDecoder.decode(url)
    }

    /// 片段之间插 0.3 s 静音，模拟说话间的自然停顿。
    static func repeated(_ clip: [Float], times: Int) -> [Float] {
        Array(repeating: clip + silence(0.3), count: times).flatMap { $0 }
    }

    /// 只比较字母数字（忽略标点、空格、大小写）的字符错误率。
    static func cer(_ hypothesis: String, _ reference: String) -> Double {
        let clean = { (s: String) in Array(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
        let (a, b) = (clean(hypothesis), clean(reference))
        var row = Array(0 ... b.count)
        for (i, ca) in a.enumerated() {
            var next = [i + 1]
            for (j, cb) in b.enumerated() {
                next.append(min(row[j + 1] + 1, next[j] + 1, row[j] + (ca == cb ? 0 : 1)))
            }
            row = next
        }
        return Double(row[b.count]) / Double(max(b.count, 1))
    }
}

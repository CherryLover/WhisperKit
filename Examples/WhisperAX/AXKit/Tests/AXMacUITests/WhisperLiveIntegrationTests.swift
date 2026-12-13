@testable import AXMacUI
import AXEngine
import AXWhisper
import XCTest

/// 真模型集成测试（默认跳过）：AX_WHISPER_ROOT 指向已装好 whisper-small 的下载根目录时运行。
///   TEST_RUNNER_AX_WHISPER_ROOT=<root> xcodebuild test …
/// 把 jfk.wav 按 1 秒一块喂给 LiveTranscriber，验证实时定稿 + 整段识别都能出字。
@MainActor
final class WhisperLiveIntegrationTests: XCTestCase {
    func testLiveTranscriberWithRealWhisper() async throws {
        let path = ProcessInfo.processInfo.environment["AX_WHISPER_ROOT"]
        try XCTSkipIf(path == nil, "set AX_WHISPER_ROOT to run")
        let provider = WhisperProvider(root: URL(fileURLWithPath: path!))
        let installed = await provider.installState(of: "whisper-small")
        XCTAssertEqual(installed, .installed)
        let engine = try await provider.load("whisper-small")

        let jfk = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../../Tests/WhisperKitTests/Resources/jfk.wav").standardizedFileURL
        let samples = try await AudioDecoder.decode(jfk)
        XCTAssertEqual(Double(samples.count) / Double(axSampleRate), 11, accuracy: 0.1)

        let live = LiveTranscriber(options: TranscribeOptions(language: "en"))
        live.engine = engine
        for start in stride(from: 0, to: samples.count, by: axSampleRate) {
            live.append(Array(samples[start..<min(start + axSampleRate, samples.count)]))
            await live.tick()
        }
        let liveText = TextJoin.join([live.confirmed.joinedText, live.hypothesis])
        print("[live] confirmed=\(live.confirmed.count) text=\(liveText)")
        XCTAssertTrue(liveText.localizedCaseInsensitiveContains("fellow Americans"))

        let final = try await live.finalPass(progress: { _ in }, onSegment: { _ in })
        print("[final] \(final.text)")
        XCTAssertTrue(final.text.localizedCaseInsensitiveContains("ask not what your country can do for you"))
        await engine.unload()
    }
}

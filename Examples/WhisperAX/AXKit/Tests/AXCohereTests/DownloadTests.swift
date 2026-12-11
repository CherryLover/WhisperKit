@testable import AXCohere
import AXEngine
import XCTest

// ┌──────────────────────────────────────────────────────────────────┐
// │ DownloadTests：真实下载（默认跳过，会占用网络与磁盘）                   │
// │                                                                  │
// │   AX_COHERE_DOWNLOAD=<model id> 时：download → installed            │
// │   xcodebuild 下用 TEST_RUNNER_AX_COHERE_DOWNLOAD=… 传入。             │
// └──────────────────────────────────────────────────────────────────┘

final class DownloadTests: XCTestCase {
    func testDownloadInstallsModel() async throws {
        guard let id = ProcessInfo.processInfo.environment["AX_COHERE_DOWNLOAD"] else {
            throw XCTSkip("set AX_COHERE_DOWNLOAD=<model id> to run")
        }
        let provider = CohereProvider()
        let seen = Progress()
        try await provider.download(id) { seen.record($0) }
        let state = await provider.installState(of: id)
        XCTAssertEqual(state, .installed)
        XCTAssertEqual(seen.values.last, 1)
        XCTAssertEqual(seen.values, seen.values.sorted(), "progress must be monotonic")
        print("COHERE|download|\(id)|updates=\(seen.values.count)")
    }

    func testUnknownModelIsRejected() async {
        let provider = CohereProvider()
        let state = await provider.installState(of: "nope")
        XCTAssertEqual(state, .notInstalled)
        do {
            _ = try await provider.load("nope")
            XCTFail("expected unknownModel")
        } catch {
            XCTAssertEqual(error.localizedDescription, EngineError.unknownModel("nope").localizedDescription)
        }
    }

    private final class Progress: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Double] = []
        var values: [Double] { lock.withLock { storage } }
        func record(_ value: Double) { lock.withLock { storage.append(value) } }
    }
}

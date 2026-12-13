@testable import AXMacUI
import AXEngine
import XCTest

// ┌──────────────────────────────────────────────────────────────────┐
// │ 批量队列：FileQueue 纯逻辑 + AppStore 真实流程                       │
// │ （真 WAV 文件 → AudioDecoder → 假引擎 → RecordStore 临时目录）         │
// └──────────────────────────────────────────────────────────────────┘

final class FileQueueTests: XCTestCase {
    private let a = URL(fileURLWithPath: "/x/a.wav")
    private let b = URL(fileURLWithPath: "/x/b.m4a")

    func testAddFiltersNonMediaAndRunsOneAtATime() {
        var queue = FileQueue()
        let added = queue.add([a, URL(fileURLWithPath: "/x/notes.txt"), b, URL(fileURLWithPath: "/x/clip.mov")])
        XCTAssertEqual(added.map(\.name), ["a.wav", "b.m4a", "clip.mov"])

        let first = queue.next()
        XCTAssertEqual(first?.name, "a.wav")
        XCTAssertNil(queue.next(), "已有 running 时不再出队")
        XCTAssertEqual(queue.waitingCount, 2)

        queue.finish(first!.id)
        XCTAssertEqual(queue.next()?.name, "b.m4a")
    }

    func testFailureStaysUntilRemoved() {
        var queue = FileQueue()
        queue.add([a, b])
        let first = queue.next()!
        queue.finish(first.id, failure: "boom")
        XCTAssertEqual(queue.items.first?.status, .failed("boom"))
        XCTAssertEqual(queue.next()?.name, "b.m4a", "失败项不阻塞后面的文件")
        queue.remove(first.id)
        XCTAssertEqual(queue.items.map(\.name), ["b.m4a"])
    }
}

// ─── AppStore 流程 ─────────────────────────────────────────────────

/// 文字 = "n<采样数>"；采样数等于 failOn 时抛错；slow 时先出一段再长睡（供取消用）。
final class FakeEngine: TranscriptionEngine, @unchecked Sendable {
    let descriptor = ModelDescriptor(id: "fake", displayName: "Fake", runtime: .coreML, summary: "",
                                     approxBytes: 1, badge: nil, languages: nil)
    var failOn: Int?
    var slow = false

    func transcribe(_ samples: [Float], options: TranscribeOptions, progress: (@Sendable (Double) -> Void)?,
                    onSegment: (@Sendable (TranscriptSegment) -> Void)?) async throws -> Transcript {
        if samples.count == failOn { throw EngineError.failed("bad file") }
        let segment = TranscriptSegment(start: 0, end: 1, text: "n\(samples.count)")
        onSegment?(segment)
        if slow { try await Task.sleep(for: .seconds(30)) }
        return Transcript(segments: [segment], language: "en")
    }

    func unload() async {}
}

final class FakeProvider: ModelProvider, @unchecked Sendable {
    let engine = FakeEngine()
    var installedIDs: Set<String>

    init(installed: Set<String> = ["fake"]) { installedIDs = installed }

    var models: [ModelDescriptor] {
        ["fake", "spare"].map { ModelDescriptor(id: $0, displayName: $0, runtime: .coreML, summary: "",
                                                approxBytes: 100, badge: nil, languages: nil) }
    }

    func installState(of id: String) async -> InstallState { installedIDs.contains(id) ? .installed : .notInstalled }
    func download(_ id: String, progress: @escaping @Sendable (Double) -> Void) async throws { installedIDs.insert(id) }
    func delete(_ id: String) async throws { installedIDs.remove(id) }
    func load(_ id: String) async throws -> any TranscriptionEngine { engine }
}

@MainActor
final class AppFlowTests: XCTestCase {
    private var dir: URL!
    private var provider: FakeProvider!
    private var app: AppStore!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "axflow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        UserDefaults.standard.removeObject(forKey: Prefs.selectedModel)
        UserDefaults.standard.removeObject(forKey: Prefs.keepAudio)
        provider = FakeProvider()
        app = AppStore(registry: ModelRegistry(providers: [provider]), store: RecordStore(root: dir.appending(path: "Records")))
        await app.boot()
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: Prefs.keepAudio)
        try? FileManager.default.removeItem(at: dir)
    }

    /// 写一个 n 个采样的 16kHz WAV。
    private func wav(_ name: String, _ count: Int) throws -> URL {
        let url = dir.appending(path: name)
        try Wav.encode([Float](repeating: 0.1, count: count)).write(to: url)
        return url
    }

    private func waitIdle(file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 where app.route == .working && app.work?.error == nil {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(app.route != .working || app.work?.error != nil, "队列没有跑完", file: file, line: line)
    }

    func testQueueMakesOneRecordPerFileInOrder() async throws {
        app.openFiles([try wav("a.wav", 16_000), try wav("b.wav", 32_000), dir.appending(path: "x.txt")])
        XCTAssertEqual(app.queue.items.count, 2, "txt 不入队")
        await waitIdle()

        XCTAssertEqual(app.records.map(\.title), ["b.wav", "a.wav"])
        XCTAssertEqual(app.records.map(\.text), ["n32000", "n16000"])
        XCTAssertTrue(app.queue.isEmpty)
        XCTAssertEqual(app.route, .record(app.records[0].id), "跑完停在最后一条")
        XCTAssertTrue(app.store.hasAudio(app.records[0].id))
    }

    func testCancelWaitingItemSkipsIt() async throws {
        app.openFiles([try wav("a.wav", 16_000), try wav("b.wav", 32_000)])
        app.cancel(app.queue.items[1].id)
        await waitIdle()
        XCTAssertEqual(app.records.map(\.title), ["a.wav"])
    }

    func testFailureIsKeptAndQueueContinues() async throws {
        provider.engine.failOn = 16_000
        app.openFiles([try wav("bad.wav", 16_000), try wav("good.wav", 32_000)])
        await waitIdle()
        XCTAssertEqual(app.records.map(\.title), ["good.wav"])
        XCTAssertEqual(app.queue.items.map(\.status), [.failed("bad file")])
        XCTAssertEqual(app.route, .record(app.records[0].id))
    }

    func testSingleFailureShowsErrorCardThenBackGoesHome() async throws {
        provider.engine.failOn = 16_000
        app.openFiles([try wav("bad.wav", 16_000)])
        await waitIdle()
        XCTAssertEqual(app.work?.error, "bad file")
        app.dismissWork()
        XCTAssertEqual(app.route, .home)
    }

    func testCancelRunningKeepsTextAlreadyRecognized() async throws {
        _ = try await app.registry.engine()  // 先加载完（含 1 s 静音预热），再让引擎变慢
        provider.engine.slow = true
        app.openFiles([try wav("long.wav", 48_000)])
        for _ in 0..<200 where app.work?.segments.isEmpty ?? true { try await Task.sleep(for: .milliseconds(25)) }
        app.cancel(try XCTUnwrap(app.queue.running?.id))
        await waitIdle()
        XCTAssertEqual(app.records.map(\.text), ["n48000"])
        XCTAssertTrue(app.queue.isEmpty)
    }

    func testKeepAudioOffSkipsWav() async throws {
        UserDefaults.standard.set(false, forKey: Prefs.keepAudio)
        app.openFiles([try wav("a.wav", 16_000)])
        await waitIdle()
        let record = try XCTUnwrap(app.records.first)
        XCTAssertFalse(app.store.hasAudio(record.id))
        XCTAssertEqual(record.text, "n16000")
    }

    func testRenameEditAndDeletePersistToDisk() async throws {
        app.openFiles([try wav("a.wav", 16_000)])
        await waitIdle()
        let id = try XCTUnwrap(app.records.first?.id)
        app.rename(id, to: "  周会  ")
        app.editSegment(id, index: 0, text: "改好的字")
        let saved = try XCTUnwrap(app.store.loadAll().first)
        XCTAssertEqual(saved.title, "周会")
        XCTAssertEqual(saved.text, "改好的字")
        app.delete(id)
        XCTAssertTrue(app.store.loadAll().isEmpty)
        XCTAssertEqual(app.route, .home)
    }

    func testDeletingSelectedModelFallsBackToAnotherInstalled() async {
        provider.installedIDs = ["fake", "spare"]
        await app.registry.refresh()
        app.registry.select("fake")
        await app.registry.delete("fake")
        XCTAssertEqual(app.registry.selected?.id, "spare")
        XCTAssertEqual(app.registry.usedBytes, 100)
    }

    func testPausedSessionDropsIncomingAudio() {
        let session = LiveSession(options: TranscribeOptions(), source: FileAudioSource(samples: []))
        session.receive([Float](repeating: 0, count: 100), 0.1)
        session.pause()
        session.receive([Float](repeating: 0, count: 100), 0.1)
        XCTAssertEqual(session.transcriber.samples.count, 100, "暂停期间不计入音频")
        session.resume()
        session.receive([Float](repeating: 0, count: 50), 0.1)
        XCTAssertEqual(session.transcriber.samples.count, 150)
    }
}

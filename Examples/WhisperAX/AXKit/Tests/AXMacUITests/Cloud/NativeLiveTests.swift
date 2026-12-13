@testable import AXMacUI
import AXEngine
import XCTest

// ┌──────────────────────────────────────────────────────────────────┐
// │ 实时策略分流 + 原生流式驱动 + 云端模型的选中 / 用量入账               │
// └──────────────────────────────────────────────────────────────────┘

/// 假的流：记下喂进来的采样数；每次 feed 回一条 partial，finish 回一条 final。
final class FakeStream: TranscriptionStream, @unchecked Sendable {
    let events: AsyncStream<StreamEvent>
    private let out: AsyncStream<StreamEvent>.Continuation
    private(set) var fed = 0
    private let lock = NSLock()

    init() { (events, out) = AsyncStream.makeStream(of: StreamEvent.self) }

    func feed(_ samples: [Float]) {
        let total = lock.withLock { fed += samples.count; return fed }
        out.yield(.partial("heard \(total)"))
    }

    func finish() async {
        out.yield(.final("done \(lock.withLock { fed })"))
        out.finish()
    }
}

final class FakeStreamingEngine: StreamingTranscriptionEngine, @unchecked Sendable {
    let descriptor = ModelDescriptor(id: "cloud", displayName: "Cloud", runtime: .cloud, summary: "", approxBytes: nil,
                                     badge: nil, languages: nil,
                                     capabilities: Capabilities(liveMode: .native, keyAccount: "k"))
    let stream = FakeStream()
    var openError: CloudError?

    func openStream(options: TranscribeOptions) async throws -> any TranscriptionStream {
        if let openError { throw openError }
        return stream
    }

    func transcribe(_ samples: [Float], options: TranscribeOptions, progress: (@Sendable (Double) -> Void)?,
                    onSegment: (@Sendable (TranscriptSegment) -> Void)?) async throws -> Transcript {
        Transcript(segments: [TranscriptSegment(start: 0, end: 1, text: "batch")], language: "en")
    }

    func unload() async {}
}

@MainActor
final class NativeLiveTests: XCTestCase {
    func testStrategyFollowsEngineCapability() {
        XCTAssertTrue(LiveStrategies.for(FakeStreamingEngine()) is NativeLive)
        XCTAssertTrue(LiveStrategies.for(FakeEngine()) is WindowedLive)
    }

    func testNativeLiveFeedsAllSamplesAndConfirmsFinal() async throws {
        let engine = FakeStreamingEngine()
        let live = LiveTranscriber(options: TranscribeOptions())
        let task = Task { await NativeLive(engine: engine).run(live) }
        live.append([Float](repeating: 0.1, count: 8000))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(live.hypothesis, "heard 8000")
        live.append([Float](repeating: 0.1, count: 3000))  // 停止前最后一块：靠「送完尾巴」送出去
        task.cancel()
        await task.value
        XCTAssertEqual(engine.stream.fed, 11000)
        XCTAssertEqual(live.confirmed.map(\.text), ["done 11000"])
        XCTAssertEqual(live.hypothesis, "")
        XCTAssertNil(live.liveError)
    }

    func testOpenFailureIsReportedNotThrown() async {
        let engine = FakeStreamingEngine()
        engine.openError = .paymentRequired
        let live = LiveTranscriber(options: TranscribeOptions())
        await NativeLive(engine: engine).run(live)
        XCTAssertEqual(live.liveError, .paymentRequired)
    }

    /// 云端模型 Key 出问题：保持选中（不自动换本地模型）。
    func testUnavailableCloudModelStaysSelected() async {
        let provider = StateProvider()
        let registry = ModelRegistry(providers: [provider])
        UserDefaults.standard.removeObject(forKey: Prefs.selectedModel)
        provider.state = .installed
        await registry.refresh()
        registry.select("cloud")
        XCTAssertEqual(registry.selected?.id, "cloud")
        provider.state = .unavailable(.invalidKey)
        await registry.refresh()
        XCTAssertEqual(registry.selected?.id, "cloud")
        provider.state = .needsSetup
        await registry.refresh()
        XCTAssertEqual(registry.selected?.id, "local", "Key 被移除后才换到其它可用模型")
        UserDefaults.standard.removeObject(forKey: Prefs.selectedModel)
    }

    func testAbsorbUpdatesRecordCost() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "cloud-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = AppStore(registry: ModelRegistry(providers: []), store: RecordStore(root: dir.appending(path: "R")),
                           ledger: UsageLedger(file: dir.appending(path: "usage.jsonl")), keys: MemorySecretStore())
        let record = Record(title: "t", duration: 1, source: .recording, language: nil, modelName: "Cloud", segments: [])
        app.insert(record, samples: [])
        app.absorb(UsageEvent(model: "m", kind: .live, source: .recording, recordID: record.id, audioSeconds: 1,
                              inputTokens: 25, outputTokens: 3, estimated: true, costUSD: 0.002, status: .success, billed: true))
        app.absorb(UsageEvent(model: "m", kind: .batch, source: .recording, recordID: record.id, audioSeconds: 1,
                              inputTokens: 25, outputTokens: 3, estimated: true, costUSD: 0.001, status: .success, billed: true))
        XCTAssertEqual(app.records.first?.cost ?? 0, 0.003, accuracy: 1e-12)
        XCTAssertEqual(app.costSoFar(record.id) ?? 0, 0.003, accuracy: 1e-12)
        XCTAssertNil(app.costSoFar(UUID()))
    }
}

/// 一个本地模型（恒可用）+ 一个状态可调的云端模型。
final class StateProvider: ModelProvider, @unchecked Sendable {
    var state: InstallState = .needsSetup

    var models: [ModelDescriptor] {
        [ModelDescriptor(id: "local", displayName: "L", runtime: .mlx, summary: "", approxBytes: 1, badge: nil, languages: nil),
         FakeStreamingEngine().descriptor]
    }

    func installState(of id: String) async -> InstallState { id == "local" ? .installed : state }
    func download(_ id: String, progress: @escaping @Sendable (Double) -> Void) async throws {}
    func delete(_ id: String) async throws {}
    func load(_ id: String) async throws -> any TranscriptionEngine { FakeStreamingEngine() }
}

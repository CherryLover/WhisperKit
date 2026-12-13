@testable import AXMacUI
import AXEngine
import AXGemini
import XCTest

// ┌──────────────────────────────────────────────────────────────────┐
// │ 云端界面背后的纯逻辑：能力标签 · 金额格式 · 确认弹窗流转 ·              │
// │ 改用本机模型 · 用量显示名 · 账本重建 · 试识别示例资源                   │
// └──────────────────────────────────────────────────────────────────┘

@MainActor
final class CloudUITests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appending(path: "cloudui-\(UUID().uuidString)")
        UserDefaults.standard.removeObject(forKey: Prefs.cloudConfirmed)
        UserDefaults.standard.removeObject(forKey: Prefs.selectedModel)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        UserDefaults.standard.removeObject(forKey: Prefs.cloudConfirmed)
        UserDefaults.standard.removeObject(forKey: Prefs.selectedModel)
    }

    private func makeApp(_ provider: StateProvider) -> AppStore {
        AppStore(registry: ModelRegistry(providers: [provider]), store: RecordStore(root: dir.appending(path: "R")),
                 ledger: UsageLedger(file: dir.appending(path: "usage.jsonl")), keys: MemorySecretStore())
    }

    // ─── 能力标签 ──────────────────────────────────────────────────

    func testGeminiTagsComeFromCapabilities() {
        let tags = CapabilityTags.tags(GeminiCatalog.descriptor)
        let kinds = Dictionary(uniqueKeysWithValues: tags.map { ($0.text, $0.kind) })
        XCTAssertEqual(kinds[L("Timestamps after polishing")], .partial, "实时没有时间戳 → 部分支持")
        XCTAssertEqual(kinds[L("Speakers ≤ %lld", 8)], .on)
        XCTAssertEqual(kinds[L("Works offline")], .off)
        XCTAssertEqual(kinds[L("Uploads audio")], .warn)
        XCTAssertEqual(kinds[L("Billed to your own API key")], .warn)
    }

    func testLocalTags() {
        let cohere = ModelDescriptor(id: "c", displayName: "C", runtime: .mlx, summary: "", approxBytes: 567_000_000, badge: nil,
                                     languages: nil, capabilities: Capabilities(timestamps: .coarse))
        let tags = CapabilityTags.tags(cohere)
        XCTAssertTrue(tags.contains { $0.text == L("Timestamps · coarse (chunks)") && $0.kind == .partial })
        XCTAssertTrue(tags.contains { $0.text == L("Speakers") && $0.kind == .off })
        XCTAssertTrue(tags.contains { $0.text == L("Stays on this Mac") && $0.kind == .on })
        XCTAssertFalse(tags.contains { $0.kind == .warn }, "本机模型没有橙色标签")
    }

    // ─── 金额 ──────────────────────────────────────────────────────

    func testMoneyFormat() {
        XCTAssertEqual(Money.text(0), "$0")
        XCTAssertEqual(Money.text(0.00078), "≈ $0.0008")
        XCTAssertEqual(Money.text(0.68), "≈ $0.68")
        XCTAssertEqual(Money.text(0.0038, approx: false), "$0.0038")
        // 15 秒示例 ≈ $0.0008（设计稿数字）
        XCTAssertEqual(Money.text(Money.estimate(15, rate: GeminiCatalog.pricing.batch)), "≈ $0.0008")
    }

    // ─── 确认弹窗 ──────────────────────────────────────────────────

    func testFirstUseGateOnlyForCloudAndOnceWhenRemembered() async {
        let provider = StateProvider()
        provider.state = .installed
        let app = makeApp(provider)
        await app.registry.refresh()
        app.registry.select("local")
        XCTAssertTrue(app.confirmCloud {}, "本机模型直通")

        app.registry.select("cloud")
        var ran = 0
        XCTAssertFalse(app.confirmCloud { ran += 1 })
        XCTAssertEqual(app.gate, .firstUse)
        app.passGate(remember: false)
        XCTAssertEqual(ran, 1)
        XCTAssertNil(app.gate)

        XCTAssertFalse(app.confirmCloud { ran += 1 }, "没勾不再提示：下次还问")
        app.passGate(remember: true)
        XCTAssertTrue(app.confirmCloud { ran += 1 }, "勾了之后直通")
        XCTAssertEqual(ran, 2)
    }

    /// 主窗口不在眼前（关了 / 最小化 / App 在后台，如 ⌥Space 快速录音）→ 独立浮窗；否则挂主窗口。
    func testGateHostPicksPanelUnlessMainWindowIsInFront() {
        XCTAssertEqual(GateHost.pick(mainShown: true, active: true), .sheet)
        XCTAssertEqual(GateHost.pick(mainShown: false, active: true), .panel, "主窗口关着：sheet 无处可挂")
        XCTAssertEqual(GateHost.pick(mainShown: true, active: false), .panel, "App 在后台：sheet 看不见")
        XCTAssertEqual(GateHost.pick(mainShown: false, active: false), .panel)
    }

    func testFirstUseGateGoesToPanelWhenMainWindowClosed() async {
        let provider = StateProvider()
        provider.state = .installed
        let app = makeApp(provider)
        await app.registry.refresh()
        app.registry.select("cloud")

        app.probeGateHost = { .panel }
        var ran = 0
        XCTAssertFalse(app.confirmCloud { ran += 1 }, "快速录音首次用云端：照样先问")
        XCTAssertEqual(app.gate, .firstUse)
        XCTAssertEqual(app.gateHost, .panel)
        app.passGate()
        XCTAssertEqual(ran, 1)
        XCTAssertNil(app.gate)

        app.probeGateHost = { .sheet }
        XCTAssertFalse(app.confirmCloud { ran += 1 })
        XCTAssertEqual(app.gateHost, .sheet, "每次提问时重新判断")
        app.closeGate()
        XCTAssertEqual(ran, 1, "取消就不执行")
    }

    func testPassGateLocallySwitchesModelThenContinues() async {
        let provider = StateProvider()
        provider.state = .installed
        let app = makeApp(provider)
        await app.registry.refresh()
        app.registry.select("cloud")
        var ran = false
        _ = app.confirmCloud { ran = true }
        app.passGateLocally()
        XCTAssertEqual(app.registry.selected?.id, "local", "用户点了才换")
        XCTAssertTrue(ran)
    }

    func testUseLocalModelOpensPickerWhenNoneInstalled() async {
        let empty = AppStore(registry: ModelRegistry(providers: []), store: RecordStore(root: dir.appending(path: "E")),
                             ledger: UsageLedger(file: dir.appending(path: "e.jsonl")), keys: MemorySecretStore())
        XCTAssertFalse(empty.useLocalModel())
        XCTAssertEqual(empty.sheet, .models)
    }

    // ─── 用量显示 ──────────────────────────────────────────────────

    func testUsageNamesAndLabels() {
        let app = AppStore(registry: ModelRegistry(providers: [GeminiProvider(keys: MemorySecretStore())]),
                           store: RecordStore(root: dir.appending(path: "R")),
                           ledger: UsageLedger(file: dir.appending(path: "usage.jsonl")), keys: MemorySecretStore())
        XCTAssertEqual(app.usageModelName("gemini-transcribe-live-1"), "Gemini Live 1")
        XCTAssertEqual(app.usageModelName("gemini-transcribe-1"), "Gemini Transcribe 1")
        let id = UUID()
        UsageLabels.set(id, L("Sample: %@", "x"))
        XCTAssertEqual(app.usageTitle(id), L("Sample: %@", "x"))
        XCTAssertEqual(app.usageTitle(UUID()), L("No matching record"))
        let live = UsageEvent(model: "gemini-transcribe-live-1", kind: .live, source: .recording, recordID: nil, audioSeconds: 1,
                              inputTokens: 1, outputTokens: 1, estimated: false, costUSD: 0, status: .success, billed: true)
        XCTAssertEqual(app.usageRate(live)?.inputPerMillion, 2.5)
    }

    func testLedgerRebuildDropsBadLines() throws {
        let file = dir.appending(path: "usage.jsonl")
        let ledger = UsageLedger(file: file)
        ledger.append(UsageEvent(model: "m", kind: .batch, source: .test, recordID: nil, audioSeconds: 1, inputTokens: 1,
                                 outputTokens: 1, estimated: true, costUSD: 0.001, status: .success, billed: true))
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not json\n".utf8))
        try handle.close()
        ledger.load()
        XCTAssertEqual(ledger.unreadable, 1)
        ledger.rebuild()
        ledger.load()
        XCTAssertEqual(ledger.unreadable, 0)
        XCTAssertEqual(ledger.events.count, 1)
        XCTAssertTrue(ledger.loaded)
    }

    // ─── 试识别示例 ────────────────────────────────────────────────

    func testTrialSamplesAreBundledAndDecodable() async throws {
        for sample in TrialSample.all {
            let url = try XCTUnwrap(sample.url, sample.id)
            let samples = try await AudioDecoder.decode(url)
            XCTAssertEqual(Double(samples.count) / Double(axSampleRate), sample.seconds, accuracy: 0.6, sample.id)
        }
    }
}

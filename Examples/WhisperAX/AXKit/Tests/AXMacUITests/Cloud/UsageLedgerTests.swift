@testable import AXMacUI
import AXEngine
import XCTest

// ┌──────────────────────────────────────────────────────────────────┐
// │ 用量账本：JSON Lines 读写 · 坏行容错 · 汇总 / 区间 / 每记录花费 · CSV │
// │ 记录：旧 record.json（没有云端字段）照常读出                           │
// └──────────────────────────────────────────────────────────────────┘

@MainActor
final class UsageLedgerTests: XCTestCase {
    private var file: URL!

    override func setUp() {
        file = FileManager.default.temporaryDirectory.appending(path: "ledger-\(UUID().uuidString)/usage.jsonl")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    private func event(_ model: String = "gemini-transcribe-1", at: Date = Date(), record: UUID? = nil,
                       seconds: Double = 60, cost: Double = 0.01, failed: Bool = false) -> UsageEvent {
        UsageEvent(at: at, model: model, kind: model.contains("live") ? .live : .batch, source: .recording,
                   recordID: record, audioSeconds: seconds, inputTokens: 1500, outputTokens: 175, estimated: true,
                   costUSD: failed ? 0 : cost, status: failed ? .failed : .success, billed: !failed,
                   errorCode: failed ? "RESOURCE_EXHAUSTED" : nil)
    }

    func testAppendPersistsAndReloadsSkippingBadLines() throws {
        let ledger = UsageLedger(file: file)
        let a = event(), b = event(failed: true)
        ledger.append(a)
        ledger.append(b)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{not json\n".utf8))
        try handle.close()
        ledger.append(event())

        let reloaded = UsageLedger(file: file)
        reloaded.load()
        XCTAssertEqual(reloaded.events.count, 3)
        XCTAssertEqual(reloaded.events.first?.id, a.id)  // 时间按 ISO 8601 存到秒
        XCTAssertEqual(reloaded.events[1].errorCode, b.errorCode)
        XCTAssertEqual(reloaded.unreadable, 1)
        reloaded.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testSummaryIntervalAndRecordCost() {
        let ledger = UsageLedger(file: file)
        let record = UUID()
        let old = Date(timeIntervalSinceNow: -40 * 86400)
        ledger.append(event("gemini-transcribe-live-1", record: record, cost: 0.0076))
        ledger.append(event(record: record, cost: 0.0038))
        ledger.append(event(failed: true))
        ledger.append(event(at: old, cost: 1))

        let all = ledger.summary()
        XCTAssertEqual(all.requests, 4)
        XCTAssertEqual(all.failed, 1)
        XCTAssertEqual(all.failedUnbilled, 1)
        XCTAssertEqual(all.costUSD, 1.0114, accuracy: 1e-9)
        XCTAssertEqual(all.audioSeconds, 180)  // 失败未计费的不算时长
        XCTAssertEqual(all.byModel["gemini-transcribe-live-1"]?.costUSD ?? 0, 0.0076, accuracy: 1e-9)

        let recent = ledger.summary(in: DateInterval(start: Date(timeIntervalSinceNow: -86400), end: Date()))
        XCTAssertEqual(recent.requests, 3)
        XCTAssertEqual(recent.costUSD, 0.0114, accuracy: 1e-9)
        XCTAssertEqual(ledger.cost(for: record), 0.0114, accuracy: 1e-9)
        XCTAssertEqual(all.byDay.count, 2)
    }

    func testCSV() {
        let csv = UsageSummary.csv([event(record: UUID(), cost: 0.0038), event(failed: true)])
        let lines = csv.split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(String(lines[0]), UsageSummary.csvHeader)
        XCTAssertTrue(lines[1].contains(",0.003800,success,true,"))
        XCTAssertTrue(lines[2].hasSuffix(",failed,false,RESOURCE_EXHAUSTED"))
    }

    /// 旧版 record.json 没有 modelID / runtime / cost / notes，也没有 segment.speaker。
    func testOldRecordJSONStillDecodes() throws {
        let json = """
        {"id":"\(UUID().uuidString)","title":"t","createdAt":"2026-12-01T00:00:00Z","duration":3,"source":"recording",
         "modelName":"Cohere","segments":[{"start":0,"end":1,"text":"hi"}]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(Record.self, from: Data(json.utf8))
        XCTAssertNil(record.cost)
        XCTAssertNil(record.modelID)
        XCTAssertNil(record.segments[0].speaker)
    }
}

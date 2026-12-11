@testable import AXMacUI
import AXEngine
import XCTest

final class RecordStoreTests: XCTestCase {
    private var root: URL!
    private var store: RecordStore!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appending(path: "axtests-\(UUID().uuidString)")
        store = RecordStore(root: root)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func make(_ title: String, _ text: String, ago: Double = 0) -> Record {
        Record(title: title, createdAt: Date().addingTimeInterval(-ago), duration: 1, source: .recording,
               language: "zh", modelName: "m", segments: [.init(start: 0, end: 1, text: text)])
    }

    func testSaveLoadRoundTripWithAudio() throws {
        var record = make("一", "你好世界")
        record.upload = UploadReport(channels: [.init(kind: .text, ok: false, detail: "timeout")])
        let samples: [Float] = [0, 0.5, -0.5, 1, -1]
        try store.save(record, samples: samples)

        let loaded = store.loadAll()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].id, record.id)
        XCTAssertEqual(loaded[0].segments, record.segments)
        XCTAssertTrue(loaded[0].uploadFailed)
        XCTAssertTrue(store.hasAudio(record.id))
        zip(store.samples(record.id), samples).forEach { XCTAssertEqual($0, $1, accuracy: 0.001) }
    }

    func testLoadAllNewestFirstAndDelete() throws {
        let old = make("old", "a", ago: 100)
        let new = make("new", "b")
        try store.save(old)
        try store.save(new)
        XCTAssertEqual(store.loadAll().map(\.title), ["new", "old"])
        XCTAssertFalse(store.hasAudio(new.id))

        try store.delete(old.id)
        XCTAssertEqual(store.loadAll().map(\.title), ["new"])
    }

    func testSearchMatchesBodyNotOnlyTitle() {
        let records = [make("周会", "讨论上线计划"), make("Interview", "talked about pricing")]
        XCTAssertEqual(records.matching("上线").map(\.title), ["周会"])
        XCTAssertEqual(records.matching("PRICING").map(\.title), ["Interview"])
        XCTAssertEqual(records.matching("  ").count, 2)
    }

    func testGroupingByDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_765_454_400) // 2025-12-11 12:00 UTC，周四
        let records = [0.0, 86_400, 2 * 86_400, 30 * 86_400].map { ago in
            Record(title: "\(ago)", createdAt: now.addingTimeInterval(-ago), duration: 1, source: .file,
                   language: nil, modelName: "m", segments: [])
        }
        let groups = records.grouped(now: now, calendar: calendar)
        XCTAssertEqual(groups.map(\.0), [.today, .yesterday, .thisWeek, .earlier])
    }

    func testTitleTakesFirstSentenceOrFileName() {
        let segments: [TranscriptSegment] = [.init(start: 0, end: 1, text: "第一句话。第二句话。")]
        XCTAssertEqual(Record.title(source: .recording, fileName: nil, segments: segments), "第一句话")
        XCTAssertEqual(Record.title(source: .file, fileName: "a.mp3", segments: segments), "a.mp3")
    }
}

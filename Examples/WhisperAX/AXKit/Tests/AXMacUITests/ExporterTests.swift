@testable import AXMacUI
import AXEngine
import XCTest

final class ExporterTests: XCTestCase {
    private let segments: [TranscriptSegment] = [
        .init(start: 0, end: 2.5, text: " Hello there."),
        .init(start: 2.5, end: 3661.042, text: " General Kenobi."),
    ]

    private var record: Record {
        Record(title: "Demo", duration: 3661, source: .file, language: "en", modelName: "m", segments: segments)
    }

    func testStampFormats() {
        XCTAssertEqual(Exporter.stamp(0, ","), "00:00:00,000")
        XCTAssertEqual(Exporter.stamp(3661.042, ","), "01:01:01,042")
        XCTAssertEqual(Exporter.stamp(59.9996, "."), "00:01:00.000")
    }

    func testSRT() {
        let expected = """
        1
        00:00:00,000 --> 00:00:02,500
        Hello there.

        2
        00:00:02,500 --> 01:01:01,042
        General Kenobi.

        """
        XCTAssertEqual(Exporter.srt(segments), expected)
    }

    func testVTT() {
        let expected = """
        WEBVTT

        00:00:00.000 --> 00:00:02.500
        Hello there.

        00:00:02.500 --> 01:01:01.042
        General Kenobi.

        """
        XCTAssertEqual(Exporter.vtt(segments), expected)
    }

    func testTextWithAndWithoutTimestamps() {
        XCTAssertEqual(Exporter.txt(segments, timestamps: false), "Hello there. General Kenobi.\n")
        XCTAssertEqual(Exporter.txt(segments, timestamps: true), "[00:00] Hello there.\n[00:02] General Kenobi.\n")
    }

    func testMarkdownHasTitle() {
        let md = Exporter.render(record, as: .md, timestamps: false)
        XCTAssertEqual(md, "# Demo\n\nHello there. General Kenobi.\n")
    }

    func testJoinKeepsCJKTight() {
        XCTAssertEqual(TextJoin.join(["你好，", " 世界。", " OK then", "fine"]), "你好，世界。OK then fine")
    }
}

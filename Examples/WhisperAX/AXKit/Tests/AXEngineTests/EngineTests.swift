@testable import AXEngine
import XCTest

final class EngineTests: XCTestCase {
    func testTranscriptTextJoinsSegments() {
        let t = Transcript(segments: [.init(start: 0, end: 1, text: "你好"), .init(start: 1, end: 2, text: "世界")], language: "zh")
        XCTAssertEqual(t.text, "你好世界")
    }
}

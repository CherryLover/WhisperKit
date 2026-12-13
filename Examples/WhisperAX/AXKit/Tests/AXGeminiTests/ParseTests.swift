@testable import AXGemini
import AXEngine
import XCTest

/// Interaction JSON → 文字 / 词 / 用量 → 分段（UTF-8 字节偏移、无偏移定位、智能整理估时）。
final class ParseTests: XCTestCase {
    func testParsesWordsUsageAndByteRanges() {
        let r = GeminiParse.interaction(Fixtures.object(Fixtures.chineseWords))
        XCTAssertEqual(r.status, "completed")
        XCTAssertEqual(r.text, "你好，世界。今天天气很好。")
        XCTAssertEqual(r.words.count, 5)
        XCTAssertEqual(r.words[1].range, 9 ..< 15)
        XCTAssertEqual(r.words[1].start ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(r.tokens?.input, 55)
        XCTAssertEqual(r.tokens?.output, 12)
    }

    func testChineseByteOffsetsSplitAtSentenceAndSpeaker() {
        let r = GeminiParse.interaction(Fixtures.object(Fixtures.chineseWords))
        let (segments, estimated) = Segmenter.segments(text: r.text, words: r.words, duration: 3)
        XCTAssertFalse(estimated)
        XCTAssertEqual(segments.map(\.text), ["你好，世界。", "今天天气很好。"])
        XCTAssertEqual(segments[0].start, 0.1, accuracy: 1e-9)
        XCTAssertEqual(segments[0].end, 0.9, accuracy: 1e-9)
        XCTAssertEqual(segments[1].start, 1.2, accuracy: 1e-9)
        XCTAssertEqual(segments[1].speaker, "spk:1")
        XCTAssertEqual(segments.map(\.text).joined(), r.text)
        XCTAssertEqual(Segmenter.language(r.words), "zh")
    }

    /// 偏移落在多字节字符中间也不能崩，切出来的是合法字符串。
    func testMisalignedOffsetsAreSafe() {
        let words = [WordInfo(text: "你", start: 0, end: 0.2, range: 1 ..< 4), WordInfo(text: "好", start: 0.3, end: 0.5, range: 4 ..< 99)]
        let (segments, _) = Segmenter.segments(text: "你好", words: words, duration: 1)
        XCTAssertFalse(segments.isEmpty)
    }

    func testDocSampleWithoutIndexesLocatesWords() {
        let r = GeminiParse.interaction(Fixtures.object(Fixtures.docSample))
        let (segments, estimated) = Segmenter.segments(text: r.text, words: r.words, duration: 1)
        XCTAssertFalse(estimated)
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0].text, "Hello world")
        XCTAssertEqual(segments[0].end, 0.8, accuracy: 1e-9)
        XCTAssertNil(r.tokens)
        XCTAssertEqual(Segmenter.language(r.words), "en")
    }

    func testPauseSplitsEnglish() {
        let words = [WordInfo(text: "one", start: 0, end: 0.3), WordInfo(text: "two", start: 2.0, end: 2.3)]
        let (segments, _) = Segmenter.segments(text: "one two", words: words, duration: 3)
        XCTAssertEqual(segments.map(\.text), ["one", "two"])
    }

    func testSmartModeEstimatesTimesBySentence() {
        let r = GeminiParse.interaction(Fixtures.object(Fixtures.smart))
        let (segments, estimated) = Segmenter.segments(text: r.text, words: r.words, duration: 13)
        XCTAssertTrue(estimated)
        XCTAssertEqual(segments.map(\.text), ["第一句。", "第二句话更长一些。"])
        XCTAssertEqual(segments[0].start, 0)
        XCTAssertEqual(segments.last!.end, 13, accuracy: 1e-6)
        XCTAssertLessThan(segments[0].end, segments[1].end)
    }

    func testOffsetFormats() {
        XCTAssertEqual(GeminiParse.seconds("0.100s"), 0.1)
        XCTAssertEqual(GeminiParse.seconds(2.5), 2.5)
        XCTAssertEqual(GeminiParse.seconds(["seconds": 1, "nanos": 500_000_000]), 1.5)
        XCTAssertNil(GeminiParse.seconds(nil))
    }

    func testLanguageMapping() {
        XCTAssertEqual(GeminiCatalog.languageCodes("zh"), ["cmn-Hans-CN"])
        XCTAssertEqual(GeminiCatalog.languageCodes(nil), [])
        XCTAssertEqual(GeminiCatalog.languageCodes("xx"), ["xx"])
        XCTAssertEqual(GeminiCatalog.appLanguage("cmn-Hans-CN"), "zh")
        XCTAssertEqual(GeminiCatalog.appLanguage("en"), "en")
        XCTAssertEqual(GeminiCatalog.appLanguage("fr-CA"), "fr")
    }
}

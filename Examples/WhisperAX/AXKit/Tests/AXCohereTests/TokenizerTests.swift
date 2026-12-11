@testable import AXCohere
import XCTest

// ┌──────────────────────────────────────────────────────────────────┐
// │ TokenizerTests：解码结果对照 HF tokenizers（无需模型权重）            │
// │ mini_tokenizer.json 是真 tokenizer.json 中测试用到的那几十个 piece。  │
// └──────────────────────────────────────────────────────────────────┘

final class TokenizerTests: XCTestCase {
    private let tokenizer = try! CohereTokenizer(url: Fixtures.resource("mini_tokenizer.json"))

    func testDecodeMatchesReference() {
        for case_ in Fixtures.reference.tokenizer {
            XCTAssertEqual(tokenizer.decode(case_.ids), case_.text, "ids \(case_.ids)")
        }
    }

    func testSpecialTokenLookup() {
        XCTAssertEqual(tokenizer.id(of: "<|en|>"), 62)
        XCTAssertEqual(tokenizer.id(of: "<|zh|>"), 50)
        XCTAssertEqual(tokenizer.id(of: "<|verbatim|>"), 221)
        XCTAssertEqual(tokenizer.id(of: "\u{2581}"), 13764)
        XCTAssertNil(tokenizer.id(of: "<|klingon|>"))
    }

    func testEmptyDecode() {
        XCTAssertEqual(tokenizer.decode([]), "")
        XCTAssertEqual(tokenizer.decode([3, 4]), "")
    }
}

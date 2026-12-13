@testable import AXMacUI
import XCTest

/// 源码里每个 L("…") 都必须在编译后的 zh-Hans 表里有译文。
final class LocalizationTests: XCTestCase {
    private var sourceKeys: Set<String> {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/AXMacUI")
        let regex = try! NSRegularExpression(pattern: #"\bL\("((?:[^"\\]|\\.)*)""#)
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        return Set(files.flatMap { url -> [String] in
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range(at: 1), in: text).map { String(text[$0]) }
            }
        })
    }

    func testEveryKeyHasChineseTranslation() throws {
        let path = try XCTUnwrap(Bundle.module.path(forResource: "Localizable", ofType: "strings",
                                                    inDirectory: nil, forLocalization: "zh-Hans"))
        let table = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
        let keys = sourceKeys
        XCTAssertGreaterThan(keys.count, 50)
        let missing = keys.filter { table[$0] == nil || (table[$0] == $0 && !Self.sameInBoth.contains($0)) }
        XCTAssertEqual(missing.sorted(), [])
        XCTAssertEqual(table["Copy all"], "复制全文")
    }

    /// 中英文写法相同的 key。
    private static let sameInBoth: Set<String> = ["GPU", "Markdown", "Google AI Studio ↗"]
}

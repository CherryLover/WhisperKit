import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ GeminiResponse：Interaction JSON ─► 文字 + 词 + 用量 ─► 分段          │
// │                                                                  │
// │ {"id","status","steps":[{"type":"model_output","content":[         │
// │    {"type":"text","text":"…","annotations":[{"type":"word_info",   │
// │      "text","speaker","language_code","start_offset":"0.100s",      │
// │      "end_offset","start_index","end_index"}]}]}],                  │
// │  "usage":{"total_input_tokens","total_output_tokens"}}              │
// │                                                                  │
// │ start_index / end_index 是 content.text 的 UTF-8 字节偏移（不是字符）。│
// │ 分段：词按「句末标点 / 停顿 ≥ 1 s / 换说话人 / 段长 ≥ 20 s」切开，     │
// │ 段文字直接从全文按字节切，标点与空格原样保留。                        │
// │ 没有词级时间（智能整理）：按句切，时间按字节数均分估算。               │
// └──────────────────────────────────────────────────────────────────┘

struct WordInfo: Equatable, Sendable {
    var text: String
    var speaker: String?
    var language: String?
    var start: Double?
    var end: Double?
    /// content.text 里的 UTF-8 字节范围。
    var range: Range<Int>?
}

struct InteractionResult: Equatable, Sendable {
    var id: String?
    var status: String?
    var text = ""
    var words: [WordInfo] = []
    var tokens: (input: Int, output: Int)?

    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.status == b.status && a.text == b.text && a.words == b.words
            && a.tokens?.input == b.tokens?.input && a.tokens?.output == b.tokens?.output
    }

    var isRunning: Bool { status == "in_progress" }
    var isFailed: Bool { ["failed", "cancelled", "incomplete"].contains(status ?? "") }
}

// ─── 解析 ──────────────────────────────────────────────────────────

enum GeminiParse {
    static func interaction(_ object: [String: Any]) -> InteractionResult {
        var result = InteractionResult(id: object["id"] as? String, status: object["status"] as? String)
        let steps = object["steps"] as? [[String: Any]] ?? []
        let contents = steps.flatMap { $0["content"] as? [[String: Any]] ?? [] } + (object["outputs"] as? [[String: Any]] ?? [])
        for content in contents where content["type"] as? String == "text" {
            let offset = result.text.utf8.count
            result.text += content["text"] as? String ?? ""
            let notes = content["annotations"] as? [[String: Any]] ?? []
            result.words += notes.compactMap { word($0, shift: offset) }
        }
        result.tokens = tokens(object["usage"] as? [String: Any])
        return result
    }

    static func word(_ note: [String: Any], shift: Int) -> WordInfo? {
        guard note["type"] as? String == "word_info" else { return nil }
        let lo = int(note["start_index"]), hi = int(note["end_index"])
        return WordInfo(text: note["text"] as? String ?? "", speaker: note["speaker"] as? String,
                        language: note["language_code"] as? String,
                        start: seconds(note["start_offset"]), end: seconds(note["end_offset"]),
                        range: lo.flatMap { lo in hi.map { (lo + shift) ..< max(lo, $0) + shift } })
    }

    static func tokens(_ usage: [String: Any]?) -> (input: Int, output: Int)? {
        guard let usage, let input = int(usage["total_input_tokens"]) else { return nil }
        return (input, int(usage["total_output_tokens"]) ?? 0)
    }

    /// "0.100s" / 0.1 / {"seconds":1,"nanos":…} → 秒。
    static func seconds(_ value: Any?) -> Double? {
        if let text = value as? String { return Duration.seconds(text) }
        if let number = value as? Double { return number }
        guard let parts = value as? [String: Any] else { return nil }
        return Double(int(parts["seconds"]) ?? 0) + Double(int(parts["nanos"]) ?? 0) / 1e9
    }

    static func int(_ value: Any?) -> Int? {
        (value as? Int) ?? (value as? String).flatMap(Int.init)
    }
}

// ─── 分段 ──────────────────────────────────────────────────────────

enum Segmenter {
    static let terminators: Set<Character> = ["。", "！", "？", ".", "!", "?", "；", ";", "\n"]
    static let pause = 1.0
    static let maxSpan = 20.0

    /// 文字 + 词 → 分段；第二个值 = 时间是否估算的。
    static func segments(text: String, words: [WordInfo], duration: Double) -> ([TranscriptSegment], Bool) {
        let bytes = Array(text.utf8)
        let located = locate(words, in: bytes)
        guard located.contains(where: { $0.start != nil }) else {
            return (estimated(bytes, units: located, duration: duration), true)
        }
        return (timed(bytes, words: fillTimes(located)), false)
    }

    /// 给每个词定位字节范围：有 start/end_index 用之，否则从游标往后找词文字。
    static func locate(_ words: [WordInfo], in bytes: [UInt8]) -> [WordInfo] {
        var cursor = 0
        return words.map { word in
            var word = word
            let found = word.range ?? find(Array(word.text.utf8), in: bytes, from: cursor)
            word.range = found.map { max(0, min($0.lowerBound, bytes.count)) ..< max(0, min($0.upperBound, bytes.count)) }
            cursor = word.range?.upperBound ?? cursor
            return word
        }
    }

    static func find(_ needle: [UInt8], in bytes: [UInt8], from start: Int) -> Range<Int>? {
        guard !needle.isEmpty, start + needle.count <= bytes.count else { return nil }
        for i in start ... bytes.count - needle.count where bytes[i ..< i + needle.count].elementsEqual(needle) {
            return i ..< i + needle.count
        }
        return nil
    }

    /// 缺时间的词沿用前一个词的结束时间（极少见，防御用）。
    static func fillTimes(_ words: [WordInfo]) -> [WordInfo] {
        var last = 0.0
        return words.map { word in
            var word = word
            word.start = word.start ?? last
            word.end = max(word.end ?? word.start!, word.start!)
            last = word.end!
            return word
        }
    }

    // ─── 有词级时间 ────────────────────────────────────────────────

    static func timed(_ bytes: [UInt8], words: [WordInfo]) -> [TranscriptSegment] {
        var segments: [TranscriptSegment] = []
        var first = 0
        var cutAt = 0
        for i in words.indices {
            let next = i + 1 < words.count ? words[i + 1] : nil
            guard next == nil || breaks(after: words[i], next: next!, first: words[first], bytes: bytes) else { continue }
            let end = next?.range?.lowerBound ?? bytes.count
            let text = slice(bytes, cutAt ..< max(cutAt, end))
            if !text.isEmpty {
                segments.append(TranscriptSegment(start: words[first].start!, end: words[i].end!, text: text,
                                                  speaker: words[first].speaker))
            }
            first = i + 1
            cutAt = max(cutAt, end)
        }
        return segments
    }

    static func breaks(after word: WordInfo, next: WordInfo, first: WordInfo, bytes: [UInt8]) -> Bool {
        let gap = slice(bytes, (word.range?.upperBound ?? 0) ..< max(word.range?.upperBound ?? 0, next.range?.lowerBound ?? 0))
        let punctuated = gap.contains { terminators.contains($0) } || word.text.last.map(terminators.contains) == true
        return punctuated || next.start! - word.end! >= pause || next.speaker != word.speaker
            || next.start! - first.start! >= maxSpan
    }

    // ─── 没有词级时间 ──────────────────────────────────────────────

    /// 单元 = 带字节范围的 word_info（无时间的整段标注），否则按句切；时间按字节数均分。
    static func estimated(_ bytes: [UInt8], units: [WordInfo], duration: Double) -> [TranscriptSegment] {
        let spans = units.compactMap { u in u.range.map { ($0, u.speaker) } }
        let pieces = spans.isEmpty ? sentences(bytes).map { ($0, String?.none) } : spans
        let total = Double(max(1, pieces.reduce(0) { $0 + $1.0.count }))
        var clock = 0.0
        return pieces.compactMap { range, speaker in
            let length = duration * Double(range.count) / total
            defer { clock += length }
            let text = slice(bytes, range)
            return text.isEmpty ? nil : TranscriptSegment(start: clock, end: clock + length, text: text, speaker: speaker)
        }
    }

    /// 在句末标点之后切开（字节范围）。
    static func sentences(_ bytes: [UInt8]) -> [Range<Int>] {
        let text = String(decoding: bytes, as: UTF8.self)
        var ranges: [Range<Int>] = []
        var start = 0
        var offset = 0
        for ch in text {
            offset += ch.utf8.count
            if terminators.contains(ch) { ranges.append(start ..< offset); start = offset }
        }
        if start < bytes.count { ranges.append(start ..< bytes.count) }
        return ranges
    }

    static func slice(_ bytes: [UInt8], _ range: Range<Int>) -> String {
        let r = max(0, min(range.lowerBound, bytes.count)) ..< max(0, min(range.upperBound, bytes.count))
        return String(decoding: bytes[r], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 各词语言的多数 → App 语言码。
    static func language(_ words: [WordInfo]) -> String? {
        let codes = words.compactMap { GeminiCatalog.appLanguage($0.language) }
        return Dictionary(codes.map { ($0, 1) }, uniquingKeysWith: +).max { $0.value < $1.value }?.key
    }
}

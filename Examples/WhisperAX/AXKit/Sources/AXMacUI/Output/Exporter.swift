import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ Exporter：Record ──► txt / md / srt / vtt / wav 的字节               │
// │                                                                  │
// │ 纯函数。字幕格式（srt / vtt）天然带时间轴，「包含时间戳」只影响        │
// │ txt 与 md；wav 直接取存档音频。                                     │
// └──────────────────────────────────────────────────────────────────┘

enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case txt, md, srt, vtt, wav

    var id: String { rawValue }
    var fileExtension: String { rawValue }

    var title: String {
        switch self {
        case .txt: L("Plain text")
        case .md: L("Markdown")
        case .srt: L("Subtitles")
        case .vtt: L("Web subtitles")
        case .wav: L("Original audio")
        }
    }
}

enum Exporter {
    /// 文本类格式的内容；wav 由调用方从 RecordStore 取音频。
    static func render(_ record: Record, as format: ExportFormat, timestamps: Bool) -> String {
        switch format {
        case .txt: txt(record.segments, timestamps: timestamps)
        case .md: markdown(record, timestamps: timestamps)
        case .srt: srt(record.segments)
        case .vtt: vtt(record.segments)
        case .wav: ""
        }
    }

    // ─── 文本 ──────────────────────────────────────────────────────

    static func txt(_ segments: [TranscriptSegment], timestamps: Bool) -> String {
        guard timestamps else { return segments.joinedText + "\n" }
        return segments.map { "[\(Format.clock($0.start))] \(clean($0.text))" }.joined(separator: "\n") + "\n"
    }

    static func markdown(_ record: Record, timestamps: Bool) -> String {
        let body = timestamps
            ? record.segments.map { "**\(Format.clock($0.start))** \(clean($0.text))" }.joined(separator: "\n\n")
            : record.segments.joinedText
        return "# \(record.title)\n\n\(body)\n"
    }

    // ─── 字幕 ──────────────────────────────────────────────────────

    static func srt(_ segments: [TranscriptSegment]) -> String {
        segments.enumerated().map { i, s in
            "\(i + 1)\n\(stamp(s.start, ",")) --> \(stamp(s.end, ","))\n\(clean(s.text))\n"
        }.joined(separator: "\n")
    }

    static func vtt(_ segments: [TranscriptSegment]) -> String {
        "WEBVTT\n\n" + segments.map { s in
            "\(stamp(s.start, ".")) --> \(stamp(s.end, "."))\n\(clean(s.text))\n"
        }.joined(separator: "\n")
    }

    /// 字幕时间戳：HH:MM:SS,mmm（srt）或 HH:MM:SS.mmm（vtt）。
    static func stamp(_ seconds: Double, _ separator: String) -> String {
        let ms = max(0, Int((seconds * 1000).rounded()))
        let (h, m, s, f) = (ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
        return String(format: "%02d:%02d:%02d%@%03d", h, m, s, separator, f)
    }

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

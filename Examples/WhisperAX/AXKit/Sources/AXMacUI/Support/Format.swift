import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ Format：时间、体积、语言名等纯展示格式。无状态，全部可单测。         │
// └──────────────────────────────────────────────────────────────────┘

enum Format {
    /// 65.4 → "01:05"（compact: "1:05"）；超过一小时 → "1:01:05"。
    static func clock(_ seconds: Double, compact: Bool = false) -> String {
        let total = max(0, Int(seconds))
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: compact ? "%d:%02d" : "%02d:%02d", m, s)
    }

    /// 72 → "1 分 12 秒" / "1 min 12 sec"。与 clock 同一取整规则（截断），两处显示永不打架。
    static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return total >= 60
            ? L("%d min %d sec", total / 60, total % 60)
            : L("%d sec", total)
    }

    /// 字节 → "632 MB"。
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    /// "zh" → "中文"（随系统语言）。
    static func language(_ code: String?) -> String {
        guard let code, !code.isEmpty else { return L("Auto detect") }
        return Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    /// 侧边栏时间：今天/昨天显示时刻，本周显示星期，更早显示日期。
    static func listTime(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let style: Date.FormatStyle = switch DayGroup.of(date, now: now, calendar: calendar) {
        case .today, .yesterday: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        case .thisWeek: .dateTime.weekday(.abbreviated)
        case .earlier: .dateTime.month(.defaultDigits).day()
        }
        return date.formatted(style)
    }
}

// ─── 拼接分段 ──────────────────────────────────────────────────────

enum TextJoin {
    /// 分段拼成全文：两侧都是西文字符时补一个空格，中日韩文字直接相连。
    static func join(_ parts: [String]) -> String {
        parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .reduce("") { acc, next in
                acc.isEmpty ? next : acc + separator(acc.last, next.first) + next
            }
    }

    /// 两段文字之间的分隔：任一侧为空或是中日韩文字 → 不加；否则一个空格。
    static func separator(_ left: Character?, _ right: Character?) -> String {
        left == nil || right == nil || isWide(left) || isWide(right) ? "" : " "
    }

    private static func isWide(_ c: Character?) -> Bool {
        guard let scalar = c?.unicodeScalars.first?.value else { return false }
        return (0x2E80...0x9FFF).contains(scalar) || (0xAC00...0xD7AF).contains(scalar)
            || (0xF900...0xFAFF).contains(scalar) || (0xFF00...0xFFEF).contains(scalar)
    }
}

extension Array where Element == TranscriptSegment {
    /// 全文：复制、上传、导出共用的唯一来源。
    var joinedText: String { TextJoin.join(map(\.text)) }
}

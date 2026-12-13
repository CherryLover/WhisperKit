import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ Record：一次录音 / 文件转写的结果，历史列表的一行。                  │
// │                                                                  │
// │   Record ──► record.json（本结构体 Codable）                        │
// │          └─► audio.wav  （16kHz 单声道 16-bit，回放 / 导出 / 重传）   │
// │                                                                  │
// │ 下方附带纯函数：标题、按日期分组、全文搜索。                         │
// └──────────────────────────────────────────────────────────────────┘

struct Record: Codable, Identifiable, Hashable, Sendable {
    enum Source: String, Codable, Sendable { case file, recording }

    var id = UUID()
    var title: String
    var createdAt = Date()
    var duration: Double
    var source: Source
    var language: String?
    var modelName: String
    var segments: [TranscriptSegment]
    var upload: UploadReport?
    /// 识别用的模型 id 与运行方式（CoreML / MLX / Cloud）；旧记录没有，为 nil。
    var modelID: String?
    var runtime: String?
    /// 这条记录的云端花费（USD，本机估算）；本地模型为 nil。
    var cost: Double?
    /// 引擎附注（如「超过 15 分钟，未区分说话人」）。
    var notes: [TranscriptNote]?

    var text: String { segments.joinedText }
    var isEmpty: Bool { text.isEmpty }
    var uploadFailed: Bool { upload?.failed ?? false }

    /// 标题：文件用文件名，录音取首句（最多 24 个字符）。
    static func title(source: Source, fileName: String?, segments: [TranscriptSegment]) -> String {
        if let fileName { return fileName }
        let text = segments.joinedText
        let sentence = text.split(whereSeparator: { "。！？.!?\n".contains($0) }).first.map(String.init) ?? text
        let trimmed = sentence.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? L("New recording") : String(trimmed.prefix(24))
    }
}

// ─── 上传结果 ──────────────────────────────────────────────────────

struct UploadReport: Codable, Hashable, Sendable {
    struct Channel: Codable, Hashable, Sendable {
        enum Kind: String, Codable, Sendable { case text, audio }
        var kind: Kind
        var ok: Bool
        /// 成功为 HTTP 状态码，失败为错误描述。
        var detail: String
    }

    var channels: [Channel]
    var at = Date()

    var failed: Bool { channels.contains { !$0.ok } }
}

// ─── 分组与搜索 ────────────────────────────────────────────────────

enum DayGroup: Int, CaseIterable, Sendable {
    case today, yesterday, thisWeek, earlier

    var title: String {
        switch self {
        case .today: L("Today")
        case .yesterday: L("Yesterday")
        case .thisWeek: L("This week")
        case .earlier: L("Earlier")
        }
    }

    static func of(_ date: Date, now: Date, calendar: Calendar) -> DayGroup {
        if calendar.isDate(date, inSameDayAs: now) { return .today }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: y) { return .yesterday }
        return calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) ? .thisWeek : .earlier
    }
}

extension Array where Element == Record {
    /// 全文搜索：标题 + 正文，忽略大小写；空查询返回全部。
    func matching(_ query: String) -> [Record] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return self }
        return filter { $0.title.localizedCaseInsensitiveContains(q) || $0.text.localizedCaseInsensitiveContains(q) }
    }

    /// 按日期分组，组内按时间倒序；空组不出现。
    func grouped(now: Date = .now, calendar: Calendar = .current) -> [(DayGroup, [Record])] {
        let sorted = self.sorted { $0.createdAt > $1.createdAt }
        let buckets = Dictionary(grouping: sorted) { DayGroup.of($0.createdAt, now: now, calendar: calendar) }
        return DayGroup.allCases.compactMap { g in buckets[g].map { (g, $0) } }
    }
}

import AXEngine
import Foundation
import Observation

// ┌──────────────────────────────────────────────────────────────────┐
// │ UsageLedger：云端用量账本（本机估算，只记这台 Mac 的请求）            │
// │                                                                  │
// │   引擎 onUsage ─► UsageFeed（任意线程）─► AppStore.absorb ─► append  │
// │                                                                  │
// │   磁盘：Application Support/WhisperAX/usage.jsonl，一行一条 UsageEvent│
// │   读：坏行跳过并计数（unreadable），不影响新记录继续追加                │
// │   查：summary(区间) · cost(记录) · csv(区间) —— 纯函数见 UsageSummary  │
// └──────────────────────────────────────────────────────────────────┘

/// 引擎 → App 的用量通道。Provider 在 App 级 AppStore 出现之前就建好了，所以经一个全局接线点。
enum UsageFeed {
    nonisolated(unsafe) private static var handler: UsageHandler?
    private static let lock = NSLock()

    /// 交给 Provider 的回调。
    static let report: UsageHandler = { event in lock.withLock { handler }?(event) }

    static func connect(_ next: @escaping UsageHandler) {
        lock.withLock { handler = next }
    }
}

@MainActor @Observable
final class UsageLedger {
    private(set) var events: [UsageEvent] = []
    /// 读不出来的行数（> 0 时用量页可提示「统计文件可能损坏」）。
    private(set) var unreadable = 0
    /// 读过一次磁盘了（用量页之前显示骨架）。
    private(set) var loaded = false
    @ObservationIgnored let file: URL

    static let defaultFile = URL.applicationSupportDirectory.appending(path: "WhisperAX/usage.jsonl")

    init(file: URL = UsageLedger.defaultFile) {
        self.file = file
    }

    func load() {
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let lines = text.split(separator: "\n").filter { !$0.isEmpty }
        events = lines.compactMap { try? Self.decoder.decode(UsageEvent.self, from: Data($0.utf8)) }
        unreadable = lines.count - events.count
        loaded = true
    }

    /// 「重建统计」：只留读得出来的行，重写文件（坏行丢弃）。
    func rebuild() {
        let lines = events.compactMap { try? Self.encoder.encode($0) }
        let data = lines.reduce(into: Data()) { $0.append($1); $0.append(0x0A) }
        try? FileManager.default.removeItem(at: file)
        if !data.isEmpty { write(data) }
        unreadable = 0
    }

    func append(_ event: UsageEvent) {
        events.append(event)
        guard var line = try? Self.encoder.encode(event) else { return }
        line.append(0x0A)
        write(line)
    }

    /// 清空本地统计（不影响 Google 账单）。
    func clear() {
        events = []
        unreadable = 0
        try? FileManager.default.removeItem(at: file)
    }

    // ─── 查询 ──────────────────────────────────────────────────────

    func events(in interval: DateInterval?) -> [UsageEvent] {
        guard let interval else { return events }
        return events.filter { interval.contains($0.at) }
    }

    func summary(in interval: DateInterval? = nil) -> UsageSummary { UsageSummary(events(in: interval)) }

    /// 一条记录的云端花费（实时 + 整理 + 重试）。
    func cost(for recordID: UUID) -> Double {
        events.filter { $0.recordID == recordID }.reduce(0) { $0 + $1.costUSD }
    }

    func csv(in interval: DateInterval? = nil) -> String { UsageSummary.csv(events(in: interval)) }

    // ─── 磁盘 ──────────────────────────────────────────────────────

    private func write(_ line: Data) {
        let manager = FileManager.default
        if !manager.fileExists(atPath: file.path) {
            try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            manager.createFile(atPath: file.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = .sortedKeys
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

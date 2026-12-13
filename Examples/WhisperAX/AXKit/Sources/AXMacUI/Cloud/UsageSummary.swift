import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ UsageSummary：一组 UsageEvent 的汇总（纯值，用量页 / 设置页卡片共用） │
// │                                                                  │
// │   总费用 · 音频时长 · 请求数（失败 / 失败未计费）                     │
// │   按模型：时长 + 费用      按天：费用（本地时区）                      │
// │   csv：一行一次请求，费用保留 6 位小数                                │
// └──────────────────────────────────────────────────────────────────┘

struct UsageSummary: Equatable {
    struct ModelTotal: Equatable {
        var audioSeconds = 0.0
        var costUSD = 0.0
        var requests = 0
    }

    var costUSD = 0.0
    var audioSeconds = 0.0
    var requests = 0
    var failed = 0
    /// 失败且没计费的请求数（用量页「其中失败 N 次（未计费）」）。
    var failedUnbilled = 0
    var byModel: [String: ModelTotal] = [:]
    /// 每天（当天 0 点）的费用。
    var byDay: [Date: Double] = [:]

    init(_ events: [UsageEvent], calendar: Calendar = .current) {
        for e in events {
            costUSD += e.costUSD
            requests += e.requests
            failed += e.status == .failed ? e.requests : 0
            failedUnbilled += e.status == .failed && !e.billed ? e.requests : 0
            if e.billed { audioSeconds += e.audioSeconds }
            byModel[e.model, default: ModelTotal()].audioSeconds += e.billed ? e.audioSeconds : 0
            byModel[e.model, default: ModelTotal()].costUSD += e.costUSD
            byModel[e.model, default: ModelTotal()].requests += e.requests
            byDay[calendar.startOfDay(for: e.at), default: 0] += e.costUSD
        }
    }

    static let csvHeader = "time,model,kind,source,record,audio_seconds,requests,input_tokens,output_tokens,estimated,cost_usd,status,billed,error"

    static func csv(_ events: [UsageEvent]) -> String {
        let time = ISO8601DateFormatter()
        let rows = events.map { e in
            [time.string(from: e.at), e.model, e.kind.rawValue, e.source.rawValue, e.recordID?.uuidString ?? "",
             String(format: "%.2f", e.audioSeconds), "\(e.requests)", "\(e.inputTokens)", "\(e.outputTokens)",
             "\(e.estimated)", String(format: "%.6f", e.costUSD), e.status.rawValue, "\(e.billed)", e.errorCode ?? ""]
                .map(field).joined(separator: ",")
        }
        return ([csvHeader] + rows).joined(separator: "\n") + "\n"
    }

    /// 含逗号 / 引号 / 换行的字段加引号。
    private static func field(_ value: String) -> String {
        guard value.contains(where: { ",\"\n".contains($0) }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

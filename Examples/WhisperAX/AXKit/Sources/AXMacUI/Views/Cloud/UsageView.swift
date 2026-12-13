import AppKit
import AXEngine
import Charts
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 用量与费用（独立窗口，设计稿 CloudUsage + CloudUsageStates）          │
// │                                                                  │
// │   时间范围（今天 / 本周 / 本月 / 全部）· 导出 CSV · 清空本地统计…      │
// │   汇总四卡：预估费用 · 识别音频 · API 请求（失败未计费）· 按模型       │
// │   每日预估费用柱状图（Swift Charts）                                 │
// │   明细表（UsageTable）：一次请求一行，点开看算式、跳转记录             │
// │   空（没用过云端）/ 加载（账本未读）/ 错误（坏行）三种状态              │
// │                                                                  │
// │ 数字全部来自 UsageLedger → UsageSummary：本机按公开单价估算，          │
// │ 只统计这台 Mac 的请求，以 Google 账单为准。                          │
// └──────────────────────────────────────────────────────────────────┘

enum UsageRange: String, CaseIterable {
    case today, week, month, all

    var title: String {
        switch self {
        case .today: L("Today")
        case .week: L("This week")
        case .month: L("This month")
        case .all: L("All")
        }
    }

    func interval(now: Date = .now, calendar: Calendar = .current) -> DateInterval? {
        switch self {
        case .today: calendar.dateInterval(of: .day, for: now)
        case .week: calendar.dateInterval(of: .weekOfYear, for: now)
        case .month: calendar.dateInterval(of: .month, for: now)
        case .all: nil
        }
    }

    /// 3.2 小时 / 12 分钟 / 15 秒。
    static func hours(_ seconds: Double) -> String {
        if seconds >= 360 { return L("%.1f h", seconds / 3600) }
        return seconds >= 60 ? L("%lld min", Int(seconds / 60)) : L("%d sec", Int(seconds))
    }
}

struct UsageView: View {
    static let windowID = "usage"

    @Environment(AppStore.self) private var app
    @State private var range = UsageRange.month
    @State private var clearing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            toolbar
            content
        }
        .padding(.horizontal, 32).padding(.top, 20).padding(.bottom, 24)
        .frame(minWidth: 1040, minHeight: 760, alignment: .topLeading)
        .background(Theme.ground)
        .foregroundStyle(Theme.ink)
        .motion(Motion.snappy, value: range)
        .confirmationDialog(L("Clear local usage statistics?"), isPresented: $clearing) {
            Button(L("Clear statistics"), role: .destructive) { app.ledger.clear() }
        } message: {
            Text(L("This only deletes the usage numbers on this Mac. Your records and your Google bill are not affected."))
        }
        .onChange(of: app.usageFocus) { if app.usageFocus != nil { range = .all } }
    }

    // ─── 数据 ──────────────────────────────────────────────────────

    private var events: [UsageEvent] {
        app.ledger.events(in: range.interval())
            .filter { app.usageFocus == nil || $0.recordID == app.usageFocus }
            .sorted { $0.at > $1.at }
    }

    @ViewBuilder private var content: some View {
        if !app.ledger.loaded {
            UsageSkeleton()
        } else if app.ledger.events.isEmpty {
            app.ledger.unreadable > 0 ? AnyView(UsageUnreadable()) : AnyView(UsageEmpty())
        } else {
            if app.ledger.unreadable > 0 { UsageUnreadable(compact: true) }
            let summary = UsageSummary(events)
            summaryCards(summary)
            DailyChart(summary: summary, range: range)
            UsageTable(events: events)
            footnote
        }
    }

    // ─── 工具条 ────────────────────────────────────────────────────

    private var toolbar: some View {
        HStack(spacing: 12) {
            Segmented(options: UsageRange.allCases.map { ($0, $0.title) }, selection: $range, stretch: false).fixedSize()
            Text(rangeText).font(.system(size: 12)).foregroundStyle(Theme.muted)
            if let id = app.usageFocus {
                Button { app.usageFocus = nil } label: {
                    Label(L("Only: %@", app.usageTitle(id)), systemImage: "xmark.circle.fill").font(.system(size: 12))
                }
                .buttonStyle(AXButtonStyle(kind: .secondary, height: 28))
            }
            Spacer()
            Button(L("Export CSV"), action: export).buttonStyle(AXButtonStyle(kind: .secondary, height: 32))
                .disabled(events.isEmpty)
            Button(L("Clear local statistics…")) { clearing = true }
                .buttonStyle(AXButtonStyle(kind: .secondary, height: 32)).foregroundStyle(Theme.error)
                .disabled(app.ledger.events.isEmpty)
        }
    }

    private var rangeText: String {
        guard let interval = range.interval() else { return L("Since first use") }
        let end = min(interval.end.addingTimeInterval(-1), .now)
        let style = Date.FormatStyle.dateTime.month().day()
        return range == .today ? interval.start.formatted(style) : "\(interval.start.formatted(style)) – \(end.formatted(style))"
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "WhisperAX-usage-\(range.rawValue).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? UsageSummary.csv(events.reversed()).write(to: url, atomically: true, encoding: .utf8)
    }

    // ─── 汇总 ──────────────────────────────────────────────────────

    private func summaryCards(_ s: UsageSummary) -> some View {
        let total = app.ledger.summary()
        return HStack(alignment: .top, spacing: 12) {
            card(dark: true, L("%@ · estimated cost", range.title), Money.text(s.costUSD), size: 30,
                 L("All time %@ · estimated locally from list prices", Money.text(total.costUSD)))
            card(L("Audio recognized"), UsageRange.hours(s.audioSeconds), size: 24, L("All time %@", UsageRange.hours(total.audioSeconds)))
            card(L("API requests"), L("%lld times", s.requests), size: 24,
                 s.failed > 0 ? L("%lld failed (%lld not billed)", s.failed, s.failedUnbilled) : L("No failures"))
            ModelSplit(summary: s).frame(maxWidth: .infinity)
        }
        .frame(height: 116)
    }

    private func card(dark: Bool = false, _ label: String, _ value: String, size: CGFloat, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12)).foregroundStyle(dark ? Color(hex: 0xD6D6D0) : Theme.muted)
            Text(value).font(.system(size: size, weight: .bold)).monospacedDigit().rollingNumber(value)
            Text(note).font(.system(size: 12)).foregroundStyle(dark ? Color(hex: 0xD6D6D0) : Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(dark ? .white : Theme.ink)
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(dark ? Theme.ink : .white, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(dark ? .clear : Color(hex: 0xE4E4E0)))
    }

    private var footnote: some View {
        NoteText(text: L("Costs are estimated on this Mac from Google's public prices and only count requests from this Mac; your Google bill is what counts."),
                 link: (L("Google pricing page ↗"), CloudLinks.pricing))
    }
}

// ─── 按模型 ────────────────────────────────────────────────────────

private struct ModelSplit: View {
    @Environment(AppStore.self) private var app
    let summary: UsageSummary

    var body: some View {
        let rows = summary.byModel.sorted { $0.value.costUSD > $1.value.costUSD }
        let top = max(rows.first?.value.costUSD ?? 0, 0.000_001)
        VStack(alignment: .leading, spacing: 8) {
            Text(L("By model")).font(.system(size: 12)).foregroundStyle(Theme.muted)
            ForEach(Array(rows.enumerated()), id: \.element.key) { index, row in
                VStack(spacing: 3) {
                    HStack {
                        Text(app.usageModelName(row.key)).lineLimit(1)
                        Spacer()
                        Text(verbatim: "\(UsageRange.hours(row.value.audioSeconds)) · \(Money.text(row.value.costUSD, approx: false))")
                            .monospacedDigit()
                    }
                    ProgressTrack(fraction: row.value.costUSD / top, tint: index == 0 ? CloudColors.cloud : Color(hex: 0x9DB4EE), height: 5)
                }
                .font(.system(size: 12))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(hex: 0xE4E4E0)))
    }
}

// ─── 每日柱状图 ────────────────────────────────────────────────────

private struct DailyChart: View {
    let summary: UsageSummary
    let range: UsageRange

    var body: some View {
        let days = self.days
        let peak = days.max { $0.cost < $1.cost }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("Daily estimated cost")).fontWeight(.semibold)
                Spacer()
                if let peak, peak.cost > 0 {
                    Text(L("Highest %@ %@", peak.day.formatted(.dateTime.month().day()), Money.text(peak.cost)))
                        .foregroundStyle(Theme.muted)
                }
            }
            .font(.system(size: 12))
            Chart(days, id: \.day) { day in
                BarMark(x: .value("Day", day.day, unit: .day), y: .value("Cost", day.cost))
                    .foregroundStyle(Calendar.current.isDateInToday(day.day) ? Theme.ink : CloudColors.cloud)
                    .cornerRadius(4)
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    AxisValueLabel { Text(Money.text(value.as(Double.self) ?? 0, approx: false)) }
                }
            }
            .chartXAxis { AxisMarks(values: .stride(by: .day, count: max(days.count / 14, 1))) { AxisValueLabel(format: .dateTime.day()) } }
            .frame(height: 110)
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(hex: 0xE4E4E0)))
    }

    /// 范围内的每一天（没花钱的天也占一格）；「全部」只列有用量的天。
    private var days: [(day: Date, cost: Double)] {
        let calendar = Calendar.current
        guard let interval = range.interval() else {
            return summary.byDay.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        }
        var out: [(Date, Double)] = []
        var day = interval.start
        while day < min(interval.end, .now) {
            out.append((day, summary.byDay[day] ?? 0))
            day = calendar.date(byAdding: .day, value: 1, to: day) ?? interval.end
        }
        return out
    }
}

// ─── 空 / 加载 / 错误 ──────────────────────────────────────────────

private struct UsageEmpty: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        StateCard(icon: "chart.bar", title: L("No cloud recognition yet"),
                  message: L("After you transcribe a recording or file with Google Gemini, each request's length, count and estimated cost appear here.")) {
            Button(L("Try a sample")) { SettingsTab.cloud.select(); openSettings() }.buttonStyle(.axPrimary)
        }
    }
}

private struct UsageUnreadable: View {
    @Environment(AppStore.self) private var app
    var compact = false

    var body: some View {
        if compact {
            NoteText(text: L("%lld lines of the local statistics file couldn't be read and were skipped.", app.ledger.unreadable), link: nil)
            buttons
        } else {
            StateCard(icon: "exclamationmark.triangle", title: L("Couldn't read usage statistics"),
                      message: L("The local statistics file may be damaged. Recognition isn't affected, and new usage keeps being recorded.")) { buttons }
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button(L("Retry")) { app.ledger.load() }.buttonStyle(.axPrimary)
            Button(L("Rebuild statistics")) { app.ledger.rebuild() }.buttonStyle(.axSecondary)
        }
    }
}

private struct UsageSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) { ForEach(0..<3, id: \.self) { _ in bar(height: 56) } }
            HStack(alignment: .bottom, spacing: 6) {
                ForEach([20, 44, 30, 60, 26, 12, 50, 38, 70, 24, 46, 34], id: \.self) { h in bar(height: CGFloat(h)) }
            }
            .frame(height: 80, alignment: .bottom)
            ForEach([1.0, 0.86, 0.7], id: \.self) { w in
                GeometryReader { geo in bar(height: 12).frame(width: geo.size.width * w) }.frame(height: 12)
            }
        }
        .padding(18)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityLabel(L("Loading statistics…"))
    }

    private func bar(height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 6).fill(Color(hex: 0xEFEFEB)).frame(maxWidth: .infinity).frame(height: height)
    }
}

/// 居中的「图标 + 标题 + 说明 + 按钮」白卡。
private struct StateCard<Actions: View>: View {
    let icon: String
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 22)).foregroundStyle(Theme.muted)
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(message).font(.system(size: 13)).lineSpacing(4).foregroundStyle(Color(hex: 0x4A4A46))
                .multilineTextAlignment(.center).frame(maxWidth: 420)
            actions
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// 一行灰色小字 + 可选链接（脚注）。
struct NoteText: View {
    let text: String
    let link: (title: String, url: URL)?

    var body: some View {
        HStack(spacing: 4) {
            Text(text)
            if let link { Link(link.title, destination: link.url).foregroundStyle(CloudColors.link) }
        }
        .font(.system(size: 12)).foregroundStyle(Theme.muted)
    }
}

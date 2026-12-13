import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 用量明细：一次请求一行（失败也列出并标「未计费」），点一下展开详情：    │
// │   请求 / Token（API 返回或估算）/ 费用算式 / 耗时 · 打开这条记录 ›     │
// │                                                                  │
// │ 显示名全部经 AppStore 扩展换算：模型 id → Capabilities.roles 的名字， │
// │ 记录 id → 历史标题 / 试识别标签 / 「已删除的记录」。                   │
// └──────────────────────────────────────────────────────────────────┘

struct UsageTable: View {
    let events: [UsageEvent]
    @State private var open: UUID?

    var body: some View {
        VStack(spacing: 0) {
            UsageRowLayout { Self.headers.map { AnyView(Text($0)) } }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(hex: 0x55554F))
                .padding(.vertical, 9).background(Color(hex: 0xF3F3F0))
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(events) { event in
                        UsageRow(event: event, open: open == event.id) { open = open == event.id ? nil : event.id }
                    }
                }
            }
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(hex: 0xE4E4E0)))
        .motion(Motion.snappy, value: open)
    }

    static var headers: [String] {
        [L("Time"), L("Source"), L("Linked record"), L("Model"), L("Audio"), L("Requests"), L("Tokens in / out"), L("Est. cost"), L("Status")]
    }
}

/// 九列的固定布局（表头与每行共用，列宽一致）。
private struct UsageRowLayout: View {
    static let widths: [CGFloat?] = [96, 52, nil, 170, 56, 46, 120, 76, 190]
    var cells: () -> [AnyView]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(cells().enumerated()), id: \.offset) { index, cell in
                let width = Self.widths[index]
                let numeric = (4...7).contains(index)
                cell.lineLimit(1)
                    .frame(width: width, alignment: numeric ? .trailing : .leading)
                    .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            }
        }
        .padding(.horizontal, 14)
    }
}

private struct UsageRow: View {
    @Environment(AppStore.self) private var app
    @Environment(\.openWindow) private var openWindow
    let event: UsageEvent
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button(action: toggle) {
                UsageRowLayout { cells }
                    .font(.system(size: 13)).monospacedDigit()
                    .padding(.vertical, 9).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open { detail.transition(MotionTransition.row) }
        }
        .background(open ? Color(hex: 0xF7F9FE) : .white)
        .overlay(alignment: .bottom) { Rectangle().fill(Color(hex: 0xEFEFEB)).frame(height: 1) }
    }

    private var cells: [AnyView] {
        [AnyView(Text(Self.time(event.at)).foregroundStyle(Theme.muted)),
         AnyView(Text(source).font(.system(size: 12)).padding(.horizontal, 7).padding(.vertical, 2)
            .background(Theme.chip, in: RoundedRectangle(cornerRadius: 4))),
         AnyView(Text(app.usageTitle(event.recordID)).underline(app.hasRecord(event.recordID), color: Color(hex: 0xC9C9C3))),
         AnyView(Text(model)),
         AnyView(Text(Format.clock(event.audioSeconds, compact: true))),
         AnyView(Text(verbatim: "\(event.requests)")),
         AnyView(Text(tokens).foregroundStyle(Theme.muted)),
         AnyView(Text(Money.text(event.costUSD, approx: false)).fontWeight(.semibold)),
         AnyView(Text(status).font(.system(size: 12, weight: .semibold))
            .foregroundStyle(event.status == .success ? Theme.green : Theme.error))]
    }

    private var source: String {
        switch event.source {
        case .recording: L("Recording source")
        case .file: L("File")
        case .test: L("Test")
        }
    }

    private var model: String {
        let name = app.usageModelName(event.model)
        guard event.source == .recording else { return name }
        return name + " · " + (event.kind == .live ? L("live part") : L("polish part"))
    }

    private var tokens: String {
        guard event.billed else { return "—" }
        let text = "\(event.inputTokens.formatted()) / \(event.outputTokens.formatted())"
        return event.estimated ? "≈ " + text : text
    }

    private var status: String {
        guard event.status == .failed else { return L("Success") }
        let code = event.errorCode.map { CloudCodes.short($0) } ?? ""
        return event.billed ? L("Failed · %@", code) : L("Failed · %@ · not billed", code)
    }

    static func time(_ date: Date) -> String {
        let clock = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        switch DayGroup.of(date, now: .now, calendar: .current) {
        case .today: return L("Today") + " " + clock
        case .yesterday: return L("Yesterday") + " " + clock
        default: return date.formatted(.dateTime.month(.defaultDigits).day()) + " " + clock
        }
    }

    // ─── 详情 ──────────────────────────────────────────────────────

    private var detail: some View {
        HStack(alignment: .top, spacing: 12) {
            item(L("Requests"), L("%lld request(s) · %@", event.requests, event.kind == .live ? L("live connection") : L("whole-file request")))
            item(L("Tokens"), event.estimated ? L("Estimated from audio length (about 25 tokens per second)") : L("As returned by the API"))
            item(L("Cost calculation"), formula)
            VStack(alignment: .leading, spacing: 4) {
                Text(event.latency.map { L("Took %.1f s", $0) } ?? "—").foregroundStyle(Theme.muted)
                if app.hasRecord(event.recordID), let id = event.recordID {
                    Button(L("Open this record ›")) { app.open(id); AXMacScene.showMain(openWindow) }
                        .buttonStyle(.plain).foregroundStyle(CloudColors.link)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12)).lineSpacing(3)
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func item(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).foregroundStyle(Theme.muted)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var formula: String {
        guard event.billed, let rate = app.usageRate(event) else { return L("Failed requests aren't billed") }
        return L("%@ in × $%.2f/M + %@ out × $%.2f/M ≈ %@", event.inputTokens.formatted(), rate.inputPerMillion,
                 event.outputTokens.formatted(), rate.outputPerMillion, Money.text(event.costUSD, approx: false))
    }
}

/// 错误码的短写法：用量表里「失败 · 429 · 未计费」。
enum CloudCodes {
    static func short(_ code: String) -> String {
        ["RESOURCE_EXHAUSTED": "429", "PAYMENT_REQUIRED": "402", "API_KEY_INVALID": L("Key invalid")][code] ?? code
    }
}

// ─── 显示名换算 ────────────────────────────────────────────────────

extension AppStore {
    private var cloudRoles: [Capabilities.Roles] { registry.models.compactMap(\.capabilities.roles) }

    /// API 模型 id → 显示名（Gemini Live 1 / Gemini Transcribe 1）。
    func usageModelName(_ id: String) -> String {
        cloudRoles.first { [$0.liveID, $0.batchID].contains(id) }?.name(of: id) ?? id
    }

    /// 一条用量对应的单价（按实时 / 整段）。
    func usageRate(_ event: UsageEvent) -> TokenRate? {
        let model = registry.models.first { m in m.capabilities.roles.map { [$0.liveID, $0.batchID].contains(event.model) } ?? false }
        guard let pricing = model?.capabilities.pricing else { return nil }
        return event.kind == .live ? pricing.live ?? pricing.batch : pricing.batch
    }

    func hasRecord(_ id: UUID?) -> Bool { records.contains { $0.id == id } }

    /// 记录 id → 标题；试识别用标签；没有对应记录（失败没生成 / 已删除）就说明。
    func usageTitle(_ id: UUID?) -> String {
        guard let id else { return "—" }
        return records.first { $0.id == id }?.title ?? UsageLabels.label(id) ?? L("No matching record")
    }
}

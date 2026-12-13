import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 云端相关的小积木（设置 / 模型选择 / 录音页 / 结果页 / 用量页共用）      │
// │                                                                  │
// │   NoteBox · BillingNote · FreeTierNote   橙色提示框（自付费 / 免费层）  │
// │   Dot · EnginePill                       绿 = 本机 · 蓝 = 云端 · 橙 = 出错 │
// │   CapabilityTags                         能力标签，只由 Capabilities 渲染 │
// │   Segmented                              设计稿的分段选择（灰底白块）     │
// └──────────────────────────────────────────────────────────────────┘

enum CloudColors {
    static let local = Color(hex: 0x2F9E58)
    static let cloud = Color(hex: 0x2A5BD7)
    static let cloudInk = Color(hex: 0x2348B0)
    static let cloudWash = Color(hex: 0xEEF2FC)
    static let warn = Color(hex: 0xC26A12)
    static let warnInk = Color(hex: 0x8A4B0F)
    static let warnWash = Color(hex: 0xFDF1E3)
    static let noteWash = Color(hex: 0xFDF6EC)
    static let noteInk = Color(hex: 0x6E3D0C)
    static let idle = Color(hex: 0xB8B8B2)
    static let link = Color(hex: 0x2348B0)
}

// ─── 提示框 ────────────────────────────────────────────────────────

/// 橙色底的说明框：图标 + 文字（+ 可选链接）。
struct NoteBox: View {
    let text: String
    var link: (title: String, url: URL)?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(CloudColors.warnInk).padding(.top, 2)
            (Text(text) + linkText).font(.system(size: 12)).lineSpacing(3).foregroundStyle(CloudColors.noteInk)
                .fixedSize(horizontal: false, vertical: true)
                .tint(CloudColors.link)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CloudColors.noteWash, in: RoundedRectangle(cornerRadius: 8))
    }

    private var linkText: Text {
        guard let link else { return Text(verbatim: "") }
        var title = AttributedString(" " + link.title)
        title.link = link.url
        title.foregroundColor = CloudColors.link
        return Text(title)
    }
}

/// 自付费提示：Key 配置处常驻、保存成功、首次确认弹窗、模型卡片。
struct BillingNote: View {
    var saved = false

    var body: some View {
        NoteBox(text: TextJoin.join([saved ? L("Saved.") : "", Self.text]), link: (L("Google pricing page ↗"), CloudLinks.pricing))
    }

    static var text: String {
        L("This uses your own Google API key. Google charges your account at its own rates — please check the costs yourself.")
    }
}

/// 免费层提示：Google 可能用上传的数据改进产品。
struct FreeTierNote: View {
    var body: some View {
        NoteBox(text: L("If your key is on Google's free tier, Google may use uploaded audio and text to improve its products. For sensitive content (meetings, medical, customer calls), use an on-device model."))
    }
}

// ─── 圆点 / 胶囊 ───────────────────────────────────────────────────

struct Dot: View {
    let color: Color
    var size: CGFloat = 8

    var body: some View { Circle().fill(color).frame(width: size, height: size) }
}

/// 「本机 · Cohere Nano」/「云端 · Gemini Live 1」/「云端出错」这种带点的胶囊。
struct EnginePill: View {
    enum Tone { case local, cloud, error }
    let text: String
    let tone: Tone

    var body: some View {
        HStack(spacing: 6) {
            Dot(color: dot, size: 7)
            Text(text).lineLimit(1)
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(ink)
        .padding(.horizontal, 10).frame(height: 24)
        .background(wash, in: Capsule())
    }

    private var dot: Color { [.local: CloudColors.local, .cloud: CloudColors.cloud, .error: CloudColors.warn][tone]! }
    private var ink: Color { [.local: Color(hex: 0x1E5E36), .cloud: CloudColors.cloudInk, .error: CloudColors.warnInk][tone]! }
    private var wash: Color { [.local: Color(hex: 0xEEF5F0), .cloud: CloudColors.cloudWash, .error: CloudColors.warnWash][tone]! }
}

// ─── 能力标签 ──────────────────────────────────────────────────────

/// 一个模型的能力标签：灰底 = 支持，白底描边 = 部分支持，虚线划掉 = 不支持，橙色 = 离开本机 / 产生费用。
struct CapabilityTags: View {
    let model: ModelDescriptor

    var body: some View {
        FlowRow(spacing: 5) {
            ForEach(Self.tags(model), id: \.text) { tag in TagChip(tag: tag) }
        }
    }

    struct Tag: Hashable {
        enum Kind { case on, partial, off, warn }
        let text: String
        let kind: Kind
    }

    /// 纯函数：Capabilities → 标签。UI 不认识任何具体引擎。
    static func tags(_ model: ModelDescriptor) -> [Tag] {
        let c = model.capabilities
        var tags = [Tag(text: L("Live"), kind: .on), timestamps(c)]
        tags.append(c.maxSpeakers > 0 ? Tag(text: L("Speakers ≤ %lld", c.maxSpeakers), kind: .on)
                                       : Tag(text: L("Speakers"), kind: .off))
        tags.append(Tag(text: L("Works offline"), kind: c.offline ? .on : .off))
        tags.append(c.uploadsAudio ? Tag(text: L("Uploads audio"), kind: .warn) : Tag(text: L("Stays on this Mac"), kind: .on))
        if c.pricing != nil { tags.append(Tag(text: L("Billed to your own API key"), kind: .warn)) }
        if let size = model.sizeText { tags.append(Tag(text: size, kind: .on)) }
        return tags
    }

    private static func timestamps(_ c: Capabilities) -> Tag {
        switch c.timestamps {
        case .none: Tag(text: L("Timestamps"), kind: .off)
        case .coarse: Tag(text: L("Timestamps · coarse (chunks)"), kind: .partial)
        case .segment, .word: c.liveTimestamps ? Tag(text: L("Timestamps"), kind: .on)
                                               : Tag(text: L("Timestamps after polishing"), kind: .partial)
        }
    }
}

private struct TagChip: View {
    let tag: CapabilityTags.Tag

    var body: some View {
        Text(tag.text)
            .font(.system(size: 11))
            .strikethrough(tag.kind == .off)
            .foregroundStyle(ink)
            .padding(.horizontal, 7).frame(height: 18)
            .background(fill, in: Capsule())
            .overlay(border)
    }

    private var ink: Color {
        switch tag.kind {
        case .on: Color(hex: 0x2C2C2A)
        case .partial: Color(hex: 0x3A3A37)
        case .off: Color(hex: 0x6B6B66)
        case .warn: CloudColors.warnInk
        }
    }

    private var fill: Color {
        switch tag.kind {
        case .on: Theme.chip
        case .partial, .off: .white
        case .warn: CloudColors.warnWash
        }
    }

    @ViewBuilder private var border: some View {
        switch tag.kind {
        case .partial: Capsule().strokeBorder(Color(hex: 0xCFCFC9))
        case .off: Capsule().strokeBorder(Color(hex: 0xC9C9C3), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        default: EmptyView()
        }
    }
}

/// 自动换行的一行小部件（标签、词汇）。
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows = [Row()]
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + size.width > width { rows.append(Row()) }
            let gap = rows[rows.count - 1].items.isEmpty ? 0 : spacing
            rows[rows.count - 1].items.append(index)
            rows[rows.count - 1].width += gap + size.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }
}

// ─── 分段选择 ──────────────────────────────────────────────────────

/// 灰底 + 选中白块（模型筛选 / 连接方式 / 时间范围）。
struct Segmented<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var stretch = true

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let on = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.title)
                        .font(.system(size: 13, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Theme.ink : Color(hex: 0x3A3A37))
                        .padding(.horizontal, 16).frame(maxWidth: stretch ? .infinity : nil).frame(height: 28)
                        .background { if on { RoundedRectangle(cornerRadius: 7).fill(.white).shadow(color: .black.opacity(0.08), radius: 1, y: 1) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.chip, in: RoundedRectangle(cornerRadius: 9))
        .motion(Motion.snappy, value: selection)
    }
}

import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 05 结果：分段 + 时间戳                                              │
// │   单击段落 → 跳到对应音频并播放；正在播放的段落黄色高亮               │
// │   双击文字 → 就地编辑（回车保存，Esc 取消）                           │
// │   页头放大镜 → 本条内查找；底栏见 ResultBar                          │
// │ 没识别出任何文字时整块换成 NoSpeechView。                             │
// └──────────────────────────────────────────────────────────────────┘

struct ResultView: View {
    @Environment(AppStore.self) private var app
    @State private var playback: Playback?
    @State private var finding = false
    @State private var find = ""
    @State private var exporting = Demo.exportOpen

    var body: some View {
        if let record = app.currentRecord {
            VStack(spacing: 0) {
                header(record)
                if record.isEmpty {
                    NoSpeechView(record: record)
                } else {
                    SegmentList(record: record, playback: playback, find: finding ? find : "")
                    ResultBar(record: record, playback: playback, exporting: $exporting)
                }
            }
            .overlay { if exporting { exportLayer(record) } }
            .motion(Motion.snappy, value: exporting)
            .motion(Motion.snappy, value: finding)
            .task(id: record.id) {
                playback?.stop()
                playback = Playback(url: app.store.hasAudio(record.id) ? app.store.audioURL(record.id) : nil,
                                    fallbackDuration: record.duration)
                playback?.seek(Demo.playbackTime, autoplay: false)
                finding = false
                exporting = Demo.exportOpen
            }
        }
    }

    /// 06 导出浮层：点空白处关闭，选完格式自动关闭。
    private func exportLayer(_ record: Record) -> some View {
        Color.black.opacity(0.001)
            .onTapGesture { exporting = false }
            .overlay(alignment: .bottomTrailing) {
                ExportMenu(record: record) { exporting = false }
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border))
                    .shadow(color: .black.opacity(0.12), radius: 16, y: 12)
                    .padding(.trailing, 108).padding(.bottom, 84)
                    .transition(MotionTransition.rise)
            }
            .onExitCommand { exporting = false }
    }

    private func header(_ record: Record) -> some View {
        PageHeader {
            Text(record.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            Text(meta(record)).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
            Spacer()
            if finding {
                TextField(L("Find in this record"), text: $find)
                    .textFieldStyle(.roundedBorder).frame(width: 180)
                    .transition(MotionTransition(scale: 0.96))
            }
            IconButton(systemName: "magnifyingglass", help: L("Find in this record")) { finding.toggle() }
            Menu {
                Button(L("Delete"), role: .destructive) { app.delete(record.id) }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 32)
            NewRecordingButton(labeled: true)
        }
    }

    private func meta(_ record: Record) -> String {
        [Format.duration(record.duration), record.language.map(Format.language), record.modelName]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct IconButton: View {
    let systemName: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName).font(.system(size: 14, weight: .medium))
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.axIcon)
        .focusEffectDisabled()
        .help(help)
        .accessibilityLabel(help)
    }
}

// ─── 分段列表 ──────────────────────────────────────────────────────

private struct SegmentList: View {
    @Environment(AppStore.self) private var app
    @AppStorage(Prefs.showTimestamps) private var showTimestamps = true
    let record: Record
    let playback: Playback?
    let find: String
    @State private var editing: Int? = Demo.editingIndex
    @Namespace private var space

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(record.segments.enumerated()), id: \.offset) { i, segment in
                    SegmentRow(segment: segment, showTime: showTimestamps, playing: i == playingIndex,
                               dimmed: !matches(segment), editing: editing == i,
                               onSeek: { playback?.seek(segment.start) },
                               onEdit: { editing = i },
                               onCommit: { commit(i, $0) })
                }
            }
            .padding(.horizontal, 56).padding(.vertical, 24)
            .environment(\.morphSpace, space)          // 播放高亮在段落间滑动
            .motion(value: playingIndex)
            .motion(value: find)
            .motion(Motion.snappy, value: editing)
        }
    }

    private var playingIndex: Int? {
        guard let playback, playback.isPlaying || playback.time > 0 else { return nil }
        return record.segments.lastIndex { $0.start <= playback.time + 0.05 }
    }

    private func matches(_ segment: TranscriptSegment) -> Bool {
        find.isEmpty || segment.text.localizedCaseInsensitiveContains(find)
    }

    private func commit(_ index: Int, _ text: String?) {
        if let text { app.editSegment(record.id, index: index, text: text) }
        editing = nil
    }
}

private struct SegmentRow: View {
    let segment: TranscriptSegment
    let showTime: Bool
    let playing: Bool
    let dimmed: Bool
    let editing: Bool
    let onSeek: () -> Void
    let onEdit: () -> Void
    /// nil = 取消编辑。
    let onCommit: (String?) -> Void
    @State private var draft = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            if showTime {
                Text(Format.clock(segment.start))
                    .font(.system(size: 12, weight: playing ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(playing ? Theme.highlightInk : Theme.faint)
                    .frame(width: 44, alignment: .leading)
            }
            if editing { editor } else { text }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background { background }
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(editing ? Theme.ink : .clear, lineWidth: 2))
        .opacity(dimmed ? 0.35 : 1)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onEdit() }
        .onChange(of: editing, initial: true) { if editing { draft = segment.text.trimmingCharacters(in: .whitespaces) } }
        .onTapGesture { if !editing { onSeek() } }
    }

    private var text: some View {
        Text(segment.text.trimmingCharacters(in: .whitespaces))
            .font(.system(size: 16)).lineSpacing(6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("", text: $draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 16)).lineSpacing(6)
                .onSubmit { onCommit(draft) }
                .onExitCommand { onCommit(nil) }
            Text(L("Editing · Return to save, Esc to cancel"))
                .font(.system(size: 11)).foregroundStyle(Theme.secondary)
        }
    }

    /// 编辑中白底；播放中黄底只有一块，靠 morph 跟着播放位置滑动。
    @ViewBuilder private var background: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        if editing {
            shape.fill(Color.white)
        } else if playing {
            shape.fill(Theme.highlight).morph(Morphs.playing)
        }
    }
}

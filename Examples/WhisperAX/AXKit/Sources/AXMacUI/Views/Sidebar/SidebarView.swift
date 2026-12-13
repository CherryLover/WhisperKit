import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ SidebarView：搜索 + 新录音 · 历史（今天/昨天/本周/更早）· 模型芯片 · 设置 │
// │ 录音中在最上方多一组「正在进行」；批量转写时多一组「转写队列」。       │
// └──────────────────────────────────────────────────────────────────┘

struct SidebarView: View {
    @Environment(AppStore.self) private var app
    @Namespace private var space

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 52)          // 红绿灯区域
            HStack(spacing: 6) {
                SearchField()
                NewRecordingButton()
            }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if app.route == .recording { LiveRow().transition(MotionTransition.row) }
                    if !app.queue.isEmpty { QueueSection().transition(MotionTransition.row) }
                    HistoryList()
                }
                .padding(.horizontal, 8)
                .environment(\.morphSpace, space)      // 选中高亮在行间滑动
                .motion(value: signature)
            }
            ModelFooter()
        }
        .frame(width: 260)
        .background(Theme.sidebar)
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 1) }
    }

    /// 列表「长什么样」的指纹：增删、改名、筛选、选中、队列进出变化时才动画；进度数字不在其中。
    private var signature: [String] {
        let rows = app.visibleRecords.map { "\($0.id)\($0.title)\($0.uploadFailed)" }
        let queue = app.queue.items.map { "\($0.id)" }
        return rows + queue + ["\(app.route == .recording)", "\(app.currentRecord?.id.uuidString ?? "")"]
    }
}

// ─── 搜索 ──────────────────────────────────────────────────────────

private struct SearchField: View {
    @Environment(AppStore.self) private var app

    var body: some View {
        @Bindable var app = app
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.secondary)
            TextField(L("Search records"), text: $app.query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
    }
}

// ─── 新录音（侧栏顶部、结果页 / 进度页页头共用）─────────────────────

/// 回到首页准备录音（同 ⌘N）。录音、转写中禁用——那时主区域本来就停在进行中的会话上。
/// labeled = 页头里带文字的小胶囊；否则是侧栏里的铅笔图标。
struct NewRecordingButton: View {
    @Environment(AppStore.self) private var app
    var labeled = false

    var body: some View {
        Button { app.newRecording() } label: { label }
            .buttonStyle(labeled ? .axPress : .axIcon)
            .focusEffectDisabled()
            .disabled(!app.canStartNew)
            .opacity(app.canStartNew ? 1 : 0.4)
            .motion(Motion.snappy, value: app.canStartNew)
            .help(help)
            .accessibilityLabel(L("New recording"))
    }

    @ViewBuilder private var label: some View {
        if labeled {
            HStack(spacing: 5) {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                Text(L("New recording"))
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10).frame(height: 30)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.control))
            .contentShape(Rectangle())
        } else {
            Image(systemName: "square.and.pencil").font(.system(size: 14, weight: .medium))
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
    }

    private var help: String {
        app.canStartNew ? "\(L("New recording")) (\(AppShortcuts.newRecording.display))"
                        : L("Available when the current recording or transcription finishes")
    }
}

// ─── 历史列表 ──────────────────────────────────────────────────────

private struct HistoryList: View {
    @Environment(AppStore.self) private var app

    var body: some View {
        let groups = app.visibleRecords.grouped()
        if groups.isEmpty {
            Text(app.query.isEmpty ? L("No records yet. Recordings and transcribed files are saved here automatically.")
                                   : L("No matching records"))
                .font(.system(size: 12)).lineSpacing(4)
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 12).padding(.vertical, 24)
                .transition(.opacity)
        }
        ForEach(groups, id: \.0) { group, records in
            SectionLabel(title: group.title)
            ForEach(records) { RecordRow(record: $0).transition(MotionTransition.row) }
        }
    }
}

struct SectionLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.secondary)
            .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
    }
}

private struct RecordRow: View {
    @Environment(AppStore.self) private var app
    let record: Record
    @State private var renaming = false
    @State private var draft = ""

    var body: some View {
        RowShell(selected: app.route == .record(record.id)) {
            Text(record.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .contentTransition(.opacity)
            HStack(spacing: 4) {
                Text(verbatim: "\(Format.clock(record.duration, compact: true)) · \(Format.listTime(record.createdAt))")
                if record.uploadFailed {
                    Text("· " + L("Upload failed")).fontWeight(.semibold).foregroundStyle(Theme.error)
                        .transition(.opacity)
                }
            }
            .font(.system(size: 11)).foregroundStyle(Theme.secondary)
        }
        .onTapGesture { app.open(record.id) }
        // 辅助功能 / 自动化：整行是一个按钮
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { app.open(record.id) }
        .contextMenu {
            Button(L("Rename…")) { draft = record.title; renaming = true }
            Button(L("Delete"), role: .destructive) { app.delete(record.id) }
        }
        .alert(L("Rename record"), isPresented: $renaming) {
            TextField("", text: $draft)
            Button(L("Save")) { app.rename(record.id, to: draft) }
            Button(L("Cancel"), role: .cancel) {}
        }
    }
}

private struct LiveRow: View {
    @Environment(AppStore.self) private var app

    var body: some View {
        SectionLabel(title: L("In progress"))
        RowShell(selected: true) {
            HStack(spacing: 6) {
                Circle().fill(Theme.red).frame(width: 7, height: 7)
                Text(L("New recording")).font(.system(size: 13, weight: .semibold))
            }
            let clock = Format.clock(app.live?.transcriber.duration ?? 0)
            Text(verbatim: "\(clock) · \(L("Recording"))")
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.secondary)
                .rollingNumber(clock)
        }
    }
}

/// 侧栏一行。选中的白底只有一块：靠 morph 在行与行之间滑动（同一时刻至多一行选中）。
struct RowShell<Content: View>: View {
    let selected: Bool
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background {
                if selected { RoundedRectangle(cornerRadius: 8).fill(Color.white).morph(Morphs.selection) }
            }
            .contentShape(Rectangle())
    }
}

// ─── 底部：模型芯片 + 设置 ──────────────────────────────────────────

private struct ModelFooter: View {
    @Environment(AppStore.self) private var app
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        HStack(spacing: 8) {
            Button { app.sheet = .models } label: {
                HStack(spacing: 8) {
                    Circle().fill(app.registry.selected == nil ? Color(hex: 0xB8B8B2) : Color(hex: 0x2F9E58))
                        .frame(width: 8, height: 8)
                    Text(app.registry.selected?.displayName ?? L("No model downloaded"))
                        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .contentTransition(.opacity)
                .motion(value: app.registry.selected?.id)
            }
            .buttonStyle(.axPress)
            Button { openSettings() } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 15))
                    .frame(width: 36, height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.axIcon)
            .help(L("Settings"))
            .accessibilityLabel(L("Settings"))
        }
        .padding(12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

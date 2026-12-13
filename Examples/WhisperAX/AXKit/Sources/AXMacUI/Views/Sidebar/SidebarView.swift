import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ SidebarView：搜索 · 历史（今天/昨天/本周/更早）· 模型芯片 · 设置      │
// │ 录音中在最上方多一组「正在进行」；批量转写时多一组「转写队列」。       │
// └──────────────────────────────────────────────────────────────────┘

struct SidebarView: View {
    @Environment(AppStore.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 52)          // 红绿灯区域
            SearchField()
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if app.route == .recording { LiveRow() }
                    if !app.queue.isEmpty { QueueSection() }
                    HistoryList()
                }
                .padding(.horizontal, 8)
            }
            ModelFooter()
        }
        .frame(width: 260)
        .background(Theme.sidebar)
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 1) }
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
        }
        ForEach(groups, id: \.0) { group, records in
            SectionLabel(title: group.title)
            ForEach(records) { RecordRow(record: $0) }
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
            HStack(spacing: 4) {
                Text(verbatim: "\(Format.clock(record.duration, compact: true)) · \(Format.listTime(record.createdAt))")
                if record.uploadFailed {
                    Text("· " + L("Upload failed")).fontWeight(.semibold).foregroundStyle(Theme.error)
                }
            }
            .font(.system(size: 11)).foregroundStyle(Theme.secondary)
        }
        .onTapGesture { app.open(record.id) }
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
            Text(verbatim: "\(Format.clock(app.live?.transcriber.duration ?? 0)) · \(L("Recording"))")
                .font(.system(size: 11)).foregroundStyle(Theme.secondary)
        }
    }
}

struct RowShell<Content: View>: View {
    let selected: Bool
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(selected ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }
}

// ─── 底部：模型芯片 + 设置 ──────────────────────────────────────────

private struct ModelFooter: View {
    @Environment(AppStore.self) private var app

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
            }
            .buttonStyle(.plain)
            Button { app.sheet = .settings } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 15))
                    .frame(width: 36, height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Settings"))
        }
        .padding(12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

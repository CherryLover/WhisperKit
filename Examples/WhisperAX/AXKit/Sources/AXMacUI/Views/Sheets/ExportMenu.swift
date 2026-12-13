import AppKit
import SwiftUI
import UniformTypeIdentifiers

// ┌──────────────────────────────────────────────────────────────────┐
// │ 06 导出：txt / md / srt / vtt / wav + 包含时间戳 + 再上传一次         │
// │ 选格式 → 保存面板 → 写文件。内容由 Exporter 纯函数生成。              │
// │ 以窗口内浮层呈现（ResultView.exportLayer），与设计稿一致。             │
// └──────────────────────────────────────────────────────────────────┘

struct ExportMenu: View {
    @Environment(AppStore.self) private var app
    @Environment(\.openSettings) private var openSettings
    @AppStorage("ax.exportTimestamps") private var timestamps = true
    let record: Record
    /// 选完一项后关闭浮层。
    var onDone: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("Export as")).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 4)
            ForEach(formats) { format in
                MenuRow(title: format.title, trailing: ".\(format.fileExtension)") { onDone(); save(format) }
            }
            Divider().padding(.vertical, 6).padding(.horizontal, 4)
            HStack {
                Text(L("Include timestamps"))
                Spacer()
                Toggle("", isOn: $timestamps).labelsHidden()
                    .toggleStyle(.switch).controlSize(.small).tint(Theme.toggleGreen)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10).frame(height: 34)
            MenuRow(title: L("Upload again"), trailing: "") { onDone(); reupload() }
        }
        .padding(6)
        .frame(width: 260)
    }

    /// 没配置上传地址时直接带去设置页，而不是给一个灰按钮。
    private func reupload() {
        guard Uploader.Endpoints.current().isEmpty else { app.upload(record.id); return }
        SettingsTab.upload.select()
        openSettings()
    }

    /// 没有存档音频时不提供 wav。
    private var formats: [ExportFormat] {
        ExportFormat.allCases.filter { $0 != .wav || app.store.hasAudio(record.id) }
    }

    private func save(_ format: ExportFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(record.title).\(format.fileExtension)"
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let data = format == .wav
            ? (try? Data(contentsOf: app.store.audioURL(record.id)))
            : Data(Exporter.render(record, as: format, timestamps: timestamps).utf8)
        try? data?.write(to: url, options: .atomic)
    }
}

private struct MenuRow: View {
    let title: String
    let trailing: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                Text(verbatim: trailing).foregroundStyle(Theme.secondary)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10).frame(height: 34)
            .background(hovering ? Theme.chip : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

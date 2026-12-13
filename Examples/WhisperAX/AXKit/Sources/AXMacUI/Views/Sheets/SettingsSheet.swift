import AXEngine
import AXWhisper
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 设置：识别 · 菜单栏 · 完成后自动上传 · 高级（专业项收在这里）           │
// │ 全部是 @AppStorage，键见 Prefs；上传四个键与旧版共享。                 │
// └──────────────────────────────────────────────────────────────────┘

struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: L("Settings")) { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    RecognitionSection()
                    MenuBarSection()
                    UploadSection()
                    AdvancedSection()
                }
                .padding(.horizontal, 20).padding(.bottom, 20)
            }
        }
        .frame(width: 480, height: 700)
        .background(Theme.sheet)
    }
}

// ─── 识别 ──────────────────────────────────────────────────────────

private struct RecognitionSection: View {
    @Environment(AppStore.self) private var app
    @AppStorage(Prefs.language) private var language = ""
    @AppStorage(Prefs.translate) private var translate = false
    @AppStorage(Prefs.showTimestamps) private var timestamps = true

    var body: some View {
        SettingsTitle(text: L("Recognition"))
        SettingsGroup {
            SettingsRow(title: L("Language")) {
                Picker("", selection: $language) {
                    ForEach(LanguageMenu.codes, id: \.self) { Text(Format.language($0)).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            SettingsRow(title: L("Also translate to English"), note: whisper ? nil : L("Whisper models only")) {
                Toggle("", isOn: $translate).tint(Theme.toggleGreen).disabled(!whisper)
            }
            SettingsRow(title: L("Show timestamps"), last: true) { Toggle("", isOn: $timestamps).tint(Theme.toggleGreen) }
        }
    }

    private var whisper: Bool { app.registry.selected?.runtime != .mlx }
}

// ─── 菜单栏快速录音 ────────────────────────────────────────────────

private struct MenuBarSection: View {
    @AppStorage(Prefs.menuBarIcon) private var icon = true
    @AppStorage(Prefs.quickHotKey) private var hotKey = true
    @AppStorage(Prefs.recordingBubble) private var bubble = true

    var body: some View {
        SettingsTitle(text: L("Menu bar"))
        SettingsGroup {
            SettingsRow(title: L("Show menu bar icon")) { Toggle("", isOn: $icon).tint(Theme.toggleGreen) }
            SettingsRow(title: L("Quick record with ⌥ Space"),
                        note: L("From any app; the result is copied to the clipboard")) {
                Toggle("", isOn: $hotKey).tint(Theme.toggleGreen)
            }
            SettingsRow(title: L("Show floating bubble while recording"),
                        note: L("Waveform and live text at the bottom of the screen, above other apps"), last: true) {
                Toggle("", isOn: $bubble).tint(Theme.toggleGreen)
            }
        }
    }
}

// ─── 上传 ──────────────────────────────────────────────────────────

private struct UploadSection: View {
    @Environment(AppStore.self) private var app
    @AppStorage(Prefs.enableTextUpload) private var textOn = false
    @AppStorage(Prefs.textUploadURL) private var textURL = ""
    @AppStorage(Prefs.enableAudioUpload) private var audioOn = false
    @AppStorage(Prefs.audioUploadURL) private var audioURL = ""

    var body: some View {
        SettingsTitle(text: L("Upload automatically when done"))
        SettingsGroup {
            UploadChannel(title: L("Upload text"), isOn: $textOn, url: $textURL)
            UploadChannel(title: L("Upload audio (WAV)"), isOn: $audioOn, url: $audioURL, last: true)
        }
        if let line = lastUpload {
            Text(line.text).font(.system(size: 12))
                .foregroundStyle(line.ok ? Theme.green : Theme.error).padding(.horizontal, 4)
        }
    }

    /// 最近一次上传结果（取最新一条带上传记录的历史）。
    private var lastUpload: (text: String, ok: Bool)? {
        guard let report = app.records.compactMap(\.upload).max(by: { $0.at < $1.at }) else { return nil }
        let parts = report.channels.map { c in
            "\(c.kind == .text ? L("Text") : L("Audio")) \(c.ok ? "✓" : "✗") \(c.detail)"
        }
        let when = report.at.formatted(.relative(presentation: .named))
        return (L("Last upload: %@", parts.joined(separator: " · ") + " · " + when), !report.failed)
    }
}

private struct UploadChannel: View {
    let title: String
    @Binding var isOn: Bool
    @Binding var url: String
    var last = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                Spacer()
                Toggle("", isOn: $isOn).tint(Theme.toggleGreen)
            }
            if isOn {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Endpoint URL")).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    TextField("https://example.com/transcripts", text: $url)
                        .textFieldStyle(.roundedBorder).font(.system(size: 13))
                }
            }
        }
        .font(.system(size: 14))
        .padding(.horizontal, 16).padding(.vertical, 12)
        .overlay(alignment: .bottom) { if !last { Rectangle().fill(Theme.chip).frame(height: 1) } }
    }
}

// ─── 高级 ──────────────────────────────────────────────────────────

private struct AdvancedSection: View {
    @AppStorage(Prefs.compute) private var compute = WhisperTuning.Compute.auto.rawValue
    @AppStorage(Prefs.keepAudio) private var keepAudio = true

    var body: some View {
        SettingsTitle(text: L("Advanced"))
        SettingsGroup {
            SettingsRow(title: L("Run on")) {
                Picker("", selection: $compute) {
                    ForEach(WhisperTuning.Compute.allCases, id: \.rawValue) { Text(title($0)).tag($0.rawValue) }
                }
                .labelsHidden().fixedSize()
            }
            SettingsRow(title: L("Keep original audio"),
                        note: keepAudio ? nil : L("New records can't be played back or exported as WAV")) {
                Toggle("", isOn: $keepAudio).tint(Theme.toggleGreen)
            }
            SettingsRow(title: L("Speaker separation"), last: true) {
                Text(L("Coming soon")).foregroundStyle(Theme.faint)
            }
        }
        Text(L("Most people never need to change these. Speaker separation will download an extra model."))
            .font(.system(size: 12)).lineSpacing(3).foregroundStyle(Theme.secondary).padding(.horizontal, 4)
    }

    private func title(_ c: WhisperTuning.Compute) -> String {
        switch c {
        case .auto: L("Auto (recommended)")
        case .neuralEngine: L("Neural Engine")
        case .gpu: L("GPU")
        case .cpu: L("CPU only")
        }
    }
}

// ─── 共用小部件 ────────────────────────────────────────────────────

private struct SettingsTitle: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
            .padding(.horizontal, 4).padding(.top, 10)
    }
}

private struct SettingsGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
            .toggleStyle(.switch)
    }
}

private struct SettingsRow<Trailing: View>: View {
    let title: String
    var note: String?
    var last = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let note { Text(note).font(.system(size: 11)).foregroundStyle(Theme.secondary) }
            }
            Spacer()
            trailing.foregroundStyle(Theme.muted)
        }
        .font(.system(size: 14))
        .padding(.horizontal, 16).frame(minHeight: 48)
        .overlay(alignment: .bottom) { if !last { Rectangle().fill(Theme.chip).frame(height: 1) } }
    }
}

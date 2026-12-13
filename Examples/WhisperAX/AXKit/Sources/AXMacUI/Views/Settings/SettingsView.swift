import AXEngine
import AXWhisper
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 设置窗口（SwiftUI Settings scene：App 菜单「设置…」/ ⌘, / 侧栏按钮）   │
// │                                                                  │
// │   通用 · 录音 · 快捷键 · 上传 · 高级                                 │
// │                                                                  │
// │ 全部是 @AppStorage，键见 Prefs；上传四个键与旧版共享。                 │
// │ 停在哪个 tab 也是偏好（Prefs.settingsTab）：「检查地址」可直接带去上传。 │
// └──────────────────────────────────────────────────────────────────┘

enum SettingsTab: String {
    case general, recording, shortcuts, upload, advanced

    /// 让设置窗口停在这个 tab（已打开则立即切换，否则下次打开时生效）。
    func select() { UserDefaults.standard.set(rawValue, forKey: Prefs.settingsTab) }
}

struct SettingsView: View {
    @AppStorage(Prefs.settingsTab) private var tab = SettingsTab.general.rawValue

    var body: some View {
        TabView(selection: $tab) {
            GeneralTab().tabItem { Label(L("General"), systemImage: "gearshape") }
                .tag(SettingsTab.general.rawValue)
            RecordingTab().tabItem { Label(L("Record"), systemImage: "mic") }
                .tag(SettingsTab.recording.rawValue)
            ShortcutsTab().tabItem { Label(L("Shortcuts"), systemImage: "keyboard") }
                .tag(SettingsTab.shortcuts.rawValue)
            UploadTab().tabItem { Label(L("Upload"), systemImage: "arrow.up.circle") }
                .tag(SettingsTab.upload.rawValue)
            AdvancedTab().tabItem { Label(L("Advanced"), systemImage: "wrench.and.screwdriver") }
                .tag(SettingsTab.advanced.rawValue)
        }
        .foregroundStyle(Theme.ink)
    }
}

// ─── 通用：识别 + 存档 ──────────────────────────────────────────────

private struct GeneralTab: View {
    @Environment(AppStore.self) private var app
    @AppStorage(Prefs.language) private var language = ""
    @AppStorage(Prefs.translate) private var translate = false
    @AppStorage(Prefs.showTimestamps) private var timestamps = true
    @AppStorage(Prefs.keepAudio) private var keepAudio = true

    var body: some View {
        SettingsPage {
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
            SettingsTitle(text: L("Storage"))
            SettingsGroup {
                SettingsRow(title: L("Keep original audio"),
                            note: keepAudio ? nil : L("New records can't be played back or exported as WAV"), last: true) {
                    Toggle("", isOn: $keepAudio).tint(Theme.toggleGreen)
                }
            }
        }
    }

    private var whisper: Bool { app.registry.selected?.runtime != .mlx }
}

// ─── 录音：麦克风 · 菜单栏 ──────────────────────────────────────────

private struct RecordingTab: View {
    @AppStorage(Prefs.micDevice) private var mic = ""
    @AppStorage(Prefs.menuBarIcon) private var icon = true
    @AppStorage(Prefs.recordingBubble) private var bubble = true
    @AppStorage(Prefs.quickCombo) private var quick = KeyCombo.quickDefault.encoded

    var body: some View {
        SettingsPage {
            SettingsTitle(text: L("Microphone"))
            SettingsGroup {
                SettingsRow(title: L("Input device"), last: true) {
                    Picker("", selection: $mic) {
                        Text(L("Default microphone")).tag("")
                        ForEach(AudioDevices.inputs()) { Text($0.name).tag($0.uid) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            SettingsTitle(text: L("While recording"))
            SettingsGroup {
                SettingsRow(title: L("Show menu bar icon"), note: L("Quick record from the menu bar, even with the window closed")) {
                    Toggle("", isOn: $icon).tint(Theme.toggleGreen)
                }
                SettingsRow(title: L("Show floating bubble while recording"),
                            note: L("Waveform and live text at the bottom of the screen, above other apps")) {
                    Toggle("", isOn: $bubble).tint(Theme.toggleGreen)
                }
                SettingsRow(title: L("Quick record shortcut"), last: true) {
                    Button(KeyCombo.stored(quick)?.display ?? L("Not set")) { SettingsTab.shortcuts.select() }
                        .buttonStyle(.axLink)
                }
            }
        }
    }
}

// ─── 上传 ──────────────────────────────────────────────────────────

private struct UploadTab: View {
    @Environment(AppStore.self) private var app
    @AppStorage(Prefs.enableTextUpload) private var textOn = false
    @AppStorage(Prefs.textUploadURL) private var textURL = ""
    @AppStorage(Prefs.enableAudioUpload) private var audioOn = false
    @AppStorage(Prefs.audioUploadURL) private var audioURL = ""

    var body: some View {
        SettingsPage {
            SettingsTitle(text: L("Upload automatically when done"))
            SettingsGroup {
                UploadChannel(title: L("Upload text"), isOn: $textOn, url: $textURL)
                UploadChannel(title: L("Upload audio (WAV)"), isOn: $audioOn, url: $audioURL, last: true)
            }
            if let line = lastUpload {
                SettingsNote(text: line.text, color: line.ok ? Theme.green : Theme.error)
            }
        }
        .motion(Motion.snappy, value: lastUpload?.text)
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

// ─── 高级 ──────────────────────────────────────────────────────────

private struct AdvancedTab: View {
    @AppStorage(Prefs.compute) private var compute = WhisperTuning.Compute.auto.rawValue

    var body: some View {
        SettingsPage {
            SettingsTitle(text: L("Advanced"))
            SettingsGroup {
                SettingsRow(title: L("Run on")) {
                    Picker("", selection: $compute) {
                        ForEach(WhisperTuning.Compute.allCases, id: \.rawValue) { Text(title($0)).tag($0.rawValue) }
                    }
                    .labelsHidden().fixedSize()
                }
                SettingsRow(title: L("Speaker separation"), last: true) {
                    Text(L("Coming soon")).foregroundStyle(Theme.faint)
                }
            }
            SettingsNote(text: L("Most people never need to change these. Speaker separation will download an extra model."))
        }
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

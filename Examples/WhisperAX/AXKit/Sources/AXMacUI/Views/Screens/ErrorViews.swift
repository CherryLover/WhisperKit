import AppKit
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 07 异常状态（就地显示，不弹窗）                                       │
// │   MicDeniedView  点录音时没有麦克风权限 → 替换主区域（文案 MicAccess）│
// │   NoSpeechView   结果为空 → 替换结果区域                             │
// │ 上传失败见 ResultBar，模型下载失败见 DownloadAction。                  │
// └──────────────────────────────────────────────────────────────────┘

struct MicDeniedView: View {
    @Environment(AppStore.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            PageHeader { Text(L("New recording")).font(.system(size: 14, weight: .semibold)); Spacer() }
            ErrorPanel(icon: "mic.slash", tint: Theme.error, wash: Theme.errorWash,
                       title: MicAccess.title, message: MicAccess.message) {
                Button(L("Open System Settings")) { MicAccess.openSettings() }.buttonStyle(.axPrimary)
                Button(L("Back")) { app.route = .home }.buttonStyle(.axSecondary)
            }
        }
    }
}

/// 麦克风权限引导的说明与跳转：录音页（MicDeniedView）与设置 › 录音 共用。
enum MicAccess {
    static var title: String { L("Microphone access is needed to record") }
    static var message: String {
        L("Turn on WhisperAX in System Settings › Privacy & Security › Microphone, then come back and click record. Transcribing files is not affected.")
    }

    static func openSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
        NSWorkspace.shared.open(url)
    }
}

struct NoSpeechView: View {
    @Environment(AppStore.self) private var app
    let record: Record

    var body: some View {
        ErrorPanel(icon: "waveform.path", tint: Color(hex: 0x3A3A37), wash: Theme.chip,
                   title: L("No speech was heard in this recording"), message: message) {
            Button(L("Record again")) { app.delete(record.id); app.startRecording() }.buttonStyle(.axPrimary)
            Button(L("Delete this record")) { app.delete(record.id) }.buttonStyle(.axSecondary)
        }
    }

    private var message: String {
        guard record.source == .recording else { return L("The file may be silent or contain only music.") }
        let device = AudioDevices.resolve(UserDefaults.standard.string(forKey: Prefs.micDevice) ?? "")?.name
        return L("The current input device is “%@”. If you use an external microphone, switch to it while recording.",
                 device ?? L("Default microphone"))
    }
}

/// 居中的「图标 + 标题 + 说明 + 按钮」面板。
struct ErrorPanel<Actions: View>: View {
    let icon: String
    let tint: Color
    let wash: Color
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 22, weight: .medium)).foregroundStyle(tint)
                .frame(width: 52, height: 52).background(wash, in: Circle())
            Text(title).font(.system(size: 16, weight: .bold))
            Text(message).font(.system(size: 13)).lineSpacing(4).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center).frame(maxWidth: 420)
            HStack(spacing: 8) { actions }.padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

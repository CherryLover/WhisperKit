import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 02 就绪：大红录音键 + 拖放区。拖放由根视图全窗口接收，这里只是提示。   │
// └──────────────────────────────────────────────────────────────────┘

struct HomeView: View {
    @Environment(AppStore.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            PageHeader { Text(L("New recording")).font(.system(size: 14, weight: .semibold)); Spacer() }
            dropZone.padding(24)
            PrivacyLine().frame(height: 40)
        }
    }

    private var dropZone: some View {
        VStack(spacing: 18) {
            RecordButton { app.startRecording() }
            Text(L("Click to start recording")).font(.system(size: 18, weight: .semibold))
            HStack(spacing: 4) {
                Text(L("Or drop audio or video files here ·"))
                Button(L("Choose file")) { app.chooseFile() }
                    .buttonStyle(AXPressStyle(lift: 0, scale: 1)).underline().foregroundStyle(Theme.ink)
            }
            .font(.system(size: 13)).foregroundStyle(Theme.secondary)
            HStack(spacing: 20) {
                KeyHint(key: "⌘ R", label: L("Record"))
                KeyHint(key: "⌘ O", label: L("Open file"))
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color(hex: 0xD6D6D0), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
    }
}

/// 首页底部隐私提示：只有两种说法，跟着当前模型走（设计稿 ModeIndicators）。
private struct PrivacyLine: View {
    @Environment(AppStore.self) private var app

    var body: some View {
        HStack(spacing: 6) {
            if let model = app.registry.selected, model.capabilities.uploadsAudio {
                Image(systemName: "cloud")
                Text(app.registry.state(model.id) == .installed ? L("Audio is uploaded to Google for recognition")
                                                                : L("Audio is uploaded to Google for recognition · unavailable right now"))
            } else {
                Image(systemName: "lock")
                Text(L("All transcription happens on this Mac"))
            }
            Button(L("Change model")) { app.sheet = .models }
                .buttonStyle(.plain).underline().foregroundStyle(Theme.ink).padding(.leading, 4)
        }
        .font(.system(size: 12))
        .foregroundStyle(tint)
    }

    private var tint: Color {
        guard let model = app.registry.selected, model.capabilities.uploadsAudio else { return Color(hex: 0x4A4A46) }
        return app.registry.state(model.id) == .installed ? CloudColors.cloudInk : CloudColors.warnInk
    }
}

/// 96pt 红色圆形录音键：悬停微放大、按下回弹；红圆进入录音页时收成底栏的红点（morph）。
struct RecordButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "mic")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 96, height: 96)
                .background { Circle().fill(Theme.red).morph(Morphs.recordLight) }
                .shadow(color: Theme.red.opacity(0.28), radius: 10, y: 6)
        }
        .buttonStyle(.axRecord)
        .help(L("Start recording"))
    }
}

struct KeyHint: View {
    let key: String
    let label: String

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: key)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(hex: 0xD6D6D0)))
            Text(label)
        }
        .font(.system(size: 12)).foregroundStyle(Theme.secondary)
    }
}

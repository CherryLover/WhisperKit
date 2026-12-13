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
            Label(L("All transcription happens on this Mac"), systemImage: "lock")
                .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                .frame(height: 40)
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

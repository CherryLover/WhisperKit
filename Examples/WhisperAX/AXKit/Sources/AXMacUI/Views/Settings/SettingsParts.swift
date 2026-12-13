import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 设置窗口的积木：页 · 分组标题 · 白色圆角分组 · 行 · 脚注 · 上传通道     │
// │ 视觉沿用设计稿 Settings：米灰底 + 白卡片 + 细分隔线。                  │
// └──────────────────────────────────────────────────────────────────┘

/// 一个 tab 的内容：固定宽度，高度随内容，设置窗口按 tab 自动伸缩。
struct SettingsPage<Content: View>: View {
    var width: CGFloat = 500
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 20)
            .frame(width: width, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.sheet)
    }
}

struct SettingsTitle: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
            .padding(.horizontal, 4).padding(.top, 10)
    }
}

struct SettingsGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
            .toggleStyle(.switch)
    }
}

struct SettingsRow<Trailing: View>: View {
    let title: String
    var note: String?
    var last = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let note {
                    Text(note).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                        .transition(MotionTransition.rise)
                }
            }
            Spacer()
            trailing.foregroundStyle(Theme.muted)
        }
        .font(.system(size: 14))
        .padding(.horizontal, 16).frame(minHeight: 48)
        .overlay(alignment: .bottom) { if !last { Rectangle().fill(Theme.chip).frame(height: 1) } }
        .motion(Motion.snappy, value: note)
    }
}

/// 分组下方的一行小字（说明、上次上传结果、快捷键冲突提示）。
struct SettingsNote: View {
    let text: String
    var color = Theme.secondary

    var body: some View {
        Text(text).font(.system(size: 12)).lineSpacing(3).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
            .transition(MotionTransition.rise)
    }
}

struct UploadChannel: View {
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
                .transition(MotionTransition.row)
            }
        }
        .motion(Motion.snappy, value: isOn)
        .font(.system(size: 14))
        .padding(.horizontal, 16).padding(.vertical, 12)
        .overlay(alignment: .bottom) { if !last { Rectangle().fill(Theme.chip).frame(height: 1) } }
    }
}

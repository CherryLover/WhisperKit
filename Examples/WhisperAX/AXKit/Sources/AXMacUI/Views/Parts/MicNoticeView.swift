import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ MicNoticeView：换麦克风后的短暂提示（录音页 · 设置 › 录音 共用）       │
// │   成功「已切换到 xxx」停 2.5 s；失败「无法切换…已退回」停 4 s。         │
// │ 模型只给最新一次结果（MicNotice 带 id），显示多久由视图自己决定。       │
// └──────────────────────────────────────────────────────────────────┘

struct MicNoticeView: View {
    let notice: MicNotice?
    @State private var shown: MicNotice?

    var body: some View {
        ZStack {
            if let shown {
                Label(text(shown), systemImage: shown.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(shown.ok ? Theme.green : Theme.error)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(shown.ok ? Theme.chip : Theme.errorWash, in: Capsule())
                    .transition(MotionTransition.rise)
            }
        }
        .motion(Motion.snappy, value: shown)
        .task(id: notice?.id) { await flash(notice) }
    }

    private func flash(_ notice: MicNotice?) async {
        shown = notice
        guard let notice else { return }
        try? await Task.sleep(for: .seconds(notice.ok ? 2.5 : 4))
        guard !Task.isCancelled else { return }
        shown = nil
    }

    private func text(_ notice: MicNotice) -> String {
        notice.ok ? L("Switched to %@", notice.name)
            : L("Couldn't switch to %@ — kept the previous microphone", notice.name)
    }
}

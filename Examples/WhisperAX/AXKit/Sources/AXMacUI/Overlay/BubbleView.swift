import AppKit
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 录音悬浮气泡（纯视图，380pt 宽，圆角 22 = 单行时正好是胶囊）           │
// │                                                                  │
// │   ╭ ● 00:42  ▁▃▅▇▅▃▁▂▄▆▄▂            ■ ╮   ■ = 停止，悬停才出现     │
// │   ╰ …已定稿黑字 识别中灰字（单行，截断留末尾）╯  没字时这一行不存在     │
// │                                                                  │
// │ 只读 LiveSession 已有的 levels / transcriber，不另开采集。            │
// │ 尺寸变化经 resized 回报控制器，由它把面板贴回屏幕底部居中。            │
// └──────────────────────────────────────────────────────────────────┘

/// 气泡与控制器之间唯一的共享状态。
@MainActor @Observable
final class BubbleModel {
    /// 淡出期间保留最后一个会话，气泡带着最后一帧消失。
    var session: LiveSession?
    var hovering = false
}

struct BubbleView: View {
    static let width: CGFloat = 380
    static let radius: CGFloat = 22

    let model: BubbleModel
    var stop: () -> Void
    var resized: (CGSize) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let session = model.session {
                BubbleTopRow(session: session, showsStop: model.hovering, stop: stop)
                BubbleLine(transcriber: session.transcriber)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .frame(width: Self.width, alignment: .leading)
        .background(BubbleMaterial())
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: \.size, action: resized)
    }
}

// ─── 第一行：红点 · 计时 ·（已暂停）· 波纹 · 停止 ────────────────────

private struct BubbleTopRow: View {
    let session: LiveSession
    let showsStop: Bool
    var stop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(session.isPaused ? Color.secondary : Theme.red).frame(width: 8, height: 8)
            Text(Format.clock(session.transcriber.duration))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
            if session.isPaused {
                Text(L("Paused")).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            BubbleWave(levels: session.levels, live: !session.isPaused)
            stopButton
        }
        .frame(height: 22)
    }

    /// 常驻占位、只切透明度：悬停出现时不挤动波纹。
    private var stopButton: some View {
        Button(action: stop) {
            RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 8, height: 8)
                .frame(width: 22, height: 22)
                .background(Theme.red, in: Circle())
        }
        .buttonStyle(.plain)
        .help(L("Stop"))
        .opacity(showsStop ? 1 : 0)
        .allowsHitTesting(showsStop)
        .animation(.easeOut(duration: 0.15), value: showsStop)
    }
}

/// 居中对称的波纹：最近的电平在最右，不足的格子在左侧补平。
private struct BubbleWave: View {
    static let bars = 48

    let levels: [Float]
    let live: Bool

    var body: some View {
        let shown = [Float](repeating: 0, count: max(0, Self.bars - levels.count)) + levels.suffix(Self.bars)
        HStack(spacing: 2) {
            ForEach(shown.indices, id: \.self) { i in
                Capsule().frame(width: 2.5, height: 3 + CGFloat(shown[i]) * 19)
            }
        }
        .foregroundStyle(live ? Theme.red : Color.secondary)
        .opacity(live ? 1 : 0.5)
        .frame(maxWidth: .infinity, maxHeight: 22)
        .animation(.linear(duration: 0.08), value: levels)
    }
}

// ─── 第二行：最新的一行字 ──────────────────────────────────────────

private struct BubbleLine: View {
    let transcriber: LiveTranscriber

    var body: some View {
        // 只取最后两段定稿：单行只显示末尾，没必要拼全文
        let done = Array(transcriber.confirmed.suffix(2)).joinedText
        let pending = transcriber.hypothesis.trimmingCharacters(in: .whitespaces)
        if !(done + pending).isEmpty {
            (Text(done) + Text(TextJoin.separator(done.last, pending.first) + pending).foregroundColor(.secondary))
                .font(.system(size: 14))
                .lineLimit(1).truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentTransition(.interpolate)
                .animation(.easeOut(duration: 0.25), value: done + pending)
                .transition(.opacity)
        }
    }
}

// ─── 背景：跟随深浅色的毛玻璃 ──────────────────────────────────────

private struct BubbleMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active          // App 不在前台时也保持毛玻璃，不退化成灰底
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

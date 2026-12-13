import AppKit
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 08 菜单栏快速录音面板（360pt 宽）                                    │
// │                                                                  │
// │   ┌ ● 快速录音  00:09                    Large v3 Turbo ┐         │
// │   │ 已定稿黑字 + 识别中灰字                              │         │
// │   ├ 再按 ⌥ Space 结束 · Esc 放弃          [完成并复制]   ┤         │
// │                                                                  │
// │ 四种状态 = AppStore.quickPhase：空闲 · 录音中 · 整理中 · 已复制。     │
// └──────────────────────────────────────────────────────────────────┘

struct QuickPanel: View {
    @Environment(AppStore.self) private var app
    var openMain: () -> Void

    var body: some View {
        Group {
            switch app.quickPhase {
            case .idle: QuickIdle(openMain: openMain)
            case .live(let session): QuickLive(session: session)
            case .finishing(let work): QuickFinishing(work: work)
            case .copied(let text): QuickCopied(empty: text.isEmpty)
            }
        }
        .transition(.opacity)                // 面板尺寸由 NSPopover 自己平滑；内容只交叉淡化
        .motion(Motion.snappy, value: app.quickStep)
        .frame(width: 360)
        .background(Color.white)            // 盖住 popover 的半透明材质，与设计稿白底一致
        .foregroundStyle(Theme.ink)
    }
}

// ─── 页头：状态点 · 标题 · 计时 · 当前模型 ──────────────────────────

private struct QuickHeader: View {
    @Environment(AppStore.self) private var app
    var recording = false
    var clock: String?

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(recording ? Theme.red : Theme.control).frame(width: 8, height: 8)
            Text(L("Quick recording")).font(.system(size: 13, weight: .semibold))
            if let clock {
                Text(clock).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.secondary)
                    .rollingNumber(clock)
            }
            Spacer()
            Text(app.registry.selected?.displayName ?? L("No model"))
                .font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1)
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
    }
}

/// 底栏：左侧提示，右侧按钮；浅灰底 + 顶部分隔线。
private struct QuickFooter<Trailing: View>: View {
    let hint: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(hint).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Color(hex: 0xF7F7F4))
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

// ─── 录音中 ────────────────────────────────────────────────────────

private struct QuickLive: View {
    @Environment(AppStore.self) private var app
    @AppStorage(Prefs.quickCombo) private var quick = KeyCombo.quickDefault.encoded
    let session: LiveSession

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            QuickHeader(recording: true, clock: Format.clock(session.transcriber.duration))
            text.padding(.horizontal, 16).padding(.bottom, 14)
            QuickFooter(hint: hint) {
                Button(L("Done & copy")) { app.finishQuick() }
                    .buttonStyle(AXButtonStyle(kind: .primary, height: 28))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// 只留最后几行：面板很小，最新的话最重要。
    private var text: some View {
        let t = session.transcriber
        let placeholder = t.confirmed.isEmpty && t.hypothesis.isEmpty
        return (Text(t.confirmed.joinedText) + Text(placeholder ? L("Listening…") : t.hypothesis)
            .foregroundColor(Theme.pending))
            .font(.system(size: 15)).lineSpacing(5)
            .lineLimit(6).truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.interpolate)    // 定稿时灰字转黑
            .motion(value: t.confirmed.count)
    }

    private var hint: String {
        guard session.copyWhenDone else { return L("Recording from the main window") }
        return KeyCombo.stored(quick).map { L("Press %@ again to finish · Esc to discard", $0.display) } ?? L("Esc to discard")
    }
}

// ─── 整理全文 ──────────────────────────────────────────────────────

private struct QuickFinishing: View {
    let work: WorkState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            QuickHeader(clock: Format.clock(work.duration))
            VStack(alignment: .leading, spacing: 10) {
                Text(L("Finishing the transcript…")).font(.system(size: 15))
                ProgressTrack(fraction: work.fraction, height: 4)
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
    }
}

// ─── 已复制（2 秒后收起）──────────────────────────────────────────

private struct QuickCopied: View {
    let empty: Bool
    @State private var appeared = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: empty ? "exclamationmark.circle" : "checkmark")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(empty ? Color(hex: 0xF2B8B5) : Color(hex: 0x7BD88F))
                .symbolEffect(.bounce, value: appeared)
                .onAppear { appeared = true }
            Text(empty ? L("No speech detected — nothing copied") : L("Copied to clipboard · also saved to history"))
                .font(.system(size: 13))
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Theme.ink)
    }
}

// ─── 空闲 ──────────────────────────────────────────────────────────

private struct QuickIdle: View {
    @Environment(AppStore.self) private var app
    @AppStorage(Prefs.quickCombo) private var quick = KeyCombo.quickDefault.encoded
    var openMain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            QuickHeader()
            Text(ready ? intro : L("No model yet. Open WhisperAX to download one."))
                .font(.system(size: 13)).lineSpacing(4).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.bottom, 14)
            QuickFooter(hint: "") {
                Button(L("Open WhisperAX"), action: openMain).buttonStyle(.axLink)
                Button(L("Quit")) { NSApp.terminate(nil) }.buttonStyle(.axLink)
                Button(L("Start recording")) { app.startRecording(copyWhenDone: true) }
                    .buttonStyle(AXButtonStyle(kind: .primary, height: 28))
                    .disabled(!ready || app.isBusy)
            }
        }
    }

    private var ready: Bool { app.registry.selected != nil }

    /// 快捷键可在设置里改 / 清除，说明文字跟着走。
    private var intro: String {
        guard let combo = KeyCombo.stored(quick) else {
            return L("Click Start recording to talk. When you finish, the text lands on your clipboard, ready for ⌘V.")
        }
        return L("Press %@ in any app to start talking. Press it again to finish — the text lands on your clipboard, ready for ⌘V.", combo.display)
    }
}

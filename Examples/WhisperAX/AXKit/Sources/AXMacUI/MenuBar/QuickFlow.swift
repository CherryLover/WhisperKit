import AppKit
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ 快速录音：菜单栏 / ⌥Space 的流程，只是 AppStore 录音流程的薄壳         │
// │                                                                  │
// │   toggleQuick ─► startRecording(copyWhenDone: true)               │
// │              └─► stopRecording ─► runWork ─► finish ─┬► 历史 + 上传 │
// │                                                      └► 剪贴板     │
// │   cancelQuick ─► discardRecording（Esc：不识别、不保存）            │
// │                                                                  │
// │ 没有第二套识别 / 保存 / 上传：复制只是 finish 末尾多做的一件事。       │
// └──────────────────────────────────────────────────────────────────┘

extension AppStore {
    /// 菜单栏面板此刻该显示什么。
    enum QuickPhase {
        case idle
        case live(LiveSession)
        case finishing(WorkState)
        case copied(String)
    }

    /// 菜单栏面板换形态的动画键（只看是哪一态，不看内容）。
    var quickStep: Int {
        switch quickPhase {
        case .idle: 0
        case .live: 1
        case .finishing: 2
        case .copied: 3
        }
    }

    var quickPhase: QuickPhase {
        if let text = quickCopied { return .copied(text) }
        if let live { return .live(live) }
        if let work, work.copyWhenDone { return .finishing(work) }
        return .idle
    }

    /// ⌥Space：没在录就开始，正在录就完成并复制。
    func toggleQuick() {
        live == nil ? startRecording(copyWhenDone: true) : finishQuick()
    }

    /// 结束录音；无论从哪里发起的录音，结果都复制到剪贴板。
    func finishQuick() {
        live?.copyWhenDone = true
        stopRecording()
    }

    /// Esc：只放弃快速录音，主窗口发起的录音不受影响。
    func cancelQuick() {
        guard live?.copyWhenDone == true else { return }
        discardRecording()
    }

    /// 没识别出文字时不动剪贴板（不覆盖用户原有内容），面板提示「未复制」。
    func copyToClipboard(_ record: Record) {
        quickCopied = record.text
        guard !record.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(record.text, forType: .string)
    }
}

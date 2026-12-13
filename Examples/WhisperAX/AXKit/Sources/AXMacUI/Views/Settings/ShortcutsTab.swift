import AppKit
import Carbon.HIToolbox
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 快捷键 tab                                                        │
// │                                                                  │
// │   全局：快速录音 [⌥Space] ⊗ ↺   ← ShortcutRecorder 可改             │
// │   App 内：⌘R · ⌘O · ⌘N · ⌘,     ← 只展示（AppShortcuts）            │
// │                                                                  │
// │ 录制：点一下 ─► app.capturingShortcut（全局热键先让出）─► 按组合键     │
// │       ─► KeyCombo.problem 校验 ─┬ 有冲突：就地提示，继续等下一次按键  │
// │                                 └ 通过：写 Prefs ─► MenuBarController 重注册 │
// │       Esc 取消。注册失败（被别的 App 占用）由 app.quickKeyFailed 回报。 │
// └──────────────────────────────────────────────────────────────────┘

struct ShortcutsTab: View {
    @Environment(AppStore.self) private var app
    @AppStorage(Prefs.quickCombo) private var stored = KeyCombo.quickDefault.encoded
    @State private var problem: String?

    var body: some View {
        SettingsPage {
            SettingsTitle(text: L("Global"))
            SettingsGroup {
                SettingsRow(title: L("Quick record"), note: L("From any app; the result is copied to the clipboard"),
                            last: true) {
                    ShortcutRecorder(stored: $stored, problem: $problem)
                }
            }
            if let message { SettingsNote(text: message, color: Theme.error) }
            SettingsTitle(text: L("In WhisperAX"))
            SettingsGroup {
                ForEach(Array(AppShortcuts.all.enumerated()), id: \.element.id) { i, shortcut in
                    SettingsRow(title: shortcut.title, last: i == AppShortcuts.all.count - 1) {
                        KeyCap(text: shortcut.combo.display)
                    }
                }
            }
            SettingsNote(text: L("Shortcuts inside WhisperAX can't be changed yet."))
        }
        .motion(Motion.snappy, value: message)
    }

    /// 录制时的冲突优先；否则看当前组合有没有注册成功。
    private var message: String? {
        if let problem { return problem }
        guard app.quickKeyFailed, let combo = KeyCombo.stored(stored) else { return nil }
        return L("Couldn't register %@ — another app may be using it", combo.display)
    }
}

// ─── 按键录制控件 ──────────────────────────────────────────────────

private struct ShortcutRecorder: View {
    @Environment(AppStore.self) private var app
    @Binding var stored: String
    @Binding var problem: String?
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 2) {
            Button(action: toggle) {
                KeyCap(text: label, active: capturing, minWidth: 120)
            }
            .buttonStyle(.axPress)
            .focusEffectDisabled()
            .help(L("Click, then press the new shortcut. Esc cancels."))
            if !capturing, combo != nil {
                IconButton(systemName: "xmark.circle.fill", help: L("Clear")) { stored = "" }
                    .transition(MotionTransition.item)
            }
            if !capturing, stored != KeyCombo.quickDefault.encoded {
                IconButton(systemName: "arrow.uturn.backward", help: L("Restore default")) { restore() }
                    .transition(MotionTransition.item)
            }
        }
        .motion(Motion.snappy, value: "\(capturing)\(stored)")
        .onDisappear(perform: stop)
    }

    private var combo: KeyCombo? { KeyCombo.stored(stored) }
    private var capturing: Bool { monitor != nil }
    private var label: String { capturing ? L("Press shortcut…") : combo?.display ?? L("Not set") }

    private func toggle() { capturing ? stop() : start() }

    private func start() {
        problem = nil
        app.capturingShortcut = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
            return nil
        }
    }

    private func stop() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        app.capturingShortcut = false
    }

    /// Esc 取消；不能用的键 / 冲突就地提示并继续等；通过即保存。
    private func handle(_ event: NSEvent) {
        guard event.keyCode != UInt16(kVK_Escape) else { stop(); return }
        guard let next = KeyCombo(keyCode: event.keyCode, flags: event.modifierFlags) else {
            problem = L("This key can't be used")
            return
        }
        problem = next.problem()?.message
        guard problem == nil else { return }
        stored = next.encoded
        NSLog("[AXHotKey] recorded %@", next.display)
        stop()
    }

    /// 删掉偏好即回到注册的缺省值（⌥Space）。
    private func restore() {
        problem = nil
        UserDefaults.standard.removeObject(forKey: Prefs.quickCombo)
    }
}

/// 键帽：圆角描边的等宽小块；录制中高亮。
private struct KeyCap: View {
    let text: String
    var active = false
    var minWidth: CGFloat = 0

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 10)
            .frame(minWidth: minWidth, minHeight: 28)
            .background(active ? Theme.highlight : Theme.chip, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(active ? Theme.ink : Theme.control))
            .contentShape(Rectangle())
    }
}

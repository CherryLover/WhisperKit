import AppKit
import Carbon.HIToolbox
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ KeyCombo：一个快捷键 = Carbon 虚拟键码 + Carbon 修饰键掩码             │
// │                                                                  │
// │   NSEvent ──init(keyCode:flags:)──► KeyCombo ──encoded──► Prefs   │
// │                                       │                          │
// │                    display "⌥Space" ◄─┼─► problem（冲突校验）      │
// │                                       └─► HotKey（Carbon 注册）    │
// │                                                                  │
// │ 能用的键只认 keyNames 表：录制、解码、显示三处同一个真相源。           │
// │ App 内快捷键（⌘N / ⌘O / ⌘R / ⌘,）也用它描述：菜单、设置页、冲突校验共用。 │
// └──────────────────────────────────────────────────────────────────┘

struct KeyCombo: Hashable, Sendable {
    let key: UInt32
    let modifiers: UInt32

    init(key: Int, modifiers: Int = 0) {
        self.key = UInt32(key)
        self.modifiers = UInt32(modifiers)
    }

    static let quickDefault = KeyCombo(key: kVK_Space, modifiers: optionKey)
    static let escape = KeyCombo(key: kVK_Escape)
}

// ─── 编解码（UserDefaults 里存 "修饰键:键码"）──────────────────────

extension KeyCombo {
    var encoded: String { "\(modifiers):\(key)" }

    init?(encoded: String) {
        let parts = encoded.split(separator: ":", omittingEmptySubsequences: false).map { UInt32($0) }
        guard parts.count == 2, let mods = parts[0], let key = parts[1],
              Self.keyNames[key] != nil, mods & ~Self.modifierMask == 0 else { return nil }
        self.init(key: Int(key), modifiers: Int(mods))
    }

    /// 偏好里的原始值 → 快捷键：没存过 = 默认；"" = 用户清除了；坏值 = 回到默认。
    static func stored(_ raw: String?) -> KeyCombo? {
        guard let raw else { return quickDefault }
        return raw.isEmpty ? nil : KeyCombo(encoded: raw) ?? quickDefault
    }
}

// ─── 从按键事件录制 ────────────────────────────────────────────────

extension KeyCombo {
    /// 不在 keyNames 表里的键（如单独的修饰键、媒体键）返回 nil。
    init?(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        guard Self.keyNames[UInt32(keyCode)] != nil else { return nil }
        self.init(key: Int(keyCode), modifiers: Int(Self.carbon(flags)))
    }

    static func carbon(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        modifierTable.reduce(0) { flags.contains($1.flag) ? $0 | $1.carbon : $0 }
    }
}

// ─── 显示 ──────────────────────────────────────────────────────────

extension KeyCombo {
    /// 苹果惯用顺序 ⌃⌥⇧⌘ + 键名，例如 "⌥Space"、"⌘,"。
    var display: String {
        modifierTable.filter { modifiers & $0.carbon != 0 }.map(\.symbol).joined() + (Self.keyNames[key] ?? "?")
    }

    /// 给 SwiftUI 菜单用；只有单字符键名能转成 KeyEquivalent。
    var keyboardShortcut: KeyboardShortcut? {
        guard let name = Self.keyNames[key], name.count == 1 else { return nil }
        let mods = modifierTable.reduce(into: SwiftUI.EventModifiers()) { if modifiers & $1.carbon != 0 { $0.insert($1.swiftUI) } }
        return KeyboardShortcut(KeyEquivalent(Character(name.lowercased())), modifiers: mods)
    }
}

// ─── 冲突校验 ──────────────────────────────────────────────────────

extension KeyCombo {
    enum Problem: Equatable {
        case needsModifier
        case usedByApp(String)
        case usedBySystem

        var message: String {
            switch self {
            case .needsModifier: L("Use at least one of ⌘ ⌥ ⌃")
            case .usedByApp(let name): L("Already used by WhisperAX: %@", name)
            case .usedBySystem: L("Reserved by macOS")
            }
        }
    }

    /// 能否当全局快捷键：需要 ⌘/⌥/⌃（F 键除外），且不与 App 内或系统常用快捷键相撞。
    /// 被别的 App 占用只有注册时才知道，由 HotKey 报告。
    func problem(appShortcuts: [AppShortcut] = AppShortcuts.all) -> Problem? {
        if modifiers & Self.commandLike == 0, !Self.functionKeys.contains(key) { return .needsModifier }
        if let owner = appShortcuts.first(where: { $0.combo == self }) { return .usedByApp(owner.title) }
        return Self.systemReserved.contains(self) ? .usedBySystem : nil
    }
}

// ─── App 内快捷键（只展示，不可改）────────────────────────────────

struct AppShortcut: Identifiable {
    let title: String
    let combo: KeyCombo
    var id: String { combo.encoded }
}

enum AppShortcuts {
    static let newRecording = KeyCombo(key: kVK_ANSI_N, modifiers: cmdKey)
    static let openFile = KeyCombo(key: kVK_ANSI_O, modifiers: cmdKey)
    static let toggleRecording = KeyCombo(key: kVK_ANSI_R, modifiers: cmdKey)
    static let settings = KeyCombo(key: kVK_ANSI_Comma, modifiers: cmdKey)

    static var all: [AppShortcut] {
        [AppShortcut(title: L("Start / stop recording"), combo: toggleRecording),
         AppShortcut(title: L("Open file"), combo: openFile),
         AppShortcut(title: L("New recording"), combo: newRecording),
         AppShortcut(title: L("Settings"), combo: settings)]
    }
}

// ─── 表 ────────────────────────────────────────────────────────────

private struct ModifierEntry {
    let flag: NSEvent.ModifierFlags
    let swiftUI: SwiftUI.EventModifiers
    let carbon: UInt32
    let symbol: String
}

private let modifierTable = [
    ModifierEntry(flag: .control, swiftUI: .control, carbon: UInt32(controlKey), symbol: "⌃"),
    ModifierEntry(flag: .option, swiftUI: .option, carbon: UInt32(optionKey), symbol: "⌥"),
    ModifierEntry(flag: .shift, swiftUI: .shift, carbon: UInt32(shiftKey), symbol: "⇧"),
    ModifierEntry(flag: .command, swiftUI: .command, carbon: UInt32(cmdKey), symbol: "⌘"),
]

extension KeyCombo {
    static let modifierMask = UInt32(controlKey | optionKey | shiftKey | cmdKey)
    private static let commandLike = UInt32(controlKey | optionKey | cmdKey)

    private static let functionKeys: Set<UInt32> = Set([kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7,
                                                        kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12].map(UInt32.init))

    /// 系统或几乎所有 App 都在用的组合：Spotlight、切换输入法、切换 App、截屏、锁屏、退出 / 关窗等。
    private static let systemReserved: Set<KeyCombo> = [
        KeyCombo(key: kVK_Space, modifiers: cmdKey), KeyCombo(key: kVK_Space, modifiers: controlKey),
        KeyCombo(key: kVK_Space, modifiers: cmdKey | optionKey), KeyCombo(key: kVK_Tab, modifiers: cmdKey),
        KeyCombo(key: kVK_ANSI_3, modifiers: cmdKey | shiftKey), KeyCombo(key: kVK_ANSI_4, modifiers: cmdKey | shiftKey),
        KeyCombo(key: kVK_ANSI_5, modifiers: cmdKey | shiftKey), KeyCombo(key: kVK_ANSI_Q, modifiers: cmdKey | controlKey),
        KeyCombo(key: kVK_ANSI_Q, modifiers: cmdKey), KeyCombo(key: kVK_ANSI_W, modifiers: cmdKey),
        KeyCombo(key: kVK_ANSI_H, modifiers: cmdKey), KeyCombo(key: kVK_ANSI_M, modifiers: cmdKey),
        KeyCombo(key: kVK_ANSI_C, modifiers: cmdKey), KeyCombo(key: kVK_ANSI_V, modifiers: cmdKey),
        KeyCombo(key: kVK_ANSI_X, modifiers: cmdKey), KeyCombo(key: kVK_ANSI_Z, modifiers: cmdKey),
        KeyCombo(key: kVK_ANSI_A, modifiers: cmdKey),
    ]

    /// 可录制的键 → 显示名（ANSI 键位）。Esc 不在表里：录制时它表示「取消」。
    static let keyNames: [UInt32: String] = {
        let letters: [(Int, String)] = [
            (kVK_ANSI_A, "A"), (kVK_ANSI_B, "B"), (kVK_ANSI_C, "C"), (kVK_ANSI_D, "D"), (kVK_ANSI_E, "E"),
            (kVK_ANSI_F, "F"), (kVK_ANSI_G, "G"), (kVK_ANSI_H, "H"), (kVK_ANSI_I, "I"), (kVK_ANSI_J, "J"),
            (kVK_ANSI_K, "K"), (kVK_ANSI_L, "L"), (kVK_ANSI_M, "M"), (kVK_ANSI_N, "N"), (kVK_ANSI_O, "O"),
            (kVK_ANSI_P, "P"), (kVK_ANSI_Q, "Q"), (kVK_ANSI_R, "R"), (kVK_ANSI_S, "S"), (kVK_ANSI_T, "T"),
            (kVK_ANSI_U, "U"), (kVK_ANSI_V, "V"), (kVK_ANSI_W, "W"), (kVK_ANSI_X, "X"), (kVK_ANSI_Y, "Y"),
            (kVK_ANSI_Z, "Z"),
        ]
        let digits: [(Int, String)] = [
            (kVK_ANSI_0, "0"), (kVK_ANSI_1, "1"), (kVK_ANSI_2, "2"), (kVK_ANSI_3, "3"), (kVK_ANSI_4, "4"),
            (kVK_ANSI_5, "5"), (kVK_ANSI_6, "6"), (kVK_ANSI_7, "7"), (kVK_ANSI_8, "8"), (kVK_ANSI_9, "9"),
        ]
        let symbols: [(Int, String)] = [
            (kVK_ANSI_Comma, ","), (kVK_ANSI_Period, "."), (kVK_ANSI_Slash, "/"), (kVK_ANSI_Semicolon, ";"),
            (kVK_ANSI_Quote, "'"), (kVK_ANSI_LeftBracket, "["), (kVK_ANSI_RightBracket, "]"),
            (kVK_ANSI_Backslash, "\\"), (kVK_ANSI_Minus, "-"), (kVK_ANSI_Equal, "="), (kVK_ANSI_Grave, "`"),
        ]
        let named: [(Int, String)] = [
            (kVK_Space, "Space"), (kVK_Return, "↩"), (kVK_Tab, "⇥"), (kVK_Delete, "⌫"),
            (kVK_LeftArrow, "←"), (kVK_RightArrow, "→"), (kVK_UpArrow, "↑"), (kVK_DownArrow, "↓"),
            (kVK_F1, "F1"), (kVK_F2, "F2"), (kVK_F3, "F3"), (kVK_F4, "F4"), (kVK_F5, "F5"), (kVK_F6, "F6"),
            (kVK_F7, "F7"), (kVK_F8, "F8"), (kVK_F9, "F9"), (kVK_F10, "F10"), (kVK_F11, "F11"), (kVK_F12, "F12"),
        ]
        return Dictionary(uniqueKeysWithValues: (letters + digits + symbols + named).map { (UInt32($0.0), $0.1) })
    }()
}

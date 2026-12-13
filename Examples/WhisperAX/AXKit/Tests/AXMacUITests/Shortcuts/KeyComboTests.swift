import AppKit
@testable import AXMacUI
import Carbon.HIToolbox
import SwiftUI
import XCTest

/// 快捷键组合：编解码 · 偏好回落 · 按键事件 → 组合 · 显示 · 冲突校验。
final class KeyComboTests: XCTestCase {
    // ─── 编解码 ────────────────────────────────────────────────────

    func testEncodeDecodeRoundTrip() {
        let combos = [KeyCombo.quickDefault, KeyCombo(key: kVK_ANSI_R, modifiers: controlKey | optionKey),
                      KeyCombo(key: kVK_F5), KeyCombo(key: kVK_ANSI_Comma, modifiers: cmdKey | shiftKey)]
        for combo in combos { XCTAssertEqual(KeyCombo(encoded: combo.encoded), combo) }
        XCTAssertEqual(KeyCombo.quickDefault.encoded, "2048:49")
    }

    func testDecodeRejectsGarbage() {
        for raw in ["", "abc", "2048", "2048:49:1", ":49", "2048:", "2048:999", "1:49", "-1:49"] {
            XCTAssertNil(KeyCombo(encoded: raw), raw)
        }
        XCTAssertNil(KeyCombo(encoded: "0:\(kVK_Escape)"), "Esc 只用来取消录制")
    }

    func testStoredFallsBackToDefault() {
        XCTAssertEqual(KeyCombo.stored(nil), .quickDefault)        // 从没设过
        XCTAssertNil(KeyCombo.stored(""))                         // 用户清除
        XCTAssertEqual(KeyCombo.stored("junk"), .quickDefault)     // 坏值
        XCTAssertEqual(KeyCombo.stored("4096:15"), KeyCombo(key: kVK_ANSI_R, modifiers: controlKey))
    }

    // ─── 按键事件 ──────────────────────────────────────────────────

    func testFromEventFlags() {
        let combo = KeyCombo(keyCode: UInt16(kVK_ANSI_K), flags: [.command, .shift, .capsLock, .function])
        XCTAssertEqual(combo, KeyCombo(key: kVK_ANSI_K, modifiers: cmdKey | shiftKey))
        XCTAssertNil(KeyCombo(keyCode: UInt16(kVK_Command), flags: [.command]), "单独的修饰键不是组合")
        XCTAssertNil(KeyCombo(keyCode: UInt16(kVK_Escape), flags: []))
    }

    // ─── 显示 ──────────────────────────────────────────────────────

    func testDisplayUsesAppleOrder() {
        XCTAssertEqual(KeyCombo.quickDefault.display, "⌥Space")
        XCTAssertEqual(KeyCombo(key: kVK_ANSI_R, modifiers: cmdKey | shiftKey | optionKey | controlKey).display, "⌃⌥⇧⌘R")
        XCTAssertEqual(AppShortcuts.settings.display, "⌘,")
        XCTAssertEqual(KeyCombo(key: kVK_F5).display, "F5")
    }

    func testMenuKeyboardShortcut() {
        XCTAssertEqual(AppShortcuts.newRecording.keyboardShortcut, KeyboardShortcut("n", modifiers: .command))
        XCTAssertEqual(AppShortcuts.settings.keyboardShortcut, KeyboardShortcut(",", modifiers: .command))
        XCTAssertNil(KeyCombo.quickDefault.keyboardShortcut, "多字符键名不转成菜单快捷键")
    }

    // ─── 冲突校验 ──────────────────────────────────────────────────

    func testProblems() {
        XCTAssertNil(KeyCombo.quickDefault.problem())
        XCTAssertNil(KeyCombo(key: kVK_ANSI_R, modifiers: controlKey | optionKey).problem())
        XCTAssertNil(KeyCombo(key: kVK_F6).problem(), "F 键可以不带修饰键")
        XCTAssertEqual(KeyCombo(key: kVK_ANSI_A).problem(), .needsModifier)
        XCTAssertEqual(KeyCombo(key: kVK_ANSI_A, modifiers: shiftKey).problem(), .needsModifier)
        XCTAssertEqual(KeyCombo(key: kVK_Space, modifiers: cmdKey).problem(), .usedBySystem)
        XCTAssertEqual(KeyCombo(key: kVK_ANSI_Q, modifiers: cmdKey).problem(), .usedBySystem)
    }

    func testAppShortcutsConflict() {
        for shortcut in AppShortcuts.all {
            XCTAssertEqual(shortcut.combo.problem(), .usedByApp(shortcut.title), shortcut.combo.display)
        }
        XCTAssertEqual(Set(AppShortcuts.all.map(\.combo)).count, AppShortcuts.all.count, "App 内快捷键互不重复")
    }
}

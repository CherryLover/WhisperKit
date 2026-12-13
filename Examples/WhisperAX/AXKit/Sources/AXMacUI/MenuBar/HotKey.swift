import Carbon.HIToolbox
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ HotKey：全局快捷键（Carbon RegisterEventHotKey）                    │
// │                                                                  │
// │   init(key, modifiers) ──► RegisterEventHotKey ──► 系统按 id 回调   │
// │   handler（全进程一个）──► actions[id]()                           │
// │                                                                  │
// │ 不需要辅助功能权限，沙盒内可用；按键被本 App 独占，直到 unregister。  │
// └──────────────────────────────────────────────────────────────────┘

@MainActor
final class HotKey {
    static let optionSpace = (key: UInt32(kVK_Space), modifiers: UInt32(optionKey))
    static let escape = (key: UInt32(kVK_Escape), modifiers: UInt32(0))

    private static var actions: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 0
    private static let signature: OSType = 0x5748_4158 // "WHAX"

    private var ref: EventHotKeyRef?
    private let id: UInt32

    init(_ combo: (key: UInt32, modifiers: UInt32), action: @escaping () -> Void) {
        _ = Self.installHandler
        Self.nextID += 1
        id = Self.nextID
        Self.actions[id] = action
        let status = RegisterEventHotKey(combo.key, combo.modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        // 被别的 App 占用时（如 ⌥Space 已被其它启动器注册）系统返回 eventHotKeyExistsErr
        if status != noErr { NSLog("[AXHotKey] register key=%u mods=%u failed: %d", combo.key, combo.modifiers, status) }
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        Self.actions[id] = nil
    }

    // ─── 进程级事件处理（只装一次）────────────────────────────────

    private static let installHandler: Void = {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKey = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            // Carbon 热键事件在主线程派发
            MainActor.assumeIsolated { HotKey.actions[hotKey.id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }()
}

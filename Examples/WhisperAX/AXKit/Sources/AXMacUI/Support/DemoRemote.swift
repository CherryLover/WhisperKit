import AppKit
import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ DemoRemote：远程验证用的命令通道 + 自截图（仅 DEBUG，-AXRemote 1 才开）  │
// │                                                                  │
// │   容器 tmp/ax-cmd  ──每 0.3 s 读一次──► 执行一行命令 ─► tmp/ax-cmd.out  │
// │                                                                  │
// │ 为什么需要：Studio 锁屏 / 无人值守时 Orca 与 screencapture 都看不到窗口；│
// │ 命令调用的是按钮背后的同一批 AppStore 方法（不另走捷径），               │
// │ 截图由 App 自己把窗口的图层树画进 PNG（锁屏也能画）。                    │
// │                                                                  │
// │ 命令：snap <名字> · tall <名字>（设置 › 云端整页，不滚动）·              │
// │   settings <tab> · usage [record|none] · models · sheet-close ·      │
// │   key <值> · removekey · verify · trial <示例 id> · trial-cancel ·    │
// │   use <模型 id> · local · file <路径> · live <路径> · stop · retry ·   │
// │   gate-continue [remember] · gate-local · gate-cancel · home ·       │
// │   record first · focus none · pref <键> <值>                          │
// └──────────────────────────────────────────────────────────────────┘

#if DEBUG
@MainActor
enum DemoRemote {
    private static var app: AppStore?
    private static var openWindow: OpenWindowAction?
    private static var openSettings: OpenSettingsAction?
    private static let dir = FileManager.default.temporaryDirectory
    private static var inbox: URL { dir.appending(path: "ax-cmd") }

    static func install(_ app: AppStore, openWindow: OpenWindowAction, openSettings: OpenSettingsAction) {
        guard UserDefaults.standard.bool(forKey: "AXRemote") else { return }
        self.app = app
        self.openWindow = openWindow
        self.openSettings = openSettings
        Task { while true { await poll(); try? await Task.sleep(for: .milliseconds(300)) } }
        NSLog("[AXRemote] listening at %@", inbox.path)
    }

    private static func poll() async {
        guard let text = try? String(contentsOf: inbox, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: inbox)
        for line in text.split(separator: "\n") where !line.isEmpty {
            let reply = await run(String(line))
            NSLog("[AXRemote] %@ → %@", String(line), reply)
            append("\(line) → \(reply)\n")
        }
    }

    // ─── 命令 ──────────────────────────────────────────────────────

    private static func run(_ line: String) async -> String {
        guard let app else { return "no app" }
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        let cloud = app.trialModel
        switch parts[0] {
        case "snap": return snap(arg)
        case "tall": return tall(arg)
        case "settings": SettingsTab(rawValue: arg).map { $0.select() }; openSettings?()
        case "usage": app.usageFocus = arg == "record" ? app.records.first?.id : nil; openWindow?(id: UsageView.windowID)
        case "models": app.sheet = .models
        case "sheet-close": app.sheet = nil; app.closeGate()
        case "key": if let cloud { app.connectKey(arg, model: cloud) }
        case "removekey": if let account = cloud?.capabilities.keyAccount { app.saveKey(nil, account: account) }
        case "verify": if let cloud { app.verifyKey(cloud) }
        case "trial": TrialSample.all.first { $0.id == arg }.map(app.runTrial)
        case "trial-cancel": app.cancelTrial()
        case "use": app.registry.use(arg)
        case "local": return "\(app.useLocalModel())"
        case "file": app.openFiles([URL(fileURLWithPath: arg)])
        case "live": await live(app, arg)
        case "stop": app.stopRecording(); app.makeSource = { AudioCapture() }
        case "retry": app.retryWork()
        case "gate-continue": app.passGate(remember: arg == "remember")
        case "gate-local": app.passGateLocally()
        case "gate-cancel": app.closeGate()
        case "home": app.newRecording()
        case "record": app.records.first.map { app.open($0.id) }
        case "pref": set(pref: arg)
        case "clear-usage": app.ledger.clear()
        default: return "unknown"
        }
        return "ok " + state(app)
    }

    private static func state(_ app: AppStore) -> String {
        let model = app.registry.selected?.id ?? "-"
        let cloud = app.trialModel.map { String(describing: app.registry.state($0.id)) } ?? "-"
        return "route=\(app.route) model=\(model) cloud=\(cloud) trial=\(app.trial.phase) gate=\(String(describing: app.gate))"
    }

    private static func live(_ app: AppStore, _ path: String) async {
        guard let samples = try? await AudioDecoder.decode(URL(fileURLWithPath: path)) else { return }
        let source = FileAudioSource(samples: samples)
        app.makeSource = { source }
        app.startRecording()
    }

    private static func set(pref: String) {
        let kv = pref.split(separator: " ", maxSplits: 1).map(String.init)
        guard kv.count == 2 else { return }
        UserDefaults.standard.set(kv[1] == "true" ? true as Any : kv[1] == "false" ? false as Any : kv[1], forKey: kv[0])
    }

    // ─── 截图 ──────────────────────────────────────────────────────

    /// 每个可见窗口一张：tmp/snaps/<名字>-<序号>-<标题>.png。
    private static func snap(_ name: String) -> String {
        let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil && $0.frame.width > 100 }
        let saved = windows.enumerated().compactMap { i, w in
            write(w.contentView!, name: "\(name)-\(i)-\(w.title.isEmpty ? "window" : w.title)")
        }
        return saved.joined(separator: ", ")
    }

    /// 设置 › 云端整页（不滚动）画在离屏窗口里。
    private static func tall(_ name: String) -> String {
        guard let app else { return "" }
        CloudTab.tall = true
        defer { CloudTab.tall = false }
        let host = NSHostingView(rootView: CloudTab().environment(app))
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        return write(host, name: name) ?? "failed"
    }

    private static func write(_ view: NSView, name: String) -> String? {
        let scale = view.window?.backingScaleFactor ?? 2
        let size = view.bounds.size
        guard size.width > 0, size.height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let cg = context.cgContext
        cg.translateBy(x: 0, y: size.height)
        cg.scaleBy(x: 1, y: -1)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        if let layer = view.layer { layer.render(in: cg) } else { view.cacheDisplay(in: view.bounds, to: rep) }
        let folder = dir.appending(path: "snaps")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name.replacingOccurrences(of: "/", with: "_") + ".png")
        guard let png = rep.representation(using: .png, properties: [:]), (try? png.write(to: url)) != nil else { return nil }
        return url.lastPathComponent
    }

    private static func append(_ text: String) {
        let out = dir.appending(path: "ax-cmd.out")
        if let handle = try? FileHandle(forWritingTo: out) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
            try? handle.close()
        } else {
            try? text.write(to: out, atomically: true, encoding: .utf8)
        }
    }
}
#endif

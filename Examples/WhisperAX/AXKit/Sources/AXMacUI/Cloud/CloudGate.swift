import AppKit
import AVFoundation
import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ CloudGate：用云端之前的两道确认（设计稿 CloudDialogs）                │
// │                                                                  │
// │   开始录音 / 导入文件 ─► confirmCloud ─(没确认过)─► gate = .firstUse  │
// │   导入文件 ─► confirmLongFiles ─(> 30 分钟)─► gate = .longFile       │
// │        弹窗：继续 → gateNext() · 改用本机模型 → 切换后 gateNext()     │
// │              取消 → 丢掉                                           │
// │                                                                  │
// │ 只有选中的是云端模型才拦；本机模型一路直通。不自动换模型：              │
// │ 「改用本机模型」永远是用户自己点的。                                  │
// │                                                                  │
// │ 弹窗挂哪（GateHost，提问那一刻定）：主窗口在屏幕上且 App 在前台 →     │
// │ 主窗口 sheet；否则（⌥Space 快速录音时主窗口关着 / 在后台）→ 独立浮窗   │
// │ GatePanel，保证一定看得见。                                         │
// └──────────────────────────────────────────────────────────────────┘

enum CloudGate: Identifiable, Equatable {
    case firstUse
    case longFile(name: String, seconds: Double)

    var id: String {
        switch self {
        case .firstUse: "first"
        case .longFile(let name, _): "long-\(name)"
        }
    }
}

enum GateHost: Equatable {
    case sheet, panel

    static func pick(mainShown: Bool, active: Bool) -> GateHost { mainShown && active ? .sheet : .panel }

    /// 此刻的真实窗口状态。
    @MainActor static func current() -> GateHost {
        pick(mainShown: AXMacScene.mainOnScreen != nil, active: NSApplication.shared.isActive)
    }
}

extension AppStore {
    /// 当前模型是云端的话返回它。
    var cloudModel: ModelDescriptor? { registry.selected.flatMap { $0.isCloud ? $0 : nil } }

    /// 首次使用云端先确认。true = 直接继续；false = 弹窗已出，确认后执行 next。
    func confirmCloud(_ next: @escaping () -> Void) -> Bool {
        if gateBypass { gateBypass = false; return true }      // 刚在弹窗里点了「继续」
        guard cloudModel != nil, !UserDefaults.standard.bool(forKey: Prefs.cloudConfirmed), gate == nil else { return true }
        ask(.firstUse, then: next)
        return false
    }

    /// 云端 + 有超过阈值的长文件：先报预估费用。true = 直接继续（确认后由弹窗入队）。
    func confirmLongFiles(_ urls: [URL]) async -> Bool {
        guard cloudModel != nil else { return true }
        var longest: (url: URL, seconds: Double)?
        for url in urls {
            let seconds = await Self.seconds(of: url)
            if seconds > (longest?.seconds ?? Prefs.longFileSeconds) { longest = (url, seconds) }
        }
        guard let longest else { return true }
        ask(.longFile(name: longest.url.lastPathComponent, seconds: longest.seconds)) { [weak self] in self?.enqueue(urls) }
        return false
    }

    func ask(_ gate: CloudGate, then next: @escaping () -> Void) {
        gateHost = probeGateHost()
        gateNext = next
        self.gate = gate
    }

    /// 弹窗「继续」；remember = 勾了「以后不再提示」。
    func passGate(remember: Bool = false) {
        if gate == .firstUse, remember { UserDefaults.standard.set(true, forKey: Prefs.cloudConfirmed) }
        let next = gateNext
        closeGate()
        gateBypass = true
        next?()
        gateBypass = false
    }

    /// 弹窗「改用本机模型」：换成功就照原计划继续（这次走本机）。
    func passGateLocally() {
        let next = gateNext
        closeGate()
        if useLocalModel() { next?() }
    }

    func closeGate() {
        gate = nil
        gateNext = nil
    }

    /// 弹窗「云端设置」：关掉弹窗，打开设置 › 云端（sheet / 浮窗同一条路）。
    func openCloudSettings() {
        SettingsTab.cloud.select()
        closeGate()
        NSApplication.shared.activate(ignoringOtherApps: true)
        showSettings()
    }

    /// 「改用本机模型」：用第一个已安装的本机模型；一个都没有就打开模型表单。返回是否换成了。
    @discardableResult
    func useLocalModel() -> Bool {
        guard let local = registry.installed.first(where: { !$0.isCloud }) else {
            sheet = .models
            return false
        }
        registry.use(local.id)
        return true
    }

    /// 一次整段识别的预估费用（按公开单价）；本机模型为 nil。
    func estimate(seconds: Double) -> Double? {
        cloudModel?.capabilities.pricing.map { Money.estimate(seconds, rate: $0.batch) }
    }

    private static func seconds(of url: URL) async -> Double {
        let duration = try? await AVURLAsset(url: url).load(.duration)
        return duration.map(CMTimeGetSeconds).flatMap { $0.isFinite ? $0 : nil } ?? 0
    }
}

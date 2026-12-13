import AppKit
import AXEngine
import Observation
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 云端确认弹窗（设计稿 CloudDialogs，AppStore.gate 驱动）               │
// │                                                                  │
// │   .firstUse  第一次用云端识别：会上传什么 · 免费层 · 自付费 · 不再提示 │
// │   .longFile  长文件（> 30 分钟）：预估费用 · 说话人是否跳过          │
// │                                                                  │
// │ 三个出口都交回 AppStore：继续 passGate · 改用本机模型 passGateLocally · │
// │ 取消 closeGate。弹窗自己不碰识别流程。                                │
// │                                                                  │
// │ 两个宿主：gateHost == .sheet → 主窗口 sheet（AXMacRoot）；           │
// │          gateHost == .panel → GatePanel 独立浮窗（本文件末尾）。      │
// └──────────────────────────────────────────────────────────────────┘

struct CloudGateSheet: View {
    @Environment(AppStore.self) private var app
    let gate: CloudGate

    var body: some View {
        Group {
            if let model = app.cloudModel {
                switch gate {
                case .firstUse: FirstUseDialog(model: model)
                case .longFile(let name, let seconds): LongFileDialog(model: model, name: name, seconds: seconds)
                }
            }
        }
        .padding(24)
        .frame(width: 500)
        .background(Color.white)
        .foregroundStyle(Theme.ink)
    }
}

/// 44pt 圆角图标块。
private struct DialogIcon: View {
    let name: String
    var wash = Color(hex: 0xEEF2FC)
    var tint = CloudColors.cloudInk

    var body: some View {
        Image(systemName: name).font(.system(size: 20, weight: .medium)).foregroundStyle(tint)
            .frame(width: 44, height: 44).background(wash, in: RoundedRectangle(cornerRadius: 12))
    }
}

// ─── 首次使用 ──────────────────────────────────────────────────────

private struct FirstUseDialog: View {
    @Environment(AppStore.self) private var app
    let model: ModelDescriptor
    @State private var remember = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DialogIcon(name: "cloud")
            Text(L("First time recognizing with %@", model.displayName)).font(.system(size: 18, weight: .bold))
            VStack(alignment: .leading, spacing: 8) { ForEach(bullets, id: \.self) { bullet($0) } }
            BillingNote()
            Toggle(L("Don't show this again"), isOn: $remember).toggleStyle(.checkbox).font(.system(size: 13))
            HStack(spacing: 10) {
                Button(L("Cloud settings")) { app.openCloudSettings() }
                    .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(CloudColors.link)
                Spacer()
                Button(L("Use an on-device model")) { app.passGateLocally() }.buttonStyle(AXButtonStyle(kind: .secondary, height: 36))
                Button(L("Continue")) { app.passGate(remember: remember) }
                    .buttonStyle(AXButtonStyle(kind: .primary, height: 36)).keyboardShortcut(.defaultAction)
            }
        }
    }

    private var bullets: [String] {
        let roles = model.capabilities.roles
        var upload = L("While recording, audio is uploaded to Google in real time (%@ shows live text); after you stop, the whole recording goes to %@ to polish. Imported files are uploaded the same way.",
                       roles?.liveName ?? model.displayName, roles?.batchName ?? model.displayName)
        if Prefs.usesRelay { upload += " " + L("Requests go through your relay %@.", Prefs.cloudBase().host() ?? "") }
        return [upload, L("If your key is on the free tier, Google may use this data to improve its products."),
                L("Recordings and text are still saved on this Mac.")]
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "•")
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13)).lineSpacing(3).foregroundStyle(Color(hex: 0x3A3A37))
    }
}

// ─── 长文件 ────────────────────────────────────────────────────────

private struct LongFileDialog: View {
    @Environment(AppStore.self) private var app
    let model: ModelDescriptor
    let name: String
    let seconds: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                DialogIcon(name: "music.note", wash: Theme.chip, tint: Theme.ink)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(L("%@ · over the %lld-minute check", Format.duration(seconds), Int(Prefs.longFileSeconds / 60)))
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            }
            Text(L("This file is long. Recognize it with %@?", model.displayName)).font(.system(size: 18, weight: .bold))
            estimateBox
            NoteBox(text: L("Google bills your own API key. To avoid the charge, switch to an on-device model — you choose."))
            HStack(spacing: 10) {
                Spacer()
                Button(L("Cancel")) { app.closeGate() }.buttonStyle(AXButtonStyle(kind: .secondary, height: 36))
                    .keyboardShortcut(.cancelAction)
                Button(L("Use an on-device model")) { app.passGateLocally() }.buttonStyle(AXButtonStyle(kind: .secondary, height: 36))
                Button(L("Continue with %@", model.displayName)) { app.passGate() }
                    .buttonStyle(AXButtonStyle(kind: .primary, height: 36)).keyboardShortcut(.defaultAction)
            }
        }
    }

    private var estimateBox: some View {
        let rate = model.capabilities.pricing?.batch
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: "\(model.capabilities.roles?.batchName ?? model.displayName) · \(modeName)")
                Spacer()
                Text(L("Estimated %@", Money.text(app.estimate(seconds: seconds) ?? 0)))
            }
            .font(.system(size: 14, weight: .semibold))
            Text(note(rate)).font(.system(size: 12)).lineSpacing(3).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Theme.sheet, in: RoundedRectangle(cornerRadius: 10))
    }

    private var modeName: String { Prefs.transcribeMode == .smart ? L("Smart cleanup") : L("Verbatim") }

    private func note(_ rate: TokenRate?) -> String {
        var text = L("Estimated on this Mac at the public price of %@/hour; your Google bill is what counts.",
                     Money.text(rate?.perHour ?? 0, approx: false))
        let limit = model.capabilities.diarizationLimit ?? .infinity
        if Prefs.diarizeOn, seconds > limit {
            text += " " + L("The audio is over %lld minutes, so speakers won't be told apart this time.", Int(limit / 60))
        }
        return text
    }
}

// ┌──────────────────────────────────────────────────────────────────┐
// │ GatePanel：主窗口不在眼前时的独立确认浮窗                             │
// │                                                                  │
// │   app.gate + gateHost == .panel ─► 居中浮窗（激活 App，浮在最上）     │
// │   gate 清空 ─► 收起；用户点红叉 ─► closeGate（等同取消）              │
// │                                                                  │
// │ 与 BubbleController 一样只是 AppStore 的观察者，业务流不调显示 / 隐藏。 │
// └──────────────────────────────────────────────────────────────────┘

@MainActor
final class GatePanel: NSObject, NSWindowDelegate {
    private static var shared: GatePanel?
    private let app: AppStore
    private var window: NSWindow?

    static func install(_ app: AppStore) {
        guard shared == nil else { return }
        shared = GatePanel(app: app)
    }

    private init(app: AppStore) {
        self.app = app
        super.init()
        observe()
    }

    private func observe() {
        withObservationTracking { sync() } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func sync() {
        dismiss()
        guard app.gateHost == .panel, let gate = app.gate else { return }
        present(gate)
    }

    private func present(_ gate: CloudGate) {
        let host = NSHostingController(rootView: CloudGateSheet(gate: gate).environment(app))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// 程序收起：先放掉引用，windowWillClose 就不会当成用户取消。
    private func dismiss() {
        let closing = window
        window = nil
        closing?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard window != nil else { return }
        window = nil
        app.closeGate()
    }
}

import AppKit
import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 设置 › 云端 › API Key 卡片（设计稿 SettingsCloud + CloudKeyStates）  │
// │                                                                  │
// │   未配置 ─粘贴并测试─► 正在测试 ─► 已连接（自付费提示 · 设为当前模型）  │
// │                              └─► Key 无效 / 地区不可用 / 额度用尽 …   │
// │                                                                  │
// │ 同一张卡片，只换状态行、输入框描边与按钮。状态全部来自                  │
// │ registry.state(模型)，这里不另存一份。Key 只在钥匙串里。               │
// └──────────────────────────────────────────────────────────────────┘

struct CloudKeyCard: View {
    @Environment(AppStore.self) private var app
    let model: ModelDescriptor
    /// 「设置代理或中转」：让上层把连接方式切到自定义中转。
    var onRelay: () -> Void = {}
    @State private var draft = ""
    @State private var revealed = false
    @State private var repasting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusLine
            if showsInput { input } else { keyField }
            detail
            actions
            BillingNote(saved: justSaved)
            Text(L("The key is kept in the macOS Keychain and only placed in the x-goog-api-key header of requests to Google."))
                .font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
        .motion(Motion.snappy, value: phase)
        .onChange(of: phase) { if phase != .failed { repasting = false } }
    }

    // ─── 状态 ──────────────────────────────────────────────────────

    private enum Phase { case setup, verifying, connected, failed }

    private var state: InstallState { app.registry.state(model.id) }

    private var phase: Phase {
        switch state {
        case .verifying, .downloading: .verifying
        case .installed: .connected
        case .unavailable, .failed: .failed
        case .needsSetup, .notInstalled: .setup
        }
    }

    private var error: CloudError? {
        if case .unavailable(let e) = state { return e }
        return nil
    }

    private var showsInput: Bool { phase == .setup || repasting }

    /// 刚保存并验证通过（一分钟内）：提示前面加「已保存。」。
    private var justSaved: Bool {
        phase == .connected && (app.keySavedAt.map { Date().timeIntervalSince($0) < 60 } ?? false)
    }

    private var roles: String {
        guard let r = model.capabilities.roles else { return model.displayName }
        return L("%@ and %@ available", r.batchName, r.liveName)
    }

    @ViewBuilder private var statusLine: some View {
        HStack(spacing: 8) {
            switch phase {
            case .setup: Dot(color: CloudColors.idle); Text(L("Not set up")).fontWeight(.semibold)
            case .verifying: ProgressView().controlSize(.small); Text(L("Testing connection…")).fontWeight(.semibold)
            case .connected:
                Dot(color: CloudColors.local); Text(L("Connected")).fontWeight(.semibold)
                Text(verbatim: roles + checkedText).font(.system(size: 12)).foregroundStyle(Theme.muted)
            case .failed:
                Dot(color: error?.tone == .red ? Theme.error : CloudColors.warn)
                Text(error?.title ?? L("Cloud request failed")).fontWeight(.semibold)
                    .foregroundStyle(error?.tone == .red ? Theme.error : CloudColors.warnInk)
            }
            Spacer()
        }
        .font(.system(size: 14))
        .transition(.opacity)
    }

    private var checkedText: String {
        guard let at = app.keyCheckedAt else { return "" }
        return " · " + L("verified %@", at.formatted(.relative(presentation: .named)))
    }

    // ─── 输入 ──────────────────────────────────────────────────────

    /// 未配置 / 重新粘贴：步骤 + 输入框。
    private var input: some View {
        VStack(alignment: .leading, spacing: 10) {
            if phase == .setup { steps }
            SecureField(L("Paste a key that starts with AIza"), text: $draft)
                .textFieldStyle(.plain).font(.system(size: 14, design: .monospaced))
                .padding(.horizontal, 10).frame(height: 36)
                .background(Color(hex: 0xFBFBFA), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.control))
                .onSubmit(save)
            Button(action: draft.isEmpty ? paste : save) {
                Text(draft.isEmpty ? L("Paste and test") : L("Save and test")).frame(maxWidth: .infinity)
            }
            .buttonStyle(AXButtonStyle(kind: .primary, height: 34))
            if phase == .setup {
                Text(L("Leaving this empty is fine — all on-device models keep working."))
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
        }
        .transition(MotionTransition.rise)
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(stepOne)
            Text(L("2. Click “Create API key”"))
            Text(L("3. Copy it and paste it here"))
        }
        .font(.system(size: 13)).foregroundStyle(Color(hex: 0x3A3A37))
        .tint(CloudColors.link)
    }

    private var stepOne: AttributedString {
        var link = AttributedString(L("Google AI Studio ↗"))
        link.link = CloudLinks.apiKeys
        return AttributedString(L("1. Open") + " ") + link
    }

    /// 已有 Key：打码显示 · 显示 / 隐藏 · 粘贴 · 移除。
    private var keyField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("API key")).font(.system(size: 12)).foregroundStyle(Theme.muted)
            HStack(spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "lock").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                    Text(verbatim: shownKey).font(.system(size: 14, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).frame(height: 36)
                .background(fieldWash, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(fieldBorder, lineWidth: phase == .failed ? 1.5 : 1))
                Button { revealed.toggle() } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye").frame(width: 36, height: 36)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.control))
                }
                .buttonStyle(.axPress).help(revealed ? L("Hide key") : L("Show key"))
                Button(L("Paste"), action: paste).buttonStyle(AXButtonStyle(kind: .secondary, height: 36))
                Button(L("Remove")) { remove() }
                    .buttonStyle(AXButtonStyle(kind: .secondary, height: 36)).foregroundStyle(Theme.error)
            }
        }
    }

    private var shownKey: String {
        let key = app.storedKey(model) ?? ""
        guard !revealed, key.count > 8 else { return key }
        return String(key.prefix(4)) + String(repeating: "•", count: 16) + String(key.suffix(4))
    }

    private var fieldBorder: Color {
        switch phase {
        case .connected: Color(hex: 0x9CCFAE)
        case .failed: error?.tone == .red ? Color(hex: 0xD9534F) : Theme.control
        default: Theme.control
        }
    }

    private var fieldWash: Color {
        switch phase {
        case .connected: Color(hex: 0xF3F9F5)
        case .failed where error?.tone == .red: Color(hex: 0xFFF7F6)
        default: Color(hex: 0xFBFBFA)
        }
    }

    // ─── 状态说明 + 按钮 ───────────────────────────────────────────

    @ViewBuilder private var detail: some View {
        switch phase {
        case .verifying: checklist
        case .failed:
            VStack(alignment: .leading, spacing: 4) {
                Text(error?.userMessage ?? failedMessage).font(.system(size: 13)).foregroundStyle(Color(hex: 0x3A3A37))
                    .fixedSize(horizontal: false, vertical: true)
                if let error {
                    Text(L("Error code %@ · cloud recognition is unavailable until this is fixed", error.code))
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            }
            .transition(MotionTransition.rise)
        default: EmptyView()
        }
    }

    private var failedMessage: String {
        if case .failed(let message) = state { return message }
        return ""
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L("Key format looks right"), systemImage: "checkmark").foregroundStyle(Theme.green)
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text(!Prefs.usesRelay ? L("Connecting to Google") : L("Connecting to Google (via custom relay)"))
            }
            Label(L("Checking that the models are available"), systemImage: "circle.dotted").foregroundStyle(Color(hex: 0x6B6B66))
        }
        .font(.system(size: 13))
        .transition(MotionTransition.rise)
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 10) {
            switch phase {
            case .setup: EmptyView()
            case .verifying:
                Button(L("Cancel")) { app.registry.cancel(model.id); Task { await app.registry.refresh() } }
                    .buttonStyle(AXButtonStyle(kind: .secondary, height: 32))
            case .connected:
                Button(L("Test connection")) { app.verifyKey(model) }.buttonStyle(AXButtonStyle(kind: .primary, height: 32))
                if app.registry.selected?.id != model.id {
                    Button(L("Use as current model")) { app.registry.use(model.id) }
                        .buttonStyle(AXButtonStyle(kind: .secondary, height: 32))
                }
            case .failed: fixButtons
            }
            if phase != .setup {
                Link(L("Get a key in Google AI Studio ↗"), destination: CloudLinks.apiKeys)
                    .font(.system(size: 13)).foregroundStyle(CloudColors.link)
            }
            Spacer()
        }
    }

    @ViewBuilder private var fixButtons: some View {
        switch error?.fix {
        case .settings? where error == .regionUnavailable:
            Button(L("Set up a proxy or relay"), action: onRelay).buttonStyle(AXButtonStyle(kind: .primary, height: 32))
            Button(L("Use an on-device model")) { app.useLocalModel() }.buttonStyle(AXButtonStyle(kind: .secondary, height: 32))
        case .settings?:
            Button(L("Paste again")) { draft = ""; repasting = true }.buttonStyle(AXButtonStyle(kind: .primary, height: 32))
        case .link(let title, let url)?:
            Link(destination: url) { Text(title) }.buttonStyle(AXButtonStyle(kind: .primary, height: 32))
            Button(L("Verify again")) { app.verifyKey(model) }.buttonStyle(AXButtonStyle(kind: .secondary, height: 32))
        default:
            Button(L("Verify again")) { app.verifyKey(model) }.buttonStyle(AXButtonStyle(kind: .primary, height: 32))
        }
    }

    // ─── 动作 ──────────────────────────────────────────────────────

    private func paste() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        draft = text
        save()
    }

    private func save() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        app.connectKey(draft, model: model)
        draft = ""
        repasting = false
        revealed = false
    }

    private func remove() {
        guard let account = model.capabilities.keyAccount else { return }
        app.saveKey(nil, account: account)
        app.keyCheckedAt = nil
    }
}

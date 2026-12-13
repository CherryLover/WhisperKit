import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 模型选择表（设计稿 ModelPicker）                                     │
// │                                                                  │
// │   筛选：全部 / 本机 / 云端                                           │
// │   本机组：Whisper（CoreML）+ Cohere（MLX）—— 下载 / 进度 / 使用       │
// │   云端组：Gemini —— 填写 API Key / 正在验证 / 使用 / Key 无效 ›        │
// │           两个角色（实时出字 · 整理与文件）+ 自付费提示                 │
// │   每张卡片底部一排能力标签（CapabilityTags，只读 Capabilities）        │
// │   底栏：本机占用 · 云端本月预估 · 用量与费用 · 管理已下载模型           │
// │                                                                  │
// │ 选中的模型负责全部识别，不混用、不回落。                               │
// └──────────────────────────────────────────────────────────────────┘

struct ModelPickerSheet: View {
    @Environment(AppStore.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @State private var managing = false
    @State private var filter = Filter.all

    enum Filter: Hashable { case all, local, cloud }

    var body: some View {
        VStack(spacing: 0) {
            header
            Segmented(options: [(Filter.all, L("All")), (.local, L("On device")), (.cloud, L("Cloud"))], selection: $filter)
                .padding(.horizontal, 24).padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if filter != .cloud { group(local, title: L("On device · runs on this Mac, no internet"), note: L("%lld models", local.count)) }
                    if filter != .local { group(cloud, title: L("Cloud · Google Gemini with your own API key"), note: cloudNote) }
                    Text(L("Tags mean the same everywhere: grey = supported, outlined = partly supported, struck through = not supported, orange = leaves this Mac or costs money."))
                        .font(.system(size: 12)).lineSpacing(3).foregroundStyle(Theme.muted).padding(.top, 6)
                }
                .padding(.horizontal, 24).padding(.bottom, 16)
                .motion(Motion.snappy, value: filter)
            }
            footer
        }
        .frame(width: 560, height: 760)
        .background(Color.white)
    }

    private var local: [ModelDescriptor] { app.registry.models.filter { !$0.isCloud } }
    private var cloud: [ModelDescriptor] { app.registry.models.filter(\.isCloud) }

    private var cloudNote: String {
        guard let model = cloud.first else { return "" }
        return switch app.registry.state(model.id) {
        case .installed: L("Connected")
        case .verifying: L("Verifying")
        case .unavailable(let error): error.title
        default: L("Not set up")
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Speech models")).font(.system(size: 18, weight: .semibold))
                Text(L("The selected model does all recognition: live text while recording, polishing after you stop, and imported files."))
                    .font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(L("Done")) { dismiss() }
                .buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 14).frame(height: 32)
                .background(Theme.chip, in: RoundedRectangle(cornerRadius: 8))
                .keyboardShortcut(.defaultAction).focusEffectDisabled()
        }
        .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 12)
    }

    @ViewBuilder private func group(_ models: [ModelDescriptor], title: String, note: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(hex: 0x4A4A46))
            Spacer()
            Text(note).font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 2).padding(.top, 10).padding(.bottom, 2)
        ForEach(models, id: \.id) { ModelRow(model: $0, managing: managing).transition(MotionTransition.row) }
    }

    private var footer: some View {
        let month = app.ledger.summary(in: UsageRange.month.interval()).costUSD
        return HStack(spacing: 12) {
            Text(L("On device %@ · cloud this month %@", Format.bytes(app.registry.usedBytes), Money.text(month)))
            Spacer()
            Button(L("Usage & cost")) { app.usageFocus = nil; openWindow(id: UsageView.windowID) }
                .buttonStyle(.plain).underline().foregroundStyle(Theme.ink)
            Button(managing ? L("Done managing") : L("Manage downloaded models")) { managing.toggle() }
                .buttonStyle(.plain).underline().foregroundStyle(Theme.ink)
        }
        .font(.system(size: 12)).foregroundStyle(Theme.muted)
        .padding(.horizontal, 24).padding(.vertical, 14)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

private struct ModelRow: View {
    @Environment(AppStore.self) private var app
    @Environment(\.openSettings) private var openSettings
    let model: ModelDescriptor
    let managing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(model.displayName).font(.system(size: 15, weight: .semibold))
                        if model.isCloud { cloudTag }
                        if let badge = model.badge { BadgeView(badge: badge) }
                    }
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if model.isCloud { cloudAction } else { DownloadAction(model: model, compact: true) { installedAction } }
            }
            if let roles = model.capabilities.roles { RoleTiles(roles: roles) }
            CapabilityTags(model: model)
            if model.capabilities.pricing != nil { BillingNote() }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(model.isCloud && !usable ? Color(hex: 0xFBFBFA) : .white, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(inUse ? Theme.ink : Color(hex: 0xE4E4E0), lineWidth: inUse ? 1.5 : 1))
        .motion(value: inUse)
        .motion(Motion.snappy, value: managing)
    }

    private var inUse: Bool { app.registry.selected?.id == model.id }
    private var usable: Bool { app.registry.state(model.id) == .installed }

    private var subtitle: String {
        let summary = model.localizedSummary.trimmingCharacters(in: CharacterSet(charactersIn: "。."))
        return model.isCloud ? summary : "\(model.runtime.rawValue) · \(summary)"
    }

    private var cloudTag: some View {
        Text(L("Cloud")).font(.system(size: 11, weight: .semibold)).foregroundStyle(CloudColors.cloudInk)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Color(hex: 0xE8EEFC), in: RoundedRectangle(cornerRadius: 4))
    }

    // ─── 云端动作：Key 状态决定 ──────────────────────────────────────

    @ViewBuilder private var cloudAction: some View {
        if managing, app.registry.state(model.id) != .needsSetup {
            Button(L("Remove key"), role: .destructive) { Task { await app.registry.delete(model.id) } }
                .buttonStyle(AXButtonStyle(kind: .secondary, height: 32))
        } else {
            cloudState
        }
    }

    @ViewBuilder private var cloudState: some View {
        switch app.registry.state(model.id) {
        case .installed: installedAction
        case .verifying:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text(L("Verifying key…")) }.font(.system(size: 12))
        case .unavailable(let error):
            Button { goToSettings() } label: { Text(verbatim: error.title + " ›").fontWeight(.semibold) }
                .buttonStyle(.plain).font(.system(size: 12))
                .foregroundStyle(error.tone == .red ? Theme.error : CloudColors.warnInk)
        default:
            Button(L("Add API key")) { goToSettings() }.buttonStyle(AXButtonStyle(kind: .primary, height: 32))
        }
    }

    private func goToSettings() {
        SettingsTab.cloud.select()
        openSettings()
    }

    @ViewBuilder private var installedAction: some View {
        if managing {
            Button(L("Delete"), role: .destructive) { Task { await app.registry.delete(model.id) } }
                .buttonStyle(AXButtonStyle(kind: .secondary, height: 32))
                .disabled(inUse && app.isBusy)          // 录音 / 转写正用着它
                .help(inUse && app.isBusy ? L("In use by the current task") : "")
        } else if inUse {
            Label(L("In use"), systemImage: "checkmark").font(.system(size: 13, weight: .semibold))
                .transition(MotionTransition.item)
        } else {
            Button(L("Use")) { app.registry.use(model.id) }.buttonStyle(AXButtonStyle(kind: .secondary, height: 32))
        }
    }
}

/// 云端模型的两个角色：录音时实时出字 · 整理全文与导入文件。
private struct RoleTiles: View {
    let roles: Capabilities.Roles

    var body: some View {
        HStack(spacing: 6) {
            tile(L("Live text while recording"), roles.liveName)
            tile(L("Polishing · imported files"), roles.batchName)
        }
    }

    private func tile(_ label: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).foregroundStyle(Theme.muted)
            Text(name).fontWeight(.semibold)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: 0xF4F7FD), in: RoundedRectangle(cornerRadius: 8))
    }
}

// ─── 表单共用 ──────────────────────────────────────────────────────

struct SheetHeader: View {
    let title: String
    let onDone: () -> Void

    var body: some View {
        HStack {
            Text(title).font(.system(size: 18, weight: .semibold))
            Spacer()
            Button(L("Done"), action: onDone)
                .buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 14).frame(height: 32)
                .background(Theme.chip, in: RoundedRectangle(cornerRadius: 8))
                .keyboardShortcut(.defaultAction)
                .focusEffectDisabled()
        }
        .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 12)
    }
}

struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary).padding(.top, 8)
    }
}

import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 侧栏底部的模型芯片 + 点开的切换菜单（设计稿 MacMainCloud / ModeIndicators）│
// │                                                                  │
// │   芯片：圆点（绿 = 本机 · 蓝 = 云端 · 橙 = 云端出错 · 灰 = 没有模型）    │
// │         名字 + 一行说明（本机 · 不联网 / 云端 · 你的 API Key / Key 无效 …）│
// │   菜单：本机 / 云端分组快速切换 · 管理模型… · 用量与费用… · 云端状态行   │
// └──────────────────────────────────────────────────────────────────┘

struct ModelChip: View {
    @Environment(AppStore.self) private var app

    var body: some View {
        HStack(spacing: 8) {
            Dot(color: look.dot)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.registry.selected?.displayName ?? L("No model downloaded"))
                    .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                if let sub = look.sub {
                    Text(sub).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .contentTransition(.opacity)
        .motion(value: look.sub)
    }

    /// 圆点颜色 + 第二行说明，全由「当前模型 + 状态」决定。
    private var look: (dot: Color, sub: String?) {
        guard let model = app.registry.selected else { return (CloudColors.idle, nil) }
        guard model.isCloud else { return (CloudColors.local, L("On device · offline")) }
        if case .unavailable(let error) = app.registry.state(model.id) {
            return (CloudColors.warn, L("%@ · click to check", error.title))
        }
        return (CloudColors.cloud, L("Cloud · your API key"))
    }
}

struct ModelSwitcher: View {
    @Environment(AppStore.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            group(L("On device"), app.registry.installed.filter { !$0.isCloud })
            group(L("Cloud"), app.registry.models.filter(\.isCloud))
            Divider().padding(.vertical, 6).padding(.horizontal, 4)
            item(L("Manage models…")) { app.sheet = .models }
            item(L("Usage and cost…")) { app.usageFocus = nil; openWindow(id: UsageView.windowID) }
            if let cloud = app.registry.models.first(where: \.isCloud), app.registry.state(cloud.id) != .needsSetup {
                status(cloud)
            }
        }
        .padding(6)
        .frame(width: 300)
        .font(.system(size: 13))
    }

    @ViewBuilder private func group(_ title: String, _ models: [ModelDescriptor]) -> some View {
        if !models.isEmpty {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
                .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 4)
            ForEach(models, id: \.id) { row($0) }
        }
    }

    private func row(_ model: ModelDescriptor) -> some View {
        let on = app.registry.selected?.id == model.id
        return Button { pick(model) } label: {
            HStack(spacing: 10) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).opacity(on ? 1 : 0).frame(width: 14)
                Text(model.displayName).fontWeight(on ? .semibold : .regular)
                Spacer()
                Text(meta(model)).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(on ? Theme.chip : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func meta(_ model: ModelDescriptor) -> String {
        if let roles = model.capabilities.roles {
            return app.registry.state(model.id).keepsSelection
                ? "\(roles.liveName.replacingOccurrences(of: "Gemini ", with: "")) + \(roles.batchName.replacingOccurrences(of: "Gemini ", with: ""))"
                : L("Add API key")
        }
        return model.sizeText ?? ""
    }

    /// 云端没配好 Key：去设置；否则直接选用。
    private func pick(_ model: ModelDescriptor) {
        close()
        guard app.registry.state(model.id).keepsSelection else {
            SettingsTab.cloud.select()
            openSettings()
            return
        }
        app.registry.use(model.id)
    }

    private func item(_ title: String, action: @escaping () -> Void) -> some View {
        Button { close(); action() } label: {
            Text(title).padding(.leading, 34).padding(.trailing, 10).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func status(_ cloud: ModelDescriptor) -> some View {
        let problem: CloudError? = if case .unavailable(let e) = app.registry.state(cloud.id) { e } else { nil }
        return HStack(spacing: 6) {
            Dot(color: problem == nil ? CloudColors.local : CloudColors.warn, size: 7)
            Text(problem.map { "\(cloud.displayName) · \($0.title)" } ?? L("%@ connected · billed to your API key", cloud.displayName))
        }
        .font(.system(size: 12)).foregroundStyle(Theme.muted)
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 6)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .padding(.top, 4)
    }
}

import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 模型选择表：CoreML（Whisper）一组，MLX（新一代）一组                   │
// │ 每行右侧：使用中 ✓ / 使用 / 下载 / 进度 / 失败重试；                   │
// │ 「管理已下载模型」切换到删除模式。                                     │
// └──────────────────────────────────────────────────────────────────┘

struct ModelPickerSheet: View {
    @Environment(AppStore.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var managing = false

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: L("Speech models")) { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    group(.coreML) { SectionTitle(text: L("Ready to use")) }
                    group(.mlx) {
                        HStack(spacing: 8) {
                            SectionTitle(text: L("Next-gen models"))
                            Text(L("MLX engine")).font(.system(size: 11)).foregroundStyle(Color(hex: 0x8A4B0F))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color(hex: 0xFDF1E3), in: RoundedRectangle(cornerRadius: 4))
                        }
                        .padding(.top, 14)
                    }
                    Text(L("Next-gen models run on the MLX engine, entirely on this Mac like Whisper. Switch to them here once downloaded."))
                        .font(.system(size: 12)).lineSpacing(3).foregroundStyle(Theme.secondary).padding(.top, 4)
                }
                .padding(.horizontal, 24).padding(.bottom, 20)
            }
            footer
        }
        .frame(width: 560, height: 640)
        .background(Color.white)
    }

    @ViewBuilder
    private func group<Title: View>(_ runtime: ModelDescriptor.Runtime, @ViewBuilder title: () -> Title) -> some View {
        title()
        ForEach(app.registry.models.filter { $0.runtime == runtime }, id: \.id) { model in
            ModelRow(model: model, managing: managing)
        }
    }

    private var footer: some View {
        HStack {
            Text(L("Using %@", Format.bytes(app.registry.usedBytes)))
            Spacer()
            Button(managing ? L("Done managing") : L("Manage downloaded models")) { managing.toggle() }
                .buttonStyle(.plain).underline().foregroundStyle(Theme.ink)
        }
        .font(.system(size: 12)).foregroundStyle(Theme.secondary)
        .padding(.horizontal, 24).padding(.vertical, 14)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

private struct ModelRow: View {
    @Environment(AppStore.self) private var app
    let model: ModelDescriptor
    let managing: Bool

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(model.displayName).font(.system(size: 15, weight: .semibold))
                    if let badge = model.badge { BadgeView(badge: badge) }
                }
                Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            DownloadAction(model: model, compact: true) { installedAction }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(model.runtime == .mlx ? Theme.ground : .white, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(inUse ? Theme.ink : Color(hex: 0xE4E4E0), lineWidth: inUse ? 1.5 : 1))
        .motion(value: inUse)
        .motion(Motion.snappy, value: managing)
    }

    private var inUse: Bool { app.registry.selected?.id == model.id }

    private var subtitle: String {
        let summary = model.localizedSummary.trimmingCharacters(in: CharacterSet(charactersIn: "。."))
        return ([summary] + [model.sizeText].compactMap { $0 }).joined(separator: " · ")
    }

    @ViewBuilder
    private var installedAction: some View {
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

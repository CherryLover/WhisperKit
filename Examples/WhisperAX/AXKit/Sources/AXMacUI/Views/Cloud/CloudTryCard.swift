import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 设置 › 云端 › 试一下识别（设计稿 SettingsCloud 下半 + CloudTryStates） │
// │                                                                  │
// │   4 段内置示例（时长 · 预估费用）+「用我自己的文件试一下…」            │
// │   未配置 → 置灰 · 识别中 → 步骤 + 骨架 + 取消                        │
// │   成功 → 文字 · 耗时 · 本次费用 · 已记入用量（来源：测试）             │
// │   失败 → 原因 + 未计费 + 下一步（重新粘贴 / 中转 / 充值 / 稍后重试）   │
// └──────────────────────────────────────────────────────────────────┘

struct CloudTryCard: View {
    @Environment(AppStore.self) private var app
    @Environment(\.openWindow) private var openWindow
    let model: ModelDescriptor
    /// 失败卡片「重新粘贴 / 设置中转」：交给上层（Key 卡片在同一页上方）。
    var onFix: (CloudError) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Run a built-in sample through full recognition. The text and cost are added to usage (source: test)."))
                .font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) { ForEach(TrialSample.all) { row($0) } }
            outcome
            Button(L("Try with my own file…")) { app.tryOwnFile() }
                .buttonStyle(AXButtonStyle(kind: .secondary, height: 32))
                .disabled(!app.canTry || trial.phase == .running)
            if !app.canTry {
                Text(L("Fill in and test your API key above before trying recognition."))
                    .font(.system(size: 12)).foregroundStyle(Color(hex: 0x4A4A46))
            }
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 16)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
        .motion(Motion.snappy, value: trial.phase)
    }

    private var trial: CloudTrial { app.trial }

    // ─── 示例列表 ──────────────────────────────────────────────────

    private func row(_ sample: TrialSample) -> some View {
        let on = trial.sampleID == sample.id && trial.phase != .idle
        return Button { app.runTrial(sample) } label: {
            HStack(spacing: 10) {
                Image(systemName: "play.fill").font(.system(size: 10))
                    .foregroundStyle(on ? .white : Color(hex: 0x3A3A37))
                    .frame(width: 28, height: 28).background(on ? Theme.ink : Theme.chip, in: Circle())
                Text(sample.title).font(.system(size: 13, weight: on ? .semibold : .regular))
                Spacer()
                Text(Format.clock(sample.seconds, compact: true)).monospacedDigit()
                Text(estimate(sample.seconds)).monospacedDigit().frame(width: 92, alignment: .trailing)
            }
            .font(.system(size: 12)).foregroundStyle(app.canTry ? Theme.ink : Theme.faint)
            .padding(.horizontal, 10).frame(height: 44)
            .background(on ? Theme.chip : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!app.canTry || trial.phase == .running)
        .accessibilityLabel(L("Try %@", sample.title))
    }

    private func estimate(_ seconds: Double) -> String {
        model.capabilities.pricing.map { Money.text(Money.estimate(seconds, rate: $0.batch)) } ?? ""
    }

    // ─── 结果区 ────────────────────────────────────────────────────

    @ViewBuilder private var outcome: some View {
        switch trial.phase {
        case .idle: EmptyView()
        case .running: running.transition(MotionTransition.rise)
        case .done: done.transition(MotionTransition.rise)
        case .failed: failed.transition(MotionTransition.rise)
        }
    }

    private var heading: some View {
        Text(verbatim: trial.seconds > 0 ? "\(trial.name) · \(Format.clock(trial.seconds, compact: true))" : trial.name)
            .font(.system(size: 13, weight: .semibold))
    }

    private var running: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading
            Text(verbatim: "✓ " + L("Audio ready")).foregroundStyle(Theme.green)
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(L("%@ recognizing", model.capabilities.roles?.batchName ?? model.displayName))
            }
            .foregroundStyle(CloudColors.link)
            Text(verbatim: "· " + L("Working out the cost")).foregroundStyle(Color(hex: 0x6B6B66))
            Button(L("Cancel")) { app.cancelTrial() }.buttonStyle(AXButtonStyle(kind: .secondary, height: 30))
        }
        .font(.system(size: 12))
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(hex: 0xE4E4E0)))
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading
            Text(trial.text.isEmpty ? L("(no speech recognized)") : "「\(trial.text)」")
                .font(.system(size: 14)).lineSpacing(5).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                tile(L("Time taken"), L("%.1f s", trial.latency))
                tile(L("This request"), Money.text(trial.cost))
            }
            Label(L("%@ · added to usage · source: test", trial.model), systemImage: "checkmark")
                .font(.system(size: 12)).foregroundStyle(Theme.green)
            HStack(spacing: 8) {
                Button(L("Try another")) { app.cancelTrial() }.buttonStyle(AXButtonStyle(kind: .primary, height: 30))
                Button(L("View usage")) { openWindow(id: UsageView.windowID) }.buttonStyle(AXButtonStyle(kind: .secondary, height: 30))
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(hex: 0xE4E4E0)))
    }

    private func tile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).foregroundStyle(Theme.muted)
            Text(value).fontWeight(.bold).monospacedDigit()
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.sheet, in: RoundedRectangle(cornerRadius: 6))
    }

    private var failed: some View {
        let error = trial.error
        let red = error?.tone == .red
        return VStack(alignment: .leading, spacing: 6) {
            heading
            Text(error?.title ?? L("Recognition failed")).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(red ? Theme.error : CloudColors.warnInk)
            Text(TextJoin.join([error?.userMessage ?? trial.message, L("Not billed.")]))
                .font(.system(size: 12)).foregroundStyle(Color(hex: 0x4A4A46)).fixedSize(horizontal: false, vertical: true)
            if let error { Text(L("Error code %@", error.code)).font(.system(size: 11)).foregroundStyle(Theme.muted) }
            fix(error)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(red ? Color(hex: 0xF2C9C5) : Color(hex: 0xF0D9BC)))
    }

    @ViewBuilder private func fix(_ error: CloudError?) -> some View {
        switch error?.fix {
        case .settings(let title)?:
            Button(title) { if let error { onFix(error) } }.buttonStyle(.axLink).fontWeight(.semibold)
        case .link(let title, let url)?:
            Link(destination: url) { Text(title).underline().fontWeight(.semibold) }
                .font(.system(size: 12)).foregroundStyle(Theme.ink)
        default:
            Button(L("Try again")) { retry() }.buttonStyle(.axLink).fontWeight(.semibold)
        }
    }

    private func retry() {
        guard let sample = TrialSample.all.first(where: { $0.id == trial.sampleID }) else { return app.cancelTrial() }
        app.runTrial(sample)
    }
}

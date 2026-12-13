import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 模型相关的小部件：徽章、体积说明、下载动作区。                         │
// │ 首次引导卡片与模型选择表共用 DownloadAction，下载 / 取消 / 失败重试    │
// │ 在两处表现一致——永远没有灰掉的按钮。                                 │
// └──────────────────────────────────────────────────────────────────┘

struct BadgeView: View {
    let badge: ModelDescriptor.Badge

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(colors.1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(colors.0, in: RoundedRectangle(cornerRadius: 4))
    }

    private var title: String {
        switch badge {
        case .recommended: L("Recommended")
        case .new: L("New")
        case .fastest: L("Fastest")
        }
    }

    private var colors: (Color, Color) {
        switch badge {
        case .recommended: (Theme.ink, .white)
        case .new: (Color(hex: 0xFDF1E3), Color(hex: 0x8A4B0F))
        case .fastest: (Theme.chip, Color(hex: 0x4A4A46))
        }
    }
}

extension ModelDescriptor {
    var localizedSummary: String { L(summary) }
    var sizeText: String? { approxBytes.map(Format.bytes) }
}

// ─── 下载动作区 ────────────────────────────────────────────────────

/// 按安装状态显示：下载按钮 / 进度 + 取消 / 失败 + 重试。已安装时显示 installed 内容。
struct DownloadAction<Installed: View>: View {
    @Environment(AppStore.self) private var app
    let model: ModelDescriptor
    var compact = false
    @ViewBuilder var installed: Installed

    var body: some View {
        Group {
            switch state {
            case .notInstalled: downloadButton
            case .downloading(let fraction): progress(fraction)
            case .failed(let message): failure(message)
            case .installed: installed
            case .needsSetup: note(L("Add your API key in Settings › Cloud"))
            case .verifying: verifying
            case .unavailable(let error): cloudFailure(error)
            }
        }
        .transition(MotionTransition.item)
        .motion(value: phase)
    }

    private var state: InstallState { app.registry.state(model.id) }

    /// 只在换形态时过渡；下载中的百分比走进度条与数字自身的动画。
    private var phase: Int {
        switch state {
        case .notInstalled, .needsSetup: 0
        case .downloading, .verifying: 1
        case .failed, .unavailable: 2
        case .installed: 3
        }
    }

    // ─── 云端（最小可用；完整卡片见设计稿 ModelPicker / CloudKeyStates） ──

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var verifying: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(L("Verifying key…")).font(.system(size: 12))
        }
    }

    private func cloudFailure(_ error: CloudError) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(error.userMessage).font(.system(size: 12)).foregroundStyle(Theme.errorInk)
                .fixedSize(horizontal: false, vertical: true)
            Button(L("Verify again")) { app.registry.download(model.id) }
                .buttonStyle(AXButtonStyle(kind: .secondary, height: 30))
        }
        .frame(maxWidth: compact ? 220 : nil, alignment: .leading)
    }

    private var downloadButton: some View {
        Button(L("Download")) { app.registry.download(model.id) }
            .buttonStyle(AXButtonStyle(kind: .secondary, height: compact ? 32 : 34))
            .frame(maxWidth: compact ? nil : .infinity)
    }

    private func progress(_ fraction: Double) -> some View {
        VStack(alignment: compact ? .trailing : .leading, spacing: 6) {
            if !compact { ProgressTrack(fraction: fraction) }
            HStack {
                Text(L("Downloading %d%%", Int(fraction * 100))).font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .rollingNumber(Int(fraction * 100))
                if !compact { Spacer() }
                Button(L("Cancel")) { app.registry.cancel(model.id) }.buttonStyle(.axLink).font(.system(size: 12))
            }
            if compact { ProgressTrack(fraction: fraction, height: 4) }
        }
        .frame(width: compact ? 150 : nil)
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message).font(.system(size: 12)).foregroundStyle(Theme.errorInk)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(L("Retry download")) { app.registry.download(model.id) }
                    .buttonStyle(AXButtonStyle(kind: .primary, height: 30))
                if let smaller = smallerAlternative {
                    Button(L("Try a smaller one")) { app.registry.download(smaller.id) }
                        .buttonStyle(AXButtonStyle(kind: .secondary, height: 30))
                }
            }
        }
        .frame(maxWidth: compact ? 220 : nil, alignment: .leading)
    }

    /// 「换个小一点的」：体积已知且更小、尚未安装的模型里最小的一个。
    private var smallerAlternative: ModelDescriptor? {
        app.registry.models
            .filter { $0.id != model.id && app.registry.state($0.id) == .notInstalled }
            .filter { ($0.approxBytes ?? .max) < (model.approxBytes ?? .max) }
            .min { ($0.approxBytes ?? .max) < ($1.approxBytes ?? .max) }
    }
}

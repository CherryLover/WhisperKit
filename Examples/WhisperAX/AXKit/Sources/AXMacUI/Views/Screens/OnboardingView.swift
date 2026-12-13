import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 01 首次启动：没有任何可用模型时，主区域直接让人挑一个下载。            │
// │ 卡片就地显示进度 / 取消 / 失败重试；下载完成后自动选中并进入就绪页。   │
// └──────────────────────────────────────────────────────────────────┘

struct OnboardingView: View {
    @Environment(AppStore.self) private var app

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 10) {
                Text(L("Pick a speech model to get started"))
                    .font(.system(size: 26, weight: .bold))
                Text(L("The model downloads once. After that, everything runs on this Mac, even offline."))
                    .font(.system(size: 14)).foregroundStyle(Theme.muted)
            }
            .multilineTextAlignment(.center)

            HStack(alignment: .top, spacing: 16) {
                ForEach(featured, id: \.id) { OnboardingCard(model: $0) }
            }
            .fixedSize(horizontal: false, vertical: true)

            Text(L("You can switch models anytime from the bottom left · You can close this window while it downloads"))
                .font(.system(size: 12)).foregroundStyle(Theme.secondary)
        }
        .padding(.horizontal, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 设计稿的三张卡：推荐 → 新 → 最快。
    private var featured: [ModelDescriptor] {
        let order: [ModelDescriptor.Badge?] = [.recommended, .new, .fastest]
        return order.compactMap { badge in app.registry.models.first { $0.badge == badge } }
    }
}

private struct OnboardingCard: View {
    @Environment(AppStore.self) private var app
    let model: ModelDescriptor

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if let badge = model.badge { BadgeView(badge: badge) }
                Text(model.runtime.rawValue).font(.system(size: 11)).foregroundStyle(Theme.secondary)
            }
            Text(model.displayName).font(.system(size: 16, weight: .bold))
            Text(model.localizedSummary).font(.system(size: 12)).lineSpacing(3).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let size = model.sizeText {
                Text(size).font(.system(size: 12)).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 0)
            DownloadAction(model: model) {
                Button(L("Use this model")) { app.registry.use(model.id) }
                    .buttonStyle(.axPrimary).frame(maxWidth: .infinity)
            }
            .padding(.top, 4)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(active ? Theme.ink : Theme.border, lineWidth: active ? 2 : 1))
        .motion(value: active)
    }

    /// 正在下载的卡片加粗描边，表示「这就是你选的」。
    private var active: Bool {
        if case .downloading = app.registry.state(model.id) { return true }
        return false
    }
}

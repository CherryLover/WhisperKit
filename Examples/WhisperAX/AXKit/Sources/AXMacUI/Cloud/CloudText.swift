import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ CloudError → 用户看得懂的话（错误卡片 / 模型卡片 / 设置页 / 试识别共用） │
// │ 引擎只给枚举，翻译只在这里。                                          │
// │                                                                  │
// │   userMessage  一句话原因          title  卡片标题                   │
// │   tone         红 / 橙 / 灰         fix    下一步（去设置 / 开链接）    │
// └──────────────────────────────────────────────────────────────────┘

extension CloudError {
    var userMessage: String {
        switch self {
        case .missingKey: L("Add your API key to use this model")
        case .invalidKey: L("The API key was rejected. It may be incomplete or deleted in AI Studio.")
        case .regionUnavailable: L("The service isn't available from your network's region. Use a proxy or relay.")
        case .paymentRequired: L("Your Google prepaid credits are used up. Add credits in AI Studio.")
        case .serviceDisabled: L("The Gemini API isn't enabled for this key's project.")
        case .permissionDenied: L("This key doesn't have permission to use the model.")
        case .modelUnavailable: L("This key can't access the transcription models.")
        case .rateLimited: L("Too many requests — rate limited. Try again shortly.")
        case .network: L("Can't reach Google. Check your network.")
        case .timeout: L("The cloud didn't respond in time.")
        case .audioTooLong: L("The audio is longer than the cloud's 8-hour limit.")
        case .disconnected: L("The live connection was closed.")
        case .server: L("Google's service had an error. Try again.")
        case .rejected: L("The request was rejected.")
        case .badResponse: L("Unexpected response from the cloud.")
        }
    }

    /// 卡片标题（短）。
    var title: String {
        switch self {
        case .missingKey: L("No API key yet")
        case .invalidKey: L("API key invalid")
        case .regionUnavailable: L("Not available in your region")
        case .paymentRequired: L("Prepaid credits used up")
        case .serviceDisabled: L("API not enabled")
        case .permissionDenied: L("Permission denied")
        case .modelUnavailable: L("Model unavailable")
        case .rateLimited: L("Rate limited")
        case .network: L("Network unavailable")
        case .timeout: L("Cloud timed out")
        case .audioTooLong: L("File too long for the cloud")
        case .disconnected: L("Live connection closed")
        case .server, .rejected, .badResponse: L("Cloud request failed")
        }
    }

    enum Tone { case red, orange, neutral }

    /// 红 = Key 本身 / 文件本身的问题；橙 = 账户、地区、额度；灰 = 临时性问题。
    var tone: Tone {
        switch self {
        case .missingKey, .invalidKey, .permissionDenied, .audioTooLong: .red
        case .regionUnavailable, .paymentRequired, .serviceDisabled, .modelUnavailable, .rateLimited: .orange
        default: .neutral
        }
    }

    /// 下一步：去设置改 Key / 中转，或打开 Google 的页面。
    enum Fix { case settings(String), link(String, URL), retryLater }

    var fix: Fix {
        switch self {
        case .missingKey, .invalidKey: .settings(L("Paste the key again"))
        case .regionUnavailable: .settings(L("Set up a proxy or relay"))
        case .paymentRequired: .link(L("Add credits / view billing in AI Studio"), CloudLinks.billing)
        case .serviceDisabled, .permissionDenied, .modelUnavailable: .link(L("Open AI Studio"), CloudLinks.apiKeys)
        default: .retryLater
        }
    }
}

// ─── 链接 ──────────────────────────────────────────────────────────

enum CloudLinks {
    static let apiKeys = URL(string: "https://aistudio.google.com/apikey")!
    static let pricing = URL(string: "https://ai.google.dev/gemini-api/docs/pricing")!
    /// 预付额度充值 / 余额 / 交易记录（AI Studio Billing，见 ai.google.dev/gemini-api/docs/billing）。
    static let billing = URL(string: "https://aistudio.google.com/billing")!
    static let rateLimits = URL(string: "https://aistudio.google.com/rate-limit")!
}

// ─── 金额 ──────────────────────────────────────────────────────────

enum Money {
    /// 预估金额：≥ $0.01 两位小数，更小的四位（单次识别常见 $0.0008）；0 显示 $0。
    static func text(_ usd: Double, approx: Bool = true) -> String {
        guard usd > 0 else { return "$0" }
        let digits = usd >= 0.01 ? 2 : 4
        return (approx ? "≈ " : "") + "$" + String(format: "%.\(digits)f", usd)
    }

    /// 按时长估算一次整段识别的费用。
    static func estimate(_ seconds: Double, rate: TokenRate) -> Double {
        let t = TokenRate.estimatedTokens(seconds: seconds)
        return rate.cost(input: t.input, output: t.output)
    }
}

import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ CloudError → 用户看得懂的一句话（错误卡片 / 模型卡片 / 设置页共用）     │
// │ 引擎只给枚举，翻译只在这里。                                          │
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
}

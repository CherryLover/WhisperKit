import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ GeminiCatalog：常量的唯一出处                                       │
// │                                                                  │
// │   一个对外模型「Google Gemini」(id gemini-transcribe-1)             │
// │     ├─ 实时出字   → gemini-transcribe-live-1（WebSocket 原生流式）   │
// │     └─ 整理 / 文件 → gemini-transcribe-1（Interactions API）         │
// │   价格 · 上限 · 语言码映射 · 端点                                     │
// └──────────────────────────────────────────────────────────────────┘

public enum GeminiCatalog {
    /// 对外（持久化、选择）用的模型 id。
    public static let modelID = "gemini-transcribe-1"
    static let batchModel = "gemini-transcribe-1"
    static let liveModel = "gemini-transcribe-live-1"
    /// SecretStore 里的账户名。
    public static let keyAccount = "gemini"

    public static let defaultEndpoint = URL(string: "https://generativelanguage.googleapis.com")!

    // ─── 价格（https://aistudio.google.com/docs/pricing，2026-12-13 读取） ──
    //   Transcribe 1：输入 $1.25 / 输出 $7.50 每百万 token（≈ $0.19/小时）
    //   Live 1      ：输入 $2.50 / 输出 $15.00 每百万 token（≈ $0.38/小时）
    public static let pricing = Pricing(
        batch: TokenRate(inputPerMillion: 1.25, outputPerMillion: 7.50),
        live: TokenRate(inputPerMillion: 2.50, outputPerMillion: 15.00),
        asOf: "2026-12-13", source: URL(string: "https://aistudio.google.com/docs/pricing")!)

    // ─── 上限（模型卡 / 转写指南） ─────────────────────────────────
    /// 单次请求最长 8 小时。
    static let maxSeconds = 8.0 * 3600
    /// 说话人区分只对 ≤ 15 分钟的音频有效，最多 8 人。
    static let diarizationLimit = 15.0 * 60
    static let maxSpeakers = 8
    /// Live 单个连接最长约 10 分钟。
    static let liveSessionLimit = 10.0 * 60
    /// WAV 不超过这个大小就内联 base64（≈ 10 分钟 16k 单声道）；更大走 Files API。
    static let inlineBytes = 20 * 1024 * 1024
    /// 超过 1 小时用 background 模式 + 轮询（官方建议 1–8 小时这样做）。
    static let backgroundSeconds = 3600.0

    public static let descriptor = ModelDescriptor(
        id: modelID, displayName: "Google Gemini", runtime: .cloud,
        summary: "93 languages, mixed Chinese and English, needs internet",
        approxBytes: nil, badge: nil, languages: nil,
        capabilities: Capabilities(
            timestamps: .word, liveTimestamps: false, maxSpeakers: maxSpeakers, diarizationLimit: diarizationLimit,
            liveMode: .native, offline: false, uploadsAudio: true, keyAccount: keyAccount, pricing: pricing,
            roles: .init(liveID: liveModel, liveName: "Gemini Live 1", batchID: batchModel, batchName: "Gemini Transcribe 1",
                         liveSession: liveSessionLimit)))

    // ─── 语言码 ────────────────────────────────────────────────────

    /// App 内的语言码（ISO 639-1，如 "zh"）→ Gemini 的 BCP-47 提示；nil = 自动检测（含中英混说）。
    static func languageCodes(_ code: String?) -> [String] {
        guard let code, !code.isEmpty else { return [] }
        return [bcp47[code] ?? code]
    }

    /// 反向：响应里的 "cmn-Hans-CN" / "en-US" / "en" → "zh" / "en"。
    static func appLanguage(_ code: String?) -> String? {
        guard let code, !code.isEmpty else { return nil }
        if let hit = bcp47.first(where: { $0.value == code }) { return hit.key }
        let base = code.split(separator: "-").first.map(String.init) ?? code
        return ["cmn": "zh", "yue": "zh"][base] ?? base
    }

    private static let bcp47: [String: String] = [
        "zh": "cmn-Hans-CN", "en": "en-US", "ja": "ja-JP", "ko": "ko-KR", "fr": "fr-FR", "de": "de-DE",
        "es": "es-ES", "it": "it-IT", "pt": "pt-BR", "ru": "ru-RU", "ar": "ar-EG", "vi": "vi-VN",
        "nl": "nl-NL", "pl": "pl-PL", "el": "el-GR", "tr": "tr-TR", "hi": "hi-IN", "id": "id-ID",
        "th": "th-TH", "uk": "uk-UA", "sv": "sv-SE", "yue": "yue-Hant-HK",
    ]
}

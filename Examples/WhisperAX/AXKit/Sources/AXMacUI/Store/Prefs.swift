import AXEngine
import AXGemini
import AXWhisper
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ Prefs：UserDefaults 键的唯一出处。                                  │
// │ 上传四个键沿用旧版（iOS ContentView 也在用），不能改名。              │
// └──────────────────────────────────────────────────────────────────┘

enum Prefs {
    // 自动上传（与旧版共享）
    static let enableTextUpload = "enableTextUpload"
    static let textUploadURL = "textUploadURL"
    static let enableAudioUpload = "enableAudioUpload"
    static let audioUploadURL = "audioUploadURL"

    // 识别
    static let language = "ax.language"            // "" = 自动检测
    static let translate = "ax.translate"          // 仅 Whisper
    static let showTimestamps = "ax.showTimestamps"

    // 云端识别（只有支持的引擎会用）
    static let cloudMode = "ax.cloudMode"          // TranscribeOptions.Mode.rawValue：verbatim（默认）/ smart
    static let diarize = "ax.diarize"              // 区分说话人（云端 ≤ 15 分钟才生效）
    static let vocabulary = "ax.vocabulary"        // [String] 自定义词汇
    static let cloudEndpoint = "ax.cloudEndpoint"  // 自定义中转根地址；"" = 直连 Google
    static let cloudConfirmed = "ax.cloudConfirmed" // 首次使用云端的确认弹窗「以后不再提示」
    static let usageLabels = "ax.usageLabels"      // [记录 id: 名称]：没有对应记录的用量（试一下识别）显示什么

    // 高级 / 其它
    static let compute = "ax.compute"              // WhisperTuning.Compute.rawValue
    static let selectedModel = "ax.selectedModel"
    static let micDevice = "ax.micDevice"          // CoreAudio 设备 UID，"" = 系统默认
    static let micTestModel = "ax.micTestModel"    // 测试麦克风用哪个本机模型；"" = 当前本机模型 / 第一个已安装的
    static let keepAudio = "ax.keepAudio"          // 关 = 不写 audio.wav（自动上传仍用内存采样）

    // 菜单栏快速录音
    static let menuBarIcon = "ax.menuBarIcon"      // 显示菜单栏图标
    static let quickCombo = "ax.quickCombo"        // 全局快捷键 KeyCombo.encoded；"" = 已清除；缺省 ⌥Space

    // 设置窗口
    static let settingsTab = "ax.settingsTab"      // SettingsTab.rawValue：上次停在哪个 tab

    // 录音悬浮气泡
    static let recordingBubble = "ax.recordingBubble"  // 录音时屏幕底部显示气泡

    static func register(_ defaults: UserDefaults = .standard) {
        defaults.register(defaults: [showTimestamps: true, keepAudio: true, compute: WhisperTuning.Compute.auto.rawValue,
                                     menuBarIcon: true, recordingBubble: true])
    }

    /// 快速录音的全局快捷键；nil = 用户清除了。
    static var quickKey: KeyCombo? {
        KeyCombo.stored(UserDefaults.standard.string(forKey: quickCombo))
    }

    /// Whisper 引擎的调参，每次 load / transcribe 时现读。
    @Sendable static func whisperTuning() -> WhisperTuning {
        let d = UserDefaults.standard
        return WhisperTuning(
            compute: WhisperTuning.Compute(rawValue: d.string(forKey: compute) ?? "") ?? .auto,
            translate: d.bool(forKey: translate)
        )
    }

    /// 未注册默认值时（例如单测）也按「保留」处理。
    static var keepsAudio: Bool {
        UserDefaults.standard.object(forKey: keepAudio) as? Bool ?? true
    }

    static var transcribeMode: TranscribeOptions.Mode {
        TranscribeOptions.Mode(rawValue: UserDefaults.standard.string(forKey: cloudMode) ?? "") ?? .verbatim
    }

    static var diarizeOn: Bool { UserDefaults.standard.bool(forKey: diarize) }

    static var vocabularyTerms: [String] { UserDefaults.standard.stringArray(forKey: vocabulary) ?? [] }

    /// 云端识别超过这么长（秒）的文件先报预估费用再开始；DEBUG -AXLongFileMinutes 可调低以便验证。
    static var longFileSeconds: Double {
        #if DEBUG
        let minutes = UserDefaults.standard.double(forKey: "AXLongFileMinutes")
        if minutes > 0 { return minutes * 60 }
        #endif
        return 30 * 60
    }

    /// 设置了自定义中转（有效的地址）。
    static var usesRelay: Bool { cloudBase() != GeminiCatalog.defaultEndpoint }

    /// 云端服务根地址，每次请求现读（设置里改了立即生效）。
    @Sendable static func cloudBase() -> URL {
        let text = UserDefaults.standard.string(forKey: cloudEndpoint) ?? ""
        return URL(string: text).flatMap { $0.scheme == nil ? nil : $0 } ?? GeminiCatalog.defaultEndpoint
    }

    static var languageCode: String? {
        let code = UserDefaults.standard.string(forKey: language) ?? ""
        return code.isEmpty ? nil : code
    }
}

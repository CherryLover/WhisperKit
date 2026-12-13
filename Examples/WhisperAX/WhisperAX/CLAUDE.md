# WhisperAX App（fork 定制）

上游示例 App 之上，fork 加了：**中英文本地化**、**转写完成自动上传**，以及 **Mac 端整套新界面**（AXKit 本地包）。
其余一律跟随 upstream（argmaxinc/argmax-oss-swift），同步方式：`main` ff 到 `upstream/main`，`develop` rebase 其上。

```
WhisperAX/                        App target
├── WhisperAXApp.swift            入口：macOS → AXMacScene()（主窗口 + 菜单栏，AXKit/AXMacUI）；iOS → 上游 ContentView
├── Views/ContentView.swift       上游单体 View（仅 iOS 使用）；fork 改动仅限「钩子」
├── Upload/
│   └── TranscriptUploader.swift  iOS 的上传实现（Mac 端在 AXMacUI/Output，线协议相同）
└── Resources/
    ├── Localizable.xcstrings     App 的 String Catalog（iOS 界面），en 源 + zh-Hans
    └── Assets.xcassets

../AXKit/                         本地 SwiftPM 包，fork 专属代码都在这里
├── AXEngine   识别引擎契约（ModelProvider / TranscriptionEngine / Transcript），零依赖
├── AXWhisper  WhisperKit 实现：Large v3 Turbo（632MB）· Small；下载到 Application Support/WhisperAX/Models
│              （App 开了沙盒，实际在 ~/Library/Containers/com.argmax.whisperkit.WhisperAX/Data/Library/…）
├── AXCohere   Cohere Transcribe 2 / Nano（MLX）
├── AXGemini   Google Gemini 云端（Transcribe 1 整段 + Live 1 原生流式），用户自己的 API Key，按请求记用量
└── AXMacUI    Mac 界面（详见 AXKit/Sources/AXMacUI/CLAUDE.md）
```

## Mac 架构（AXMacUI）

```
AXMacScene ─► AppStore（App 级）─┬─► 主窗口 ─► route
                                 ├─► Settings 窗口（⌘,）+ 文件菜单（⌘N / ⌘O / ⌘R）
                                 └─► 08 菜单栏快速录音（默认 ⌥Space，可改；结果进剪贴板 + 历史）
AppStore(route) ──► 01 引导 / 02 就绪 / 03 录音 / 04 转写·整理 / 05 结果 / 07 异常
   ├─ ModelRegistry ──► [WhisperProvider, CohereProvider, GeminiProvider]（只经协议）
   ├─ LiveSession ──► AudioCapture + LiveTranscriber（引擎无关，反复识别未定稿窗口）
   ├─ RecordStore ──► Application Support/WhisperAX/Records/<uuid>/{record.json, audio.wav}
   └─ Uploader ──► 与 iOS 相同的线协议与 AppStorage 键
```

## 设计约定

- **iOS 本地化**：SwiftUI 字面量即 key，动态 key 在 catalog 里以 `extractionState: manual` 登记。
  **Mac 本地化**：在 AXMacUI 包内，文案只走 `L("English key")` → `Bundle.module`，由 `LocalizationTests` 保证 zh-Hans 全覆盖。
- **上传**：iOS 入口 `ContentView.autoUpload(_:samples:)`；Mac 入口 `AppStore.upload(_:)`（自动上传、重试、再上传一次共用）。
- 协议：文本 `{"text","source","language","duration","createdAt"}`（保留旧版 `text` 字段）；
  音频 multipart 字段 `audio_file`（16kHz/单声道/16-bit WAV）+ `source`。
  AppStorage 键 `enableTextUpload` / `textUploadURL` / `enableAudioUpload` / `audioUploadURL` 两端共享。

## 变更日志

- 2026-12-11 fork 重置到 upstream；重新实现本地化（xcstrings）与自动上传（新 Upload/ 模块）。旧实现备份于 `legacy/develop-2024`。
- 2026-12-11 Mac 端切到 AXKit/AXMacUI 新界面（设计稿 01–07 + 模型选择 + 设置）；WhisperProvider 落地。
- 2026-12-12 Mac 08 菜单栏快速录音：NSStatusItem 面板 + Carbon ⌥Space；入口改为 `AXMacScene`，AppStore 提到 App 级。
- 2026-12-13 Mac 导航：侧栏 / 结果页 / 进度页「新录音」入口 + ⌘N；设置改为标准 Settings 窗口（⌘,，五个 tab）；
  快速录音快捷键可自定义（按键录制 · 冲突提示 · 动态重注册）。
- 2026-12-13 Gemini 引擎层：AXEngine 契约扩展（Capabilities / 云端状态 / 原生流式 / UsageEvent / CloudError / SecretStore）、
  AXGemini target、AXMacUI 接入（Keychain · usage.jsonl 账本 · 实时策略分流 · Record 花费）；界面留待下一步。
- 2026-12-13 Mac 麦克风检查：设置 › 录音 选择即生效 + 实时电平 + 测试麦克风（≤ 5 s · 回放 · 当前模型识别）；
  设备表热插拔刷新；录音页换麦克风即时提示。

# WhisperAX App（fork 定制）

上游示例 App 之上，fork 只加两件事：**中英文本地化**与**转写完成自动上传**。
其余一律跟随 upstream（argmaxinc/argmax-oss-swift），同步方式：`main` ff 到 `upstream/main`，`develop` rebase 其上。

```
WhisperAX/
├── WhisperAXApp.swift            App 入口
├── Views/ContentView.swift       上游单体 View；fork 改动仅限下方「钩子」
├── Upload/
│   └── TranscriptUploader.swift  上传：Job → POST 文本(JSON) / 音频(WAV multipart)，无 UI 状态
└── Resources/
    ├── Localizable.xcstrings     String Catalog，en 源 + zh-Hans；跟随系统语言
    └── Assets.xcassets
```

## 设计约定

- **本地化靠 String Catalog，不包装 API**：SwiftUI 字面量即 key。动态 key（菜单、ModelState、DecodingTask）用
  `LocalizedStringKey(...)` 包裹，并在 catalog 里以 `extractionState: manual` 登记——编译器提取不到它们。
  新增文案后：Xcode 构建即自动同步；命令行用 `xcrun xcstringstool sync <catalog> --stringsdata <*.stringsdata>`。
- **上传只有一个入口** `ContentView.autoUpload(_:samples:)`，三个完成点调用：
  `.file`（文件转写完成）、`.recording`（录音停止后整段转写完成）、`.stream`（实时转写停止）。
- **文本来源唯一**：`fullTranscriptText`，复制按钮与上传共用，finalizeText 前后结果不变。
- 协议：文本 `{"text","source","language","duration","createdAt"}`（保留旧版 `text` 字段）；
  音频 multipart 字段 `audio_file`（16kHz/单声道/16-bit WAV）+ `source`。结果显示在设置页「自动上传」分区。

## 变更日志

- 2026-12-11 fork 重置到 upstream；重新实现本地化（xcstrings）与自动上传（新 Upload/ 模块）。旧实现备份于 `legacy/develop-2024`。

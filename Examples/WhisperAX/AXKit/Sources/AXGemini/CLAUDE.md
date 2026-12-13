# AXGemini

Google Gemini 云端识别，只依赖 Foundation / URLSession / CryptoKit，对外只暴露 `GeminiProvider`（+ `GeminiCatalog` 常量）。
一个对外模型「Google Gemini」（id `gemini-transcribe-1`）：**实时出字走 Live 1，整理全文 / 导入文件走 Transcribe 1**，不混用本机、不自动回落。

## 数据流

```
GeminiProvider ── SecretStore("gemini") ──► Key（只放请求头 x-goog-api-key）
   │ installState: 没 Key → needsSetup · GeminiStatus 记着账户问题 → unavailable · 否则 installed
   │ download = validate（GET models/gemini-transcribe-1 + -live-1，免费）
   └ load ──► GeminiEngine (actor)
        ├ transcribe ── PCM.wav ─ ≤20 MB 内联 base64 │ 否则 Files API 两步上传
        │      └ POST v1beta/interactions（>1 h background + 轮询 GET v1beta/interactions/{id}）
        │            └ GeminiParse ─► Segmenter（UTF-8 字节偏移切段）─► Transcript(+notes)
        │      429 / 5xx 最多 3 次退避；每次请求（含失败）一条 UsageEvent
        └ openStream ─► GeminiLiveSession ── LiveSocket(WebSocket) × N（到点续接）
               feed ─► PCM16 100 ms 帧 ─► realtimeInput.audio
               ◄─ interimInputTranscription(灰) / inputTranscription(黑) / usageMetadata / goAway
```

## 文件

```
AXGemini/
├── GeminiCatalog.swift   常量唯一出处：模型 id、价格（2026-12-13 价格页）、上限、语言码映射、descriptor（Capabilities）
├── GeminiProvider.swift  ModelProvider：状态流转、validate、load；GeminiStatus（按 Key 指纹记账户问题，内存）
├── GeminiEngine.swift    整段识别 + 重试 + 用量；GeminiRequest（请求体：模式 / 说话人 ≤15 分钟 / 词汇 / Live setup）
├── GeminiHTTP.swift      REST：请求、Files API、两种错误体 → CloudError（GeminiErrors）、PCM / WAV 编码
├── GeminiResponse.swift  Interaction JSON 解析（GeminiParse）+ Segmenter（词 → 段，字节偏移 → 文字）
├── GeminiLive.swift      GeminiLiveSession（续接、用量）+ LiveConnection（单连接 actor）+ RotationPolicy
└── GeminiSocket.swift    LiveSocket 协议 + URLSessionWebSocketTask 实现（关闭码 / 原因 → CloudError）
```

## API 形态（2026-12-13 读官方文档 + Studio 实测）

- 批量：`POST {base}/v1beta/interactions`，body `{"model":"gemini-transcribe-1","input":[{"type":"audio","data":<b64>|"uri":…,"mime_type":"audio/wav"}],
  "generation_config":{"transcription_config":{"language_codes":["cmn-Hans-CN"],"custom_vocabulary":[…],
  "mode":{"type":"verbatim","timestamp_granularities":["word"],"diarization_mode":"speaker"} | "smart"}}}`。
  响应 `steps[].content[].text` + `annotations[]`（`word_info`：text / speaker "spk:0" / language_code / start_offset "0.100s" /
  end_offset / start_index·end_index = UTF-8 字节偏移），`usage.total_input_tokens / total_output_tokens`，`status`。
- Files API：`POST {base}/upload/v1beta/files`（X-Goog-Upload-Protocol: resumable, Command: start）→ 头 `X-Goog-Upload-URL` →
  `upload, finalize` → `file.uri / file.name`；`DELETE v1beta/{name}`。
- Live：`wss://{host}/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent`，Key 走请求头（实测可用）；
  setup `{"setup":{"model":"models/gemini-transcribe-live-1","generationConfig":{"responseModalities":["TEXT"]},
  "inputAudioTranscription":{"languageCodes":[…]}}}` → `setupComplete`；音频 `realtimeInput.audio{data,mimeType:"audio/pcm;rate=16000"}`；
  结束 `realtimeInput.audioStreamEnd`。单连接约 10 分钟；120 s 无输入服务端以 1008 关闭。
- 错误体两种：Google RPC（`error.code` 数字 + `status` + `details[].reason`，可能包在数组里）与 Interactions（`error.code` 字符串）。
  实测：无效 Key → 400 `API_KEY_INVALID`；额度耗尽 → 402 `payment_required`（HTTP），Live 为 WebSocket 1011 + 同样的原因文字。
- 价格：Transcribe 1 输入 $1.25 / 输出 $7.50，Live 1 输入 $2.50 / 输出 $15.00（每百万 token）；估算口径 25 音频 token/秒、175 输出 token/分钟。

## 设计约定

- **续接**：不用 session resumption（转写不需要上下文）。9:00 后遇到安静的一块（RMS < 0.01）或 9:45 强制、或收到 goAway：
  先连好新连接再切换发送目标，旧连接发 audioStreamEnd 等最后定稿（≤ 6 s）再关。每个连接一条用量。
- **实时永远逐字**：智能模式的 Live 定稿是「全量替换」语义，与黑字追加不合；智能整理只用于停止后的整段识别。
- **计费判定**：HTTP 失败不计费；Live 在 setupComplete 之前失败不计费，之后按已发送音频计费。
- **账户问题**（invalidKey / region / payment / serviceDisabled / permission / missingKey）让模型变 `unavailable`，但仍保持选中；
  网络、限流、5xx 不改状态。换 Key 自然清零（按指纹）。验证查不出额度耗尽（GET 免费），首次真实请求才会暴露。
- 不在引擎里落盘：用量经 `onUsage` 交给上层（AXMacUI/Cloud/UsageLedger）。

## 待验证（2026-12-13 账户预付额度耗尽，所有识别请求 402 / 1011，成功路径未能实测）

- 成功响应的真实结构（目前按官方示例写 fixture）：`start_index/end_index` 是否真的出现；`usage` 字段名。
- Live `interimInputTranscription` 是「整句替换」还是增量片段（目前按整体替换）；`usageMetadata` 是每轮还是累计（目前按条累加，若为累计会高估）。
- 实际 token 与估算口径的偏差；background 轮询路径（> 1 h）。
- 充值后在 Studio 上跑：`TEST_RUNNER_AX_GEMINI_KEY_FILE=$HOME/.config/wax/gemini.key xcodebuild … -only-testing:AXGeminiTests/IntegrationTests`
  （3 次请求，≈ 29 s 音频，≈ $0.002）。

## 已实测（2026-12-13，Studio，验证实例 verify-gem）

- ad-hoc 签名 + 沙盒下 Keychain 存读 Key 正常；`-AXGeminiKeyImport` 导入后文件已删。
- 文件转写 zh.wav → 402 → 进度页错误卡片，usage.jsonl 一条 failed / billed=false / PAYMENT_REQUIRED。
- `-AXAutoLive jfk.wav` → Live setup 被 1011 关闭 → `liveError = paymentRequired`（录音继续）→ 停止后整理 402；
  两条用量都记到同一 recordID。整个任务真实识别请求 9 次，全部 402 / 1011 未计费（另有若干免费的 GET models）。
- UI 层（2026-12-13）：设置 › 云端「试一下识别」中文 15 s 段真实请求 1 次 → 402，卡片显示「预付额度已用完 · 未计费」+ 充值链接，
  usage.jsonl 一条 failed / billed=false。成功路径用 AXKit/Tools/gemini_mock.py 本地 mock 走通（批量 interactions + WebSocket Live；mock 也实现了 Files API 两步，但 App 只在 > 20 MB 时走它，本次未触发）。

## 测试（Tests/AXGeminiTests）

- ParseTests：解析、中文字节偏移切段、偏移错位不崩、无偏移按文字定位、智能整理估时、语言码。
- ErrorTests：真实错误体映射、WebSocket 关闭原因、URLError、价格与 UsageEvent.make。
- EngineTests：状态流转、请求体（内联 WAV / 语言 / 词汇 / 词级 / 说话人）、>15 分钟跳过说话人、429→503→成功三条用量、402 不重试并标 unavailable、自定义中转。
- LiveTests（假 WebSocket）：出字 + 用量、安静处续接不丢帧、硬上限续接、setup 被关闭 → 抛错 + 未计费用量。
- IntegrationTests：真实 API，缺 Key 或 402 跳过。

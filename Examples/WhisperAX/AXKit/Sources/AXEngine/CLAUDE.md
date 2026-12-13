# AXEngine

识别引擎的公共契约，零依赖。UI 只认这里的类型，不 import 任何具体引擎。

```
AXEngine/
├── Engine.swift     Transcript / TranscriptSegment(+speaker) / TranscriptNote / TranscribeOptions
│                    （语言 · 时间戳 · 逐字/智能 · 说话人 · 词汇 · 用量归属）· TranscriptionEngine · ModelProvider · EngineError
├── Model.swift      ModelDescriptor（runtime coreML/mlx/cloud）· Capabilities（能力标签唯一来源，+ Roles：云端实时 / 整段
│                    两个 API 模型的 id · 显示名 · 实时单连接时长）· InstallState
├── Streaming.swift  原生流式：StreamingTranscriptionEngine → TranscriptionStream（feed / events / finish）· StreamEvent
├── Cloud.swift      SecretStore（Key 存取协议 + 内存实现）· CloudError（可行动的失败原因）· TokenRate / Pricing
└── Usage.swift      UsageSource / UsageContext / UsageEvent（每次请求一条）/ UsageHandler
```

## 状态流转

```
本地：notInstalled ─download─► downloading ─► installed │ failed(message)
云端：needsSetup(没 Key) ─填 Key + download(=验证)─► verifying ─► installed │ unavailable(CloudError)
      installed ─真实请求遇到账户问题─► unavailable ─重新验证通过─► installed
```
`keepsSelection`（installed / verifying / unavailable）：选中的云端模型出问题时**保持选中**，由错误卡片让用户决定，绝不自动换本地。

## 约定

- 能力差异全部写进 `Capabilities`，UI 不写「if 某引擎」：时间戳粒度、实时是否带时间戳、说话人上限、
  实时方式（windowed / native）、离线、上传、需要的 Key 账户、价格、云端角色（roles：用量明细的模型显示名、录音页「每 N 分钟续接」）。
- 计费引擎每次请求（成功、失败、重试）产出一条 `UsageEvent`；没有服务端用量就按 25 token/秒、175 输出 token/分钟估算并标 `estimated`。
- `CloudError.errorDescription` 是英文契约文案；界面文案由 UI 按 case 本地化（AXMacUI/Cloud/CloudText.swift）。

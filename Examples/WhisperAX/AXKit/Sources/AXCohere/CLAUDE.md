# AXCohere

Cohere Transcribe 2 / Nano 的 MLX（mlx-swift 0.33.0）实现，对外只暴露 `CohereProvider`。
参考实现是 mlx-audio `stt/models/cohere_asr_v2`（0.6.10），权重来自 mlx-community 的 8-bit 转换。

## 数据流

```
[Float] 16 kHz
  └─ Chunker            ≤35 s 一块，在尾部 5 s 内最安静的 100 ms 处切
      └─ MelFrontend    dither → 预加重 → STFT(512/160, Hann400) → Slaney Mel128 → log → 逐通道归一化
          └─ Encoder    Subsampler(8×) → Conformer×N(½FFN, MHSA+RoPE+QKnorm, Conv, ½FFN) → RMSNorm
              └─ Decoder.session   proj(记忆) → 各层交叉 K/V 一次算好
                  ├─ feed(▁ ctx sot pnc verbatim) → logits → 语言槽（指定 or 14 选 1）
                  └─ 贪心：feed(上一 token) → argmax，直到 <|endoftext|>
                      └─ CohereTokenizer.decode → 文本 → TranscriptSegment（块起止时间）
```

## 文件

```
AXCohere/
├── CohereProvider.swift   ModelProvider：列表 / 安装状态 / 下载 / 删除 / 加载
├── CohereEngine.swift     TranscriptionEngine（actor）：切块循环、分段拼接、进度回调
├── Audio/
│   ├── Chunker.swift      长音频切块（纯函数）
│   └── MelFrontend.swift  log-Mel 前端（与 Python 逐位对齐，含 dither）
├── Model/
│   ├── CohereConfig.swift config.json 最小映射
│   ├── Layers.swift       FeedForward / Attention(queries·keysValues·attend) / KVCache
│   ├── Encoder.swift      Subsampler + ConformerLayer + ConformerEncoder
│   ├── Decoder.swift      DecoderLayer + TransformerDecoder + DecoderSession
│   ├── CohereModel.swift  加载权重（量化 + update）、一块音频 → 文本
│   └── Tokenizer.swift    tokenizer.json 的极简解码器（跳过 special、▁、字节回退）
└── Store/
    ├── ModelCatalog.swift 模型 → HF repo@commit、文件与字节数、本地目录
    └── Downloader.swift   URLSession 下载到 <id>.partial/，整体改名；DownloadBoard 记状态
```

## 设计约定

- 批大小恒为 1：有效长度是 `Int`，掩码 = `arange(T) < length`，没有 batch 维的分支。
- 语言槽是第一步受约束解码：自动检测 = 14 个语言 token 取 argmax，之后永远带确定语言解码。
  （参考实现用 `<|unklang|>` 且不报告语言；两者在测试集上文本一致。）
- 权重键 = mlx-community safetensors 去掉 `model.` 前缀；`word_*` 对齐头暂不加载。
- 安装 = `Models/<id>/` 下文件齐全；下载永远先写 `.partial/`，不会出现半装状态。
- 模型目录：`<root>/<id>/`，root 默认 `~/Library/Application Support/WhisperAX/Models`，`CohereProvider(root:)` 可换。

## 已知缺口

- 分段时间戳是块级（≤35 s），未接入词级 CTC/边界对齐头（参考 `alignment.py`）。
- 只有 verbatim 模式；clean 模式只需把前缀里的 `<|verbatim|>` 换成 `<|clean|>`。

## 测试（Tests/AXCohereTests）

- 无权重：Frontend（对照 Python 数值）、Tokenizer（mini_tokenizer.json）、Chunking、Download 拒绝未知 id。
- 有权重才跑：IntegrationTests（Nano、2B 各自与 Python 同权重输出逐字对照）；
  权重目录 `CohereProvider.sandboxRoot`：`AX_COHERE_ROOT` ▸ App 沙盒里已装好的 Models（测试进程不在沙盒里，默认目录通常是空的）；
  AXCohereTests 与 AXMacUITests/CohereLiveIntegrationTests 共用。
- 手动：`TEST_RUNNER_AX_COHERE_DOWNLOAD=<id>` 跑 DownloadTests 走真实下载。

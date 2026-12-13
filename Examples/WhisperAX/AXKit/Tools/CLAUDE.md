# AXKit/Tools — 仅开发用的小工具（不进任何 target，不打进 App）

```
Tools/
└── gemini_mock.py   假 Gemini 服务（Python 标准库）：GET models · POST v1beta/interactions（词级 annotations + usage）·
                     Files API 两步 · WebSocket Live（setupComplete / interim / input transcription / usageMetadata / turnComplete）
```

- 用法：`python3 gemini_mock.py --port 18731`，App 设置 › 云端 › 自定义中转 填 `http://127.0.0.1:18731`，Key 填任意假值。
- 行为开关：`GET /__mock?mode=ok|402|400|429|region|500&delay=秒`（错误体照抄真实形态，429 的 retryDelay 为 3 s 以便快速验证）；
  `GET /__mock/log` 看请求记录。识别文字按音频时长匹配内置示例原文（say 生成的四段 + zh / jfk 测试音频）。
- 只覆盖成功 / 错误路径的「形态」，不代表真实 token 数与延迟；真实结构待充值后用 AXGeminiTests/IntegrationTests 核对。

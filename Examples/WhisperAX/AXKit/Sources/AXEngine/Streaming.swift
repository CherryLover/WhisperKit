import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ 原生流式：引擎自己会「边听边出字」（例如云端 Live 会话）              │
// │                                                                  │
// │   openStream(options) ─► TranscriptionStream                     │
// │      feed(16k Float) ──►  ──► events: partial / final / session / failed │
// │      finish()  ─► 送完剩余音频、等最后的定稿、关闭                  │
// │                                                                  │
// │ 语义（与 LiveTranscriber 的黑字 / 灰字对齐）：                       │
// │   partial(text) 整体替换灰字；final(text) 追加一段黑字并清空灰字。    │
// │ failed 之后不再有事件；录音不受影响，停止后照常整理全文。             │
// └──────────────────────────────────────────────────────────────────┘

public enum StreamEvent: Equatable, Sendable {
    /// 正在识别、还会变的文字（整体替换）。
    case partial(String)
    /// 定稿的一段文字（追加）。
    case final(String)
    /// 第 index 段连接开始（0 起；> 0 表示到点自动续接）。
    case session(index: Int)
    /// 流中断。
    case failed(CloudError)
}

public protocol TranscriptionStream: AnyObject, Sendable {
    var events: AsyncStream<StreamEvent> { get }
    /// 追加 16kHz 单声道采样；可在任意线程调用，按调用顺序发送。
    func feed(_ samples: [Float])
    /// 音频结束：等最后的定稿（有上限）后关闭；之后 events 结束。
    func finish() async
}

/// 支持原生流式的引擎。上层发现引擎实现了它，就不再走窗口重识别。
public protocol StreamingTranscriptionEngine: TranscriptionEngine {
    func openStream(options: TranscribeOptions) async throws -> any TranscriptionStream
}

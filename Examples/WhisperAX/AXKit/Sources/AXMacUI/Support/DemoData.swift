import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ DemoData：演示态的样例内容（取自设计稿），只被 Demo 使用。             │
// └──────────────────────────────────────────────────────────────────┘

@MainActor
enum DemoData {
    static let meeting: [TranscriptSegment] = [
        .init(start: 0, end: 7, text: "好，我们开始吧。今天主要过一下新版本的上线计划。"),
        .init(start: 7, end: 24, text: "客户端这边下周三提测，服务端接口已经全部联调完了，剩下的风险主要在 iPad 的横屏适配。"),
        .init(start: 24, end: 41, text: "设计稿这周五之前能补齐，灰度先开百分之十。"),
        .init(start: 41, end: 58, text: "上线时间先定在月底，如果提测顺利的话可以提前两三天。"),
        .init(start: 58, end: 72, text: "大家有问题的话会后在群里同步，今天就先到这里。"),
    ]

    static let podcast: [TranscriptSegment] = [
        .init(start: 0, end: 21, text: "欢迎收听本期节目，今天我们聊一聊在本地设备上跑语音识别这件事。"),
        .init(start: 21, end: 65, text: "过去两年，端侧模型的体积越来越小，质量却在追上云端，手机上也能跑得动了。"),
        .init(start: 65, end: 108, text: "真正的难点其实不在模型，而在怎么把它做成一个顺手的工具。"),
        .init(start: 108, end: 140, text: "比如录音的时候能不能马上看到字，转完之后能不能方便地改错字、导出字幕……"),
    ]

    /// 侧边栏样例：今天 2 条、昨天 2 条（其中一条上传失败）、本周 2 条。新的在前。
    static func records(now: Date) -> [Record] {
        let day = 86_400.0
        let ok = UploadReport(channels: [.init(kind: .text, ok: true, detail: "HTTP 200")])
        let failed = UploadReport(channels: [.init(kind: .text, ok: false, detail: "连接超时")])
        func make(_ title: String, _ ago: Double, _ duration: Double, _ source: Record.Source,
                  _ segments: [TranscriptSegment], _ upload: UploadReport?) -> Record {
            Record(title: title, createdAt: now.addingTimeInterval(-ago), duration: duration, source: source,
                   language: "zh", modelName: "Whisper Large v3 Turbo", segments: segments, upload: upload)
        }
        return [
            make("新版本上线计划", 60, 72, .recording, meeting, ok),
            make("用户访谈 · 第 3 位", 3 * 3600, 1925, .recording, meeting, ok),
            make("周会纪要", day, 1120, .recording, meeting, ok),
            make("播客片段.mp3", day + 3600, 372, .file, podcast, failed),
            make("读书笔记口述", 3 * day, 185, .recording, meeting, nil),
            make("客户电话回顾", 3 * day + 600, 588, .recording, meeting, nil),
        ]
    }

    static func liveSession() -> LiveSession {
        let session = LiveSession(options: TranscribeOptions())
        let t = session.transcriber
        t.append([Float](repeating: 0, count: 42 * axSampleRate))
        t.confirmed = [
            .init(start: 0, end: 6, text: "好，我们开始吧。今天主要过一下新版本的上线计划。"),
            .init(start: 6, end: 20, text: "客户端这边下周三提测，服务端接口已经全部联调完了，剩下的风险主要在 iPad 的横屏适配，设计稿这周五之前能补齐。"),
            .init(start: 20, end: 26, text: "上线时间先定在月底，如果提测顺利的话可以"),
        ]
        t.hypothesis = "提前两三天，灰度先开百分之"
        t.language = "zh"
        t.engine = DemoEngine()
        let heights: [Float] = [8,14,22,12,30,26,10,18,34,40,28,16,12,24,36,30,18,10,14,26,38,32,20,12,8,16,28,36,
                                24,14,10,22,30,40,34,22,12,18,26,16,10,8,14,24,32,28,20,12,18,30,38,26,16,10,22,28,18,12]
        session.demo(levels: heights.map { ($0 - 4) / 36 })
        return session
    }

    static let quickText = "收到，周三提测没问题，横屏适配的设计稿我周五前发你，灰度先按百分之十开"

    /// 菜单栏快速录音：9 秒、末尾一句还在识别。
    static func quickSession() -> LiveSession {
        let session = LiveSession(options: TranscribeOptions())
        session.copyWhenDone = true
        let t = session.transcriber
        t.append([Float](repeating: 0, count: 9 * axSampleRate))
        t.confirmed = [.init(start: 0, end: 7, text: "收到，周三提测没问题，横屏适配的设计稿我周五前发你，")]
        t.hypothesis = "灰度先按百分之十开"
        t.engine = DemoEngine()
        return session
    }

    static func work(finalize: Bool, itemID: UUID? = nil) -> WorkState {
        let work = WorkState(kind: finalize ? .finalize : .file(name: "播客片段.mp3"), duration: 372, itemID: itemID)
        work.fraction = 0.47
        work.segments = podcast
        return work
    }
}

/// 演示用的空引擎：只为让界面显示「实时转写中」。
final class DemoEngine: TranscriptionEngine, @unchecked Sendable {
    let descriptor = ModelDescriptor(id: "demo", displayName: "Demo", runtime: .coreML, summary: "",
                                     approxBytes: nil, badge: nil, languages: nil)

    func transcribe(_ samples: [Float], options: TranscribeOptions, progress: (@Sendable (Double) -> Void)?,
                    onSegment: (@Sendable (TranscriptSegment) -> Void)?) async throws -> Transcript {
        Transcript(segments: [], language: nil)
    }

    func unload() async {}
}

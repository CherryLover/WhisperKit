import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ MicTest：设置页「测试麦克风」的流程（纯值类型，无 I/O，可单测）        │
// │                                                                  │
// │   idle ─begin─► recording ─end / 满 5 s─► transcribing           │
// │    ▲                │                         ├─► heard(文字)      │
// │    └───(没录到)──────┘                         ├─► failed(原因)     │
// │                                              └─► needsModel       │
// │                                                                  │
// │ 录到的采样在 heard / failed / needsModel 下都留着，供回放。            │
// │ 非法转移一律忽略：重复点、晚到的识别结果都不会把状态弄乱。             │
// └──────────────────────────────────────────────────────────────────┘

struct MicTest: Equatable {
    enum Phase: Equatable {
        case idle, recording, transcribing, needsModel
        case heard(String)
        case failed(String)
    }

    static let limit = 5 * axSampleRate
    static let barCount = 36

    private(set) var phase = Phase.idle
    private(set) var samples: [Float] = []
    private(set) var levels: [Float] = []

    var isRecording: Bool { phase == .recording }
    var isBusy: Bool { phase == .recording || phase == .transcribing }
    /// 有一段录好的声音可以回放。
    var canPlay: Bool { !isRecording && !samples.isEmpty }
    var seconds: Double { Double(samples.count) / Double(axSampleRate) }

    /// 开始一次新的测试录音（识别中不接受）。
    mutating func begin() {
        guard phase != .transcribing else { return }
        self = MicTest()
        phase = .recording
    }

    /// 收一块采样；返回 true = 已满 5 秒，该结束了。
    mutating func append(_ chunk: [Float], level: Float) -> Bool {
        guard isRecording else { return false }
        samples += chunk.prefix(Self.limit - samples.count)
        levels = AudioLevel.push(levels, level, cap: Self.barCount)
        return samples.count >= Self.limit
    }

    /// 结束录音；返回 true = 该去识别了（什么也没录到就回 idle）。
    mutating func end() -> Bool {
        guard isRecording else { return false }
        phase = samples.isEmpty ? .idle : .transcribing
        return phase == .transcribing
    }

    /// 识别方说没有可用模型。
    mutating func noModel() {
        guard phase == .transcribing else { return }
        phase = .needsModel
    }

    mutating func resolve(_ text: String) {
        guard phase == .transcribing else { return }
        phase = .heard(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    mutating func fail(_ message: String) {
        guard phase == .transcribing else { return }
        phase = .failed(message)
    }

    /// 用同一段录音再识别一次（换了模型之后）。
    mutating func retry() {
        guard !isBusy, !samples.isEmpty else { return }
        phase = .transcribing
    }

    /// 放弃（离开页面 / 开始正式录音）：录到一半的直接丢掉。
    mutating func cancel() {
        guard isBusy else { return }
        self = MicTest()
    }
}

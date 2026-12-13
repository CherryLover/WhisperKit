import AppKit
import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ CloudTrial：设置 › 云端「试一下识别」（设计稿 CloudTryStates）         │
// │                                                                  │
// │   内置示例（Resources/Samples/*.m4a）或自己的文件                    │
// │     └─► AudioDecoder ─► 云端模型 transcribe（来源 = test）           │
// │           ├─ 成功 ─► 文字 · 耗时 · 本次费用（取自账本里这次的用量）   │
// │           └─ 失败 ─► CloudError（卡片给下一步建议）                  │
// │                                                                  │
// │ 不管当前选中的是哪个模型，试的永远是云端模型；不改选中、不进历史。       │
// │ 每次试识别一个独立的「记录 id」，用量页靠 UsageLabels 显示「示例：xxx」。 │
// └──────────────────────────────────────────────────────────────────┘

/// 一段内置示例语音（macOS `say` 生成，16 kHz 单声道 AAC）。
struct TrialSample: Identifiable, Hashable {
    let id: String
    let titleKey: String
    let seconds: Double

    var title: String { L(titleKey) }

    var url: URL? {
        Bundle.module.url(forResource: id, withExtension: "m4a")
            ?? Bundle.module.url(forResource: id, withExtension: "m4a", subdirectory: "Samples")
    }

    static let all = [
        TrialSample(id: "try-zh", titleKey: "Chinese · news", seconds: 16.6),
        TrialSample(id: "try-en", titleKey: "English · product intro", seconds: 13.6),
        TrialSample(id: "try-mix", titleKey: "Mixed Chinese & English · work chat", seconds: 31.2),
        TrialSample(id: "try-meeting", titleKey: "Meeting clip · 3 people", seconds: 57.2),
    ]
}

/// 试识别的状态（纯值）。
struct CloudTrial: Equatable {
    enum Phase: Equatable { case idle, running, done, failed }

    var phase = Phase.idle
    /// 正在 / 刚刚试的是哪段：示例 id，自己的文件为 nil。
    var sampleID: String?
    var name = ""
    var seconds = 0.0
    var text = ""
    var latency = 0.0
    var cost = 0.0
    var model = ""
    var error: CloudError?
    var message = ""
}

// ─── 用量标签 ──────────────────────────────────────────────────────

/// 没有对应记录的用量（试识别）在用量页显示的名字；存 UserDefaults，体积很小。
enum UsageLabels {
    static func set(_ id: UUID, _ label: String) {
        var all = UserDefaults.standard.dictionary(forKey: Prefs.usageLabels) as? [String: String] ?? [:]
        all[id.uuidString] = label
        UserDefaults.standard.set(all, forKey: Prefs.usageLabels)
    }

    static func label(_ id: UUID) -> String? {
        (UserDefaults.standard.dictionary(forKey: Prefs.usageLabels) as? [String: String])?[id.uuidString]
    }
}

// ─── 流程 ──────────────────────────────────────────────────────────

extension AppStore {
    /// 试识别用的云端模型（目前只有一个）。
    var trialModel: ModelDescriptor? { registry.models.first(where: \.isCloud) }

    /// 有 Key 才能试（已连接，或连上了但账户有问题——试一下正好看到原因）。
    var canTry: Bool {
        guard let model = trialModel else { return false }
        return switch registry.state(model.id) {
        case .installed, .unavailable: true
        default: false
        }
    }

    func runTrial(_ sample: TrialSample) {
        guard let url = sample.url else { return }
        startTrial(name: sample.title, sampleID: sample.id, url: url, seconds: sample.seconds)
    }

    /// 「用我自己的文件试一下…」
    func tryOwnFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = AudioDecoder.acceptedTypes
        guard panel.runModal() == .OK, let url = panel.url else { return }
        startTrial(name: url.lastPathComponent, sampleID: nil, url: url, seconds: 0)
    }

    func cancelTrial() {
        trialTask?.cancel()
        trial = CloudTrial()
    }

    private func startTrial(name: String, sampleID: String?, url: URL, seconds: Double) {
        guard let model = trialModel, canTry else { return }
        trialTask?.cancel()
        trial = CloudTrial(phase: .running, sampleID: sampleID, name: name, seconds: seconds)
        let record = UUID()
        UsageLabels.set(record, L("Sample: %@", name))
        trialTask = Task {
            do {
                let samples = try await AudioDecoder.decode(url)
                trial.seconds = Double(samples.count) / Double(axSampleRate)
                let engine = try await registry.load(model.id)
                let started = Date()
                let transcript = try await engine.transcribe(samples, options: transcribeOptions(.test, record: record),
                                                             progress: nil, onSegment: nil)
                guard !Task.isCancelled else { return }
                let latency = Date().timeIntervalSince(started)
                trial.text = transcript.segments.joinedText
                trial.latency = latency
                trial.cost = await settledCost(record)
                trial.model = model.capabilities.roles?.batchName ?? model.displayName
                trial.phase = .done
            } catch {
                guard !Task.isCancelled else { return }
                trial.error = error as? CloudError
                trial.message = ModelRegistry.describe(error)
                trial.phase = .failed
                if error is CloudError { await registry.refresh() }
            }
        }
    }

    /// 用量经 UsageFeed 异步入账：稍等这次的那条落地再取费用（最多 1 s）。
    private func settledCost(_ record: UUID) async -> Double {
        for _ in 0..<20 where !ledger.events.contains(where: { $0.recordID == record }) {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return ledger.cost(for: record)
    }
}

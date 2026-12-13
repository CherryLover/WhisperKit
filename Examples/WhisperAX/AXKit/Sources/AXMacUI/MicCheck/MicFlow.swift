import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ MicFlow：AppStore 里与「选哪个麦克风」相关的动作                      │
// │                                                                  │
// │   watchInputs ─► inputs（CoreAudio 插拔即刷新）─► 监听设备被拔 → 回默认 │
// │   monitorMic(on) ─► mic: MicMonitor? （设置页可见且没在录音才开）      │
// │   chooseMic(uid) ─► 录音中 → LiveSession 换；否则 → 监听换；成功才保存  │
// └──────────────────────────────────────────────────────────────────┘

extension AppStore {
    /// 偏好里的麦克风（找不到就是系统默认）。
    var preferredMic: InputDevice? {
        AudioDevices.resolve(UserDefaults.standard.string(forKey: Prefs.micDevice) ?? "")
    }

    func watchInputs() {
        inputs = AudioDevices.inputs()
        AudioDevices.observe { [weak self] in Task { @MainActor in self?.refreshInputs() } }
    }

    /// 设备表变了：刷新；正在监听的设备被拔掉就换到偏好 / 默认设备继续。
    func refreshInputs() {
        inputs = AudioDevices.inputs()
        NSLog("[AXMic] inputs %@", inputs.map(\.name).joined(separator: ", "))
        guard let mic, let current = mic.device, !inputs.contains(current) else { return }
        mic.switchTo(preferredMic)
    }

    /// 设置 › 录音 可见且没在录音时开监听；否则立即释放麦克风。
    func monitorMic(_ on: Bool) {
        guard on, live == nil, Demo.state == nil else {
            mic?.stop()
            mic = nil
            return
        }
        guard mic == nil else { return }
        let monitor = MicMonitor(source: makeSource(), transcribe: { [weak self] in try await self?.transcribeTest($0) })
        mic = monitor
        Task { await monitor.start(device: preferredMic) }
    }

    /// 设置页选了一个设备（"" = 系统默认）：立即生效；换不过去就不保存，选择器自动退回。
    func chooseMic(_ uid: String) {
        let device = AudioDevices.resolve(uid)
        let ok = if let live, let device { live.switchDevice(device) } else { mic?.switchTo(device) ?? true }
        guard ok else { return }
        UserDefaults.standard.set(uid, forKey: Prefs.micDevice)
    }

    /// 测试麦克风用的本机模型：用户在测试结果里选过的 ▸ 当前模型（若是本机）▸ 第一个已安装的本机模型。
    /// 永远不用云端：测试录音不上传、不计费。
    var micTestModel: ModelDescriptor? {
        let local = registry.installed.filter { !$0.isCloud }
        let chosen = UserDefaults.standard.string(forKey: Prefs.micTestModel)
        return local.first { $0.id == chosen } ?? local.first { $0.id == registry.selected?.id } ?? local.first
    }

    /// 「换个本机模型再识别」：记住选择，用刚录的那段再识别一次。
    func retestMic(with id: String) {
        UserDefaults.standard.set(id, forKey: Prefs.micTestModel)
        mic?.retranscribe()
    }

    /// 测试录音的识别：只走本机模型；nil = 一个本机模型都没有。
    private func transcribeTest(_ samples: [Float]) async throws -> MicHeard? {
        guard let model = micTestModel else { return nil }
        let engine = try await registry.load(model.id)
        let started = Date()
        let transcript = try await engine.transcribe(samples, options: TranscribeOptions(language: Prefs.languageCode),
                                                     progress: nil, onSegment: nil)
        return MicHeard(text: transcript.segments.joinedText, model: model.displayName,
                        seconds: Date().timeIntervalSince(started))
    }
}

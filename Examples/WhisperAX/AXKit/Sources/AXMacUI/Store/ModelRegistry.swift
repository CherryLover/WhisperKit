import AXCohere
import AXEngine
import AXGemini
import AXWhisper
import Foundation
import Observation

// ┌──────────────────────────────────────────────────────────────────┐
// │ ModelRegistry：把所有 ModelProvider 拍平成一张模型表                 │
// │                                                                  │
// │   [WhisperProvider, CohereProvider] ──► models / states           │
// │          ▲ download / cancel / delete                            │
// │          └ engine() ──► 按 (模型, 算力) 缓存的「加载 + 预热」任务    │
// │   use / prepare ──► 选中即在后台加载，录音开始时不必再等              │
// │                                                                  │
// │ 只认 AXEngine 协议；具体引擎的失败（包括 notImplemented）一律变成    │
// │ InstallState.failed，由卡片就地显示。                               │
// └──────────────────────────────────────────────────────────────────┘

@MainActor @Observable
final class ModelRegistry {
    private(set) var states: [String: InstallState] = [:]
    private(set) var selectedID: String?
    private(set) var isLoadingEngine = false

    @ObservationIgnored private let providers: [any ModelProvider]
    @ObservationIgnored private var downloads: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var loaded: (key: String, task: Task<any TranscriptionEngine, Error>)?
    /// 旁路引擎：不是当前模型、却要临时用一下（试一下识别 = 云端、测试麦克风 = 本机），只缓存一个。
    @ObservationIgnored private var side: (id: String, engine: any TranscriptionEngine)?

    init(providers: [any ModelProvider] = ModelRegistry.defaultProviders) {
        self.providers = providers
        selectedID = UserDefaults.standard.string(forKey: Prefs.selectedModel)
    }

    nonisolated static var defaultProviders: [any ModelProvider] {
        [WhisperProvider(tuning: Prefs.whisperTuning), CohereProvider(),
         GeminiProvider(keys: KeychainStore.shared, endpoint: Prefs.cloudBase, onUsage: UsageFeed.report)]
    }

    // ─── 查询 ──────────────────────────────────────────────────────

    var models: [ModelDescriptor] { providers.flatMap(\.models) }

    func state(_ id: String) -> InstallState { states[id] ?? .notInstalled }

    var installed: [ModelDescriptor] { models.filter { state($0.id) == .installed } }

    /// 当前模型：选中且可用；云端暂时不可用（Key / 额度问题）时仍保持选中，由错误卡片交给用户决定，不自动换。
    var selected: ModelDescriptor? { models.first { $0.id == selectedID && state($0.id).keepsSelection } }

    var hasAnyInstalled: Bool { !installed.isEmpty }

    var usedBytes: Int64 { installed.compactMap(\.approxBytes).reduce(0, +) }

    // ─── 动作 ──────────────────────────────────────────────────────

    func refresh() async {
        for model in models where downloads[model.id] == nil {
            states[model.id] = await provider(model.id)?.installState(of: model.id) ?? .notInstalled
        }
        if selected == nil, let first = installed.first { select(first.id) }
    }

    /// 只能选中已安装的模型；其它情况忽略，当前选择保持不变。
    func select(_ id: String) {
        guard state(id).keepsSelection else { return }
        selectedID = id
        UserDefaults.standard.set(id, forKey: Prefs.selectedModel)
    }

    /// 用户选用一个模型：选中并在后台预加载（含预热）。
    func use(_ id: String) {
        select(id)
        prepare()
    }

    /// 后台把当前模型加载好；失败不在这里报，真正用到时 engine() 会再抛。
    func prepare() {
        guard selected != nil else { return }
        Task { _ = try? await engine() }
    }

    func download(_ id: String) {
        guard let provider = provider(id), downloads[id] == nil else { return }
        states[id] = models.first { $0.id == id }?.isCloud == true ? .verifying : .downloading(fraction: 0)
        downloads[id] = Task { [weak self] in
            do {
                try await provider.download(id) { p in
                    Task { @MainActor in self?.progress(id, p) }
                }
                self?.finish(id, .installed)
            } catch {
                self?.finish(id, Task.isCancelled ? .notInstalled : Self.failure(error))
            }
        }
    }

    func cancel(_ id: String) {
        downloads[id]?.cancel()
        finish(id, .notInstalled)
    }

    func delete(_ id: String) async {
        guard let provider = provider(id) else { return }
        if loaded?.key.hasPrefix(id + "|") == true { await unload() }
        try? await provider.delete(id)
        states[id] = await provider.installState(of: id)
        // 删掉的正是当前模型：自动换到另一个已安装的，侧栏不会显示「没有模型」
        if selected == nil, let first = installed.first { select(first.id) }
    }

    /// 丢掉某个模型已加载的引擎（例如换了 API Key），下次 engine() 重新加载。
    func forget(_ id: String) async {
        if loaded?.key.hasPrefix(id + "|") == true { await unload() }
        if side?.id == id { await dropSide() }
    }

    /// 取某个模型的引擎而不改变选中：是当前模型就走 engine()，否则用旁路缓存（只留一个）。
    func load(_ id: String) async throws -> any TranscriptionEngine {
        if id == selected?.id { return try await engine() }
        if let side, side.id == id { return side.engine }
        guard let provider = provider(id) else { throw EngineError.unknownModel(id) }
        let engine = try await provider.load(id)
        await dropSide()
        side = (id, engine)
        return engine
    }

    private func dropSide() async {
        let previous = side
        side = nil
        await previous?.engine.unload()
    }

    /// 取当前模型的推理引擎；同一 (模型, 算力) 只加载一次。
    func engine() async throws -> any TranscriptionEngine {
        guard let model = selected, let provider = provider(model.id) else { throw EngineError.notInstalled(selectedID ?? "") }
        let key = "\(model.id)|\(Prefs.whisperTuning().compute.rawValue)"
        if loaded?.key != key {
            await unload()
            loaded = (key, Task { await Self.warmUp(try await provider.load(model.id)) })
        }
        isLoadingEngine = true
        defer { isLoadingEngine = false }
        do {
            return try await loaded!.task.value
        } catch {
            loaded = nil
            throw error
        }
    }

    // ─── 内部 ──────────────────────────────────────────────────────

    private func provider(_ id: String) -> (any ModelProvider)? {
        providers.first { p in p.models.contains { $0.id == id } }
    }

    private func progress(_ id: String, _ fraction: Double) {
        guard case .downloading = states[id] else { return }
        states[id] = .downloading(fraction: fraction)
    }

    private func finish(_ id: String, _ state: InstallState) {
        guard downloads.removeValue(forKey: id) != nil else { return }
        states[id] = state
        if state == .installed, selected == nil { select(id) }
    }

    /// 引擎错误描述是英文契约文案；「尚未实现」与云端错误翻成用户能懂的话，其它原样显示。
    nonisolated static func describe(_ error: Error) -> String {
        if case EngineError.notImplemented = error { return L("This model isn't available yet — coming soon") }
        if let cloud = error as? CloudError { return cloud.userMessage }
        return error.localizedDescription
    }

    /// 下载 / 验证失败后的状态：云端错误带原因（卡片按原因给下一步），其它是一句话。
    nonisolated static func failure(_ error: Error) -> InstallState {
        (error as? CloudError).map(InstallState.unavailable) ?? .failed(message: describe(error))
    }

    /// 首轮识别有一次性开销（Cohere / MLX 图编译与内核预热 ≈ 3 s）：加载完先用 1 s 静音跑一遍。
    /// 对所有引擎一视同仁；预热失败不影响加载结果。
    private nonisolated static func warmUp(_ engine: any TranscriptionEngine) async -> any TranscriptionEngine {
        guard engine.descriptor.capabilities.pricing == nil else { return engine }   // 计费引擎不预热（会花钱）
        let started = Date()
        _ = try? await engine.transcribe([Float](repeating: 0, count: axSampleRate), options: TranscribeOptions(),
                                         progress: nil, onSegment: nil)
        NSLog("[AX] warm-up %@ %.2fs", engine.descriptor.id, Date().timeIntervalSince(started))
        return engine
    }

    private func unload() async {
        let previous = loaded
        loaded = nil
        await (try? previous?.task.value)?.unload()
    }

    /// 演示态：直接写入状态，不触碰磁盘。
    func demo(states: [String: InstallState], selected: String?) {
        self.states = states
        selectedID = selected
    }
}

import AXEngine
import Foundation
import Observation

// ┌──────────────────────────────────────────────────────────────────┐
// │ AppStore：Mac 界面的唯一状态源                                      │
// │                                                                  │
// │   route ──► 主区域显示什么                                          │
// │     .home ──(没有模型)──► 首次引导                                  │
// │     .recording ──stop──► .working(整理全文) ──► .record(id)         │
// │     .home ──openFiles──► queue ──► .working(文件) ──► 下一个 / .record │
// │     .micDenied                                                    │
// │                                                                  │
// │ 本文件：状态 + 历史记录操作。录音 / 转写流程见 AppStore+Flows。       │
// └──────────────────────────────────────────────────────────────────┘

@MainActor @Observable
final class AppStore {
    enum Route: Equatable {
        case home, recording, working, micDenied
        case record(UUID)
    }

    enum Sheet: String, Identifiable {
        case models
        var id: String { rawValue }
    }

    var route: Route = .home
    var sheet: Sheet?
    var query = ""
    private(set) var records: [Record] = []
    /// 正在录音的会话（route == .recording 时非空）。
    var live: LiveSession?
    /// 正在转写的任务（route == .working 时非空）。
    var work: WorkState?
    /// 正在上传的记录。
    var uploading: Set<UUID> = []
    /// 批量文件转写的排队表（侧栏「正在进行」显示）。
    var queue = FileQueue()
    /// 快速录音刚复制到剪贴板的文字；非空时菜单栏面板显示「已复制」提示。
    var quickCopied: String?
    /// 设置里正在录制新的快速录音快捷键：期间全局热键让出，按下去不会触发录音。
    var capturingShortcut = false
    /// 快速录音快捷键注册失败（多半被别的 App 占用）；设置页就地提示。
    var quickKeyFailed = false
    /// 输入设备表（插拔即刷新）：录音页麦克风菜单与设置页共用。
    var inputs: [InputDevice] = []
    /// 设置 › 录音 页的电平监听 + 测试麦克风；页不可见或正在录音时为 nil（不占麦克风）。
    var mic: MicMonitor?
    /// 云端的确认弹窗（首次使用 / 长文件预估费用）；继续后执行 gateNext。
    var gate: CloudGate?
    @ObservationIgnored var gateNext: (() -> Void)?
    @ObservationIgnored var gateBypass = false
    /// 弹窗挂主窗口 sheet 还是独立浮窗（GatePanel）；ask 时由 probeGateHost 定。
    var gateHost = GateHost.sheet
    @ObservationIgnored var probeGateHost: () -> GateHost = { GateHost.current() }
    /// 打开设置窗口（boot 时接上 SwiftUI 的 openSettings；主窗口关了照样能用）。
    @ObservationIgnored var showSettings: () -> Void = {}
    /// 设置 › 云端「试一下识别」的状态。
    var trial = CloudTrial()
    @ObservationIgnored var trialTask: Task<Void, Never>?
    /// 最近一次在设置里点「测试连接 / 保存」的时间（状态行「刚刚验证」）。
    var keyCheckedAt: Date?
    /// 最近一次保存新 Key 的时间（提示前加「已保存。」）。
    var keySavedAt: Date?
    /// 用量页只看这条记录（结果页花费标识点进来）；nil = 全部。
    var usageFocus: UUID?
    @ObservationIgnored var didBoot = false
    /// 录音的音频来源：默认麦克风；-AXAutoLive / -AXAutoQuick 换成文件回放。
    @ObservationIgnored var makeSource: () -> any AudioSource = { AudioCapture() }

    let registry: ModelRegistry
    let store: RecordStore
    /// 云端用量账本（usage.jsonl）。
    let ledger: UsageLedger
    /// API Key 存取（Keychain）；与 Provider 读的是同一处。
    @ObservationIgnored let keys: any SecretStore

    init(registry: ModelRegistry? = nil, store: RecordStore = RecordStore(), ledger: UsageLedger? = nil,
         keys: any SecretStore = KeychainStore.shared) {
        self.registry = registry ?? ModelRegistry()
        self.store = store
        self.ledger = ledger ?? UsageLedger()
        self.keys = keys
        watchInputs()
    }

    func boot() async {
        records = store.loadAll()
        connectUsage()
        #if DEBUG
        importKeyIfRequested()
        #endif
        await registry.refresh()
    }

    // ─── 查询 ──────────────────────────────────────────────────────

    var visibleRecords: [Record] { records.matching(query) }

    var currentRecord: Record? {
        guard case .record(let id) = route else { return nil }
        return records.first { $0.id == id }
    }

    /// 没有任何可用模型、又不在其它流程里时，主区域显示首次引导。
    var needsOnboarding: Bool { route == .home && !registry.hasAnyInstalled }

    // ─── 历史记录 ──────────────────────────────────────────────────

    func open(_ id: UUID) {
        guard route != .recording, route != .working else { return }
        route = .record(id)
    }

    func goHome() {
        guard route != .recording, route != .working else { return }
        route = .home
    }

    /// 「新录音」入口（侧栏 / 页头 / ⌘N）此刻能否用：录音、转写中不能；转写失败的错误卡片可以直接离开。
    var canStartNew: Bool { route != .recording && (route != .working || work?.error != nil) }

    /// ⌘N / 「新录音」：回到首页准备录音。录音、转写中原地不动（入口本身也是禁用的）。
    func newRecording() {
        guard canStartNew else { return }
        if work != nil { dismissWork() }
        goHome()
    }

    func update(_ record: Record) {
        guard let i = records.firstIndex(where: { $0.id == record.id }) else { return }
        records[i] = record
        try? store.save(record)
    }

    func rename(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, var record = records.first(where: { $0.id == id }) else { return }
        record.title = trimmed
        update(record)
    }

    func editSegment(_ id: UUID, index: Int, text: String) {
        guard var record = records.first(where: { $0.id == id }), record.segments.indices.contains(index) else { return }
        record.segments[index].text = text
        update(record)
    }

    func delete(_ id: UUID) {
        try? store.delete(id)
        records.removeAll { $0.id == id }
        if route == .record(id) { route = .home }
    }

    /// 入库；「保留原始音频」关闭时不写 audio.wav（回放 / 导出 wav 随之不可用）。
    func insert(_ record: Record, samples: [Float]) {
        try? store.save(record, samples: Prefs.keepsAudio ? samples : [])
        records.insert(record, at: 0)
    }

    // ─── 上传 ──────────────────────────────────────────────────────

    /// 上传一条记录（自动上传、重试、再上传一次共用）。
    /// samples 为空时取存档音频；自动上传传入内存里的采样，所以不保留原始音频也能传音频。
    func upload(_ id: UUID, samples: [Float] = []) {
        guard let record = records.first(where: { $0.id == id }), !uploading.contains(id) else { return }
        let endpoints = Uploader.Endpoints.current()
        guard !endpoints.isEmpty else { return }
        uploading.insert(id)
        let store = store
        Task {
            let job = Uploader.Job(source: record.source == .file ? .file : .recording, text: record.text,
                                   language: record.language ?? "", duration: record.duration,
                                   samples: samples.isEmpty ? store.samples(id) : samples)
            let report = await Uploader.run(job, to: endpoints)
            uploading.remove(id)
            guard var latest = records.first(where: { $0.id == id }) else { return }
            latest.upload = report
            update(latest)
        }
    }
}

// ─── 进行中的任务状态 ───────────────────────────────────────────────

/// 文件转写 / 整理全文的进度（两者共用一个界面）。
@MainActor @Observable
final class WorkState {
    enum Kind: Equatable {
        case file(name: String)
        case finalize
    }

    let kind: Kind
    /// 对应的排队项；整理全文为 nil。
    let itemID: UUID?
    /// 文件任务的源文件（重试时没有留下采样就重新解码）。
    @ObservationIgnored var itemURL: URL?
    /// 将要生成的记录 id：先定下来，云端用量（实时 + 整理）都记到它名下。
    let recordID: UUID
    var duration: Double
    var fraction = 0.0
    /// 失败原因；非空时进度页显示错误与「返回」。
    var error: String?
    /// 云端失败的具体原因：进度页换成云端错误卡片（重试 / 检查设置 / 改用本机模型）。
    var cloudError: CloudError?
    /// 失败时留下的采样：重试不必重新录音 / 解码。
    @ObservationIgnored var kept: [Float] = []
    var segments: [TranscriptSegment] = []
    /// 完成后复制到剪贴板（菜单栏快速录音）。
    var copyWhenDone = false
    @ObservationIgnored let startedAt = Date()
    @ObservationIgnored var task: Task<Void, Never>?

    init(kind: Kind, duration: Double, itemID: UUID? = nil, recordID: UUID = UUID()) {
        self.kind = kind
        self.itemID = itemID
        self.recordID = recordID
        self.duration = duration
    }

    var title: String {
        switch kind {
        case .file(let name): name
        case .finalize: L("New recording")
        }
    }

    /// 预计剩余秒数；进度太小时不估计。
    var remaining: Double? {
        let elapsed = Date().timeIntervalSince(startedAt)
        guard fraction > 0.05, fraction < 1, elapsed > 2 else { return nil }
        return elapsed / fraction * (1 - fraction)
    }

    func add(_ segment: TranscriptSegment) {
        segments.append(segment)
        segments.sort { $0.start < $1.start }
    }
}

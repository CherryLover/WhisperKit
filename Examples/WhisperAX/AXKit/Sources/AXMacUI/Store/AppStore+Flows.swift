import AppKit
import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ AppStore 流程：录音、文件转写、整理全文                              │
// │                                                                  │
// │   startRecording ─► LiveSession(采集 + 实时转写)                    │
// │   stopRecording  ─────────────┐                                  │
// │   openFiles ─► queue ─► pump ─┴► runWork ─► 完整识别 ─► finish     │
// │                  ▲                                  ├► 记录 + 上传 │
// │                  └──────────── complete ◄───────────┘             │
// │                                                                  │
// │ 录音与文件在「拿到采样」之后走同一条路，没有第二套保存 / 上传逻辑。    │
// │ 每个任务结束都经 complete：出队 → 有下一个就接着跑，否则去目标页。    │
// └──────────────────────────────────────────────────────────────────┘

extension AppStore {
    var isBusy: Bool { route == .recording || route == .working }

    /// 识别选项 + 用量归属（来源、记录 id）。识别方式 / 说话人 / 词汇只有支持的引擎会用。
    func transcribeOptions(_ source: UsageSource, record: UUID? = nil) -> TranscribeOptions {
        TranscribeOptions(language: Prefs.languageCode, timestamps: true, mode: Prefs.transcribeMode,
                          diarize: Prefs.diarizeOn, vocabulary: Prefs.vocabularyTerms,
                          usage: UsageContext(source: source, recordID: record))
    }

    // ─── 录音 ──────────────────────────────────────────────────────

    func toggleRecording() {
        route == .recording ? stopRecording() : startRecording()
    }

    /// copyWhenDone：菜单栏快速录音——结束后结果同时进剪贴板。
    func startRecording(copyWhenDone: Bool = false) {
        guard !isBusy else { return }
        guard registry.selected != nil else { route = .home; return }
        guard confirmCloud({ [weak self] in self?.startRecording(copyWhenDone: copyWhenDone) }) else { return }
        Task { await beginRecording(copyWhenDone: copyWhenDone) }
    }

    private func beginRecording(copyWhenDone: Bool) async {
        monitorMic(false)                   // 设置页的电平监听先让出麦克风
        let source = makeSource()
        guard await source.authorize() else { route = .micDenied; return }
        // 等权限弹窗期间可能又按了一次 ⌥Space / ⌘R：只认先回来的那次
        guard live == nil else { return }
        let recordID = UUID()
        let session = LiveSession(options: transcribeOptions(.recording, record: recordID), source: source)
        session.copyWhenDone = copyWhenDone
        do {
            try session.start(device: AudioDevices.resolve(UserDefaults.standard.string(forKey: Prefs.micDevice) ?? ""))
        } catch {
            route = .micDenied
            return
        }
        await adopt(session)
    }

    /// 会话已在采集（麦克风或文件回放）：进入录音页并接上引擎。
    private func adopt(_ session: LiveSession) async {
        live = session
        route = .recording
        do {
            session.attach(try await registry.engine())
        } catch {
            session.engineError = ModelRegistry.describe(error)
            await registry.refresh()
        }
    }

    func stopRecording() {
        guard let session = live else { return }
        session.stop()
        live = nil
        guard !session.transcriber.samples.isEmpty else { route = .home; return }
        let work = WorkState(kind: .finalize, duration: session.transcriber.duration,
                             recordID: session.transcriber.options.usage.recordID ?? UUID())
        work.copyWhenDone = session.copyWhenDone
        runWork(work, source: .recording) {
            await session.drained()
            return session.transcriber.samples
        }
    }

    /// 放弃本次录音：不识别、不保存。
    func discardRecording() {
        live?.stop()
        live = nil
        route = .home
    }

    func setLanguage(_ code: String) {
        UserDefaults.standard.set(code, forKey: Prefs.language)
        live?.transcriber.options.language = code.isEmpty ? nil : code
    }

    // ─── 文件 ──────────────────────────────────────────────────────

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = AudioDecoder.acceptedTypes
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        openFiles(panel.urls)
    }

    /// 拖入 / ⌘O：全部排队；忙（录音、转写中）时只入队，当前任务结束后自动接上。
    func openFiles(_ urls: [URL]) {
        guard registry.selected != nil else { route = .home; return }
        guard confirmCloud({ [weak self] in self?.openFiles(urls) }) else { return }
        guard cloudModel != nil else { return enqueue(urls) }       // 本机模型：同步入队，不读时长
        Task { if await confirmLongFiles(urls) { enqueue(urls) } }
    }

    /// 已通过确认：入队并尝试开跑。
    func enqueue(_ urls: [URL]) {
        queue.add(urls)
        pump()
    }

    /// 空闲时取下一个排队文件开跑；返回是否真的开始了。
    @discardableResult
    func pump() -> Bool {
        guard live == nil, work == nil, let item = queue.next() else { return false }
        let work = WorkState(kind: .file(name: item.name), duration: 0, itemID: item.id)
        work.itemURL = item.url
        runWork(work, source: .file) {
            let samples = try await AudioDecoder.decode(item.url)
            work.duration = Double(samples.count) / Double(axSampleRate)
            return samples
        }
        return true
    }

    /// 取消一个排队项：正在跑的走「取消转写」（保留已出文字），排队中的直接移除。
    func cancel(_ itemID: UUID) {
        guard queue.running?.id == itemID else { queue.remove(itemID); return }
        cancelWork()
    }

    func cancelWork() {
        work?.task?.cancel()
    }

    /// 错误卡片上的「返回」：队列里还有就接着跑，否则回主页。
    func dismissWork() {
        work = nil
        if !pump() { route = .home }
    }

    /// 错误卡片「重试」：用留下的采样（没有就重新读文件）再跑一次，记录 id 不变（用量归到同一条）。
    func retryWork() {
        guard let old = work, old.error != nil else { return }
        if let id = old.itemID { queue.remove(id) }
        let next = WorkState(kind: old.kind, duration: old.duration, recordID: old.recordID)
        next.copyWhenDone = old.copyWhenDone
        let kept = old.kept
        let file = old.itemURL
        runWork(next, source: old.kind == .finalize ? .recording : .file) {
            guard kept.isEmpty, let file else { return kept }
            let samples = try await AudioDecoder.decode(file)
            next.duration = Double(samples.count) / Double(axSampleRate)
            return samples
        }
    }

    // ─── 公共：完整识别 → 保存 → 上传 ──────────────────────────────

    private func runWork(_ work: WorkState, source: Record.Source,
                         samples load: @escaping @MainActor () async throws -> [Float]) {
        self.work = work
        route = .working
        work.task = Task {
            var samples: [Float] = []
            do {
                samples = try await load()
                let engine = try await registry.engine()
                let transcript = try await engine.transcribe(
                    samples, options: transcribeOptions(source == .file ? .file : .recording, record: work.recordID),
                    progress: { p in Task { @MainActor in work.fraction = p } },
                    onSegment: { s in Task { @MainActor in work.add(s) } }
                )
                finish(work, source: source, transcript: transcript, samples: samples)
            } catch {
                fail(work, source: source, error: error, samples: samples)
            }
        }
    }

    /// 取消时保留已出的文字；真正的错误就地显示在进度页（队列里还有则记下原因、继续下一个）。
    private func fail(_ work: WorkState, source: Record.Source, error: Error, samples: [Float]) {
        guard Task.isCancelled || error is CancellationError else {
            work.error = ModelRegistry.describe(error)
            work.cloudError = error as? CloudError
            work.kept = samples
            if error is CloudError { Task { await registry.refresh() } }
            complete(work, failure: work.error, then: nil)
            return
        }
        guard !work.segments.isEmpty else { complete(work, then: .home); return }
        finish(work, source: source, transcript: Transcript(segments: work.segments, language: nil), samples: samples)
    }

    private func finish(_ work: WorkState, source: Record.Source, transcript: Transcript, samples: [Float]) {
        let fileName: String? = if case .file(let name) = work.kind { name } else { nil }
        let model = registry.selected
        let record = Record(
            id: work.recordID,
            title: Record.title(source: source, fileName: fileName, segments: transcript.segments),
            duration: work.duration, source: source, language: transcript.language,
            modelName: model?.displayName ?? "", segments: transcript.segments,
            modelID: model?.id, runtime: model?.runtime.rawValue, cost: costSoFar(work.recordID),
            notes: transcript.notes.isEmpty ? nil : transcript.notes
        )
        insert(record, samples: samples)
        if work.copyWhenDone { copyToClipboard(record) }
        if !record.isEmpty { upload(record.id, samples: samples) }
        complete(work, then: .record(record.id))
    }

    /// 一个任务结束：出队；队列里还有就接着跑，否则停在 next（nil = 留在当前页，例如错误卡片）。
    private func complete(_ work: WorkState, failure: String? = nil, then next: Route?) {
        if let id = work.itemID { queue.finish(id, failure: failure) }
        guard next != nil || queue.waitingCount > 0 else { return }
        self.work = nil
        if !pump() { route = next ?? .home }
    }
}

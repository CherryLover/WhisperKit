import AppKit
import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ AppStore 流程：录音、文件转写、整理全文                              │
// │                                                                  │
// │   startRecording ─► LiveSession(采集 + 实时转写)                    │
// │   stopRecording  ─┐                                              │
// │   openFile       ─┴► runWork(采样) ─► 完整识别 ─► finish ─► 记录    │
// │                                                    └► 自动上传     │
// │                                                                  │
// │ 录音与文件在「拿到采样」之后走同一条路，没有第二套保存 / 上传逻辑。    │
// └──────────────────────────────────────────────────────────────────┘

extension AppStore {
    var isBusy: Bool { route == .recording || route == .working }

    var transcribeOptions: TranscribeOptions {
        TranscribeOptions(language: Prefs.languageCode, timestamps: true)
    }

    // ─── 录音 ──────────────────────────────────────────────────────

    func toggleRecording() {
        route == .recording ? stopRecording() : startRecording()
    }

    /// copyWhenDone：菜单栏快速录音——结束后结果同时进剪贴板。
    func startRecording(copyWhenDone: Bool = false) {
        guard !isBusy else { return }
        guard registry.selected != nil else { route = .home; return }
        Task { await beginRecording(copyWhenDone: copyWhenDone) }
    }

    private func beginRecording(copyWhenDone: Bool) async {
        guard await AudioCapture.requestPermission() else { route = .micDenied; return }
        // 等权限弹窗期间可能又按了一次 ⌥Space / ⌘R：只认先回来的那次
        guard live == nil else { return }
        let session = LiveSession(options: transcribeOptions)
        session.copyWhenDone = copyWhenDone
        do {
            try session.start(device: AudioDevices.resolve(UserDefaults.standard.string(forKey: Prefs.micDevice) ?? ""))
        } catch {
            route = .micDenied
            return
        }
        await adopt(session)
    }

    /// 会话已在采集（麦克风或演示用的文件采样）：进入录音页并接上引擎。
    func adopt(_ session: LiveSession) async {
        live = session
        route = .recording
        do {
            session.attach(try await registry.engine())
        } catch {
            session.engineError = error.localizedDescription
        }
    }

    func stopRecording() {
        guard let session = live else { return }
        session.stop()
        live = nil
        guard !session.transcriber.samples.isEmpty else { route = .home; return }
        let work = WorkState(kind: .finalize, duration: session.transcriber.duration)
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
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = AudioDecoder.acceptedTypes
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openFile(url)
    }

    func openFile(_ url: URL) {
        guard !isBusy else { return }
        guard registry.selected != nil else { route = .home; return }
        let work = WorkState(kind: .file(name: url.lastPathComponent), duration: 0)
        runWork(work, source: .file) {
            let samples = try await AudioDecoder.decode(url)
            work.duration = Double(samples.count) / Double(axSampleRate)
            return samples
        }
    }

    func cancelWork() {
        work?.task?.cancel()
    }

    /// 出错后回到主页。
    func dismissWork() {
        work = nil
        route = .home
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
                    samples, options: transcribeOptions,
                    progress: { p in Task { @MainActor in work.fraction = p } },
                    onSegment: { s in Task { @MainActor in work.add(s) } }
                )
                finish(work, source: source, segments: transcript.segments, language: transcript.language, samples: samples)
            } catch {
                fail(work, source: source, error: error, samples: samples)
            }
        }
    }

    /// 取消时保留已出的文字；真正的错误就地显示在进度页。
    private func fail(_ work: WorkState, source: Record.Source, error: Error, samples: [Float]) {
        guard Task.isCancelled || error is CancellationError else {
            work.error = error.localizedDescription
            return
        }
        guard !work.segments.isEmpty else { dismissWork(); return }
        finish(work, source: source, segments: work.segments, language: nil, samples: samples)
    }

    private func finish(_ work: WorkState, source: Record.Source, segments: [TranscriptSegment],
                        language: String?, samples: [Float]) {
        let fileName: String? = if case .file(let name) = work.kind { name } else { nil }
        let record = Record(
            title: Record.title(source: source, fileName: fileName, segments: segments),
            duration: work.duration, source: source, language: language,
            modelName: registry.selected?.displayName ?? "", segments: segments
        )
        insert(record, samples: samples)
        self.work = nil
        route = .record(record.id)
        if work.copyWhenDone { copyToClipboard(record) }
        if !record.isEmpty { upload(record.id) }
    }
}

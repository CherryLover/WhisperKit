import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 设置 › 录音 › 麦克风：选择即生效 + 实时电平 + 测试麦克风               │
// │                                                                  │
// │   MicSection      输入设备 · 实时波形（app.mic.levels）· 切换提示     │
// │                   没权限 → MicAccess 引导；录音中 → 「监听已暂停」     │
// │   MicTestSection  录 ≤ 5 s → 波形 · 回放 · 当前模型识别出的文字        │
// │                                                                  │
// │ 监听的生死只在这里触发：页出现 / 录音结束 → 开；页消失 / 录音开始 → 关。 │
// └──────────────────────────────────────────────────────────────────┘

struct MicSection: View {
    @Environment(AppStore.self) private var app
    @AppStorage(Prefs.micDevice) private var uid = ""

    var body: some View {
        SettingsTitle(text: L("Microphone"))
        SettingsGroup {
            // 下拉菜单：系统给当前项打勾；选中即生效（失败不存 → 选中项自动退回），插拔即增减
            SettingsRow(title: L("Input device")) {
                Picker("", selection: Binding(get: { shown }, set: { app.chooseMic($0) })) {
                    Text(L("Default microphone")).tag("")
                    ForEach(app.inputs) { Text($0.name).tag($0.uid) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize()
            }
            levelRow
        }
        .task(id: app.live == nil) { app.monitorMic(true) }
        .onDisappear { app.monitorMic(false) }
        if app.mic?.denied == true { MicAccessNote() }
        MicNoticeView(notice: app.mic?.notice).padding(.horizontal, 4)
    }

    /// 存下的设备已拔掉 → 显示「默认麦克风」（录音实际也会落到默认设备），菜单不留空白。
    private var shown: String { app.inputs.contains { $0.uid == uid } ? uid : "" }

    private var levelRow: some View {
        HStack(spacing: 12) {
            Image(systemName: app.mic == nil ? "mic.slash" : "mic.fill")
                .font(.system(size: 13)).foregroundStyle(Theme.secondary).frame(width: 16)
            Waveform(levels: app.mic?.levels ?? [], bars: MicMonitor.barCount)
            Text(status).font(.system(size: 11)).foregroundStyle(Theme.secondary).fixedSize()
        }
        .padding(.horizontal, 16).frame(height: 56)
    }

    private var status: String {
        if app.live != nil { return L("Paused while recording") }
        return app.mic?.denied == true ? L("No access") : L("Live")
    }
}

/// 没有麦克风权限：说明 + 跳系统设置（文案与录音页 MicDeniedView 同源）。
private struct MicAccessNote: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "mic.slash").foregroundStyle(Theme.error)
            VStack(alignment: .leading, spacing: 6) {
                Text(MicAccess.title).font(.system(size: 13, weight: .semibold))
                Text(MicAccess.message).font(.system(size: 12)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L("Open System Settings")) { MicAccess.openSettings() }.buttonStyle(.axPrimary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.errorWash, in: RoundedRectangle(cornerRadius: 12))
        .transition(MotionTransition.rise)
    }
}

// ─── 测试麦克风 ────────────────────────────────────────────────────

struct MicTestSection: View {
    @Environment(AppStore.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        SettingsTitle(text: L("Test microphone"))
        SettingsGroup {
            HStack(spacing: 14) {
                recordButton
                Waveform(levels: test.levels, bars: MicTest.barCount)
                Text(verbatim: "\(Format.clock(test.seconds, compact: true)) / 0:05")
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.secondary)
                    .rollingNumber(test.seconds)
            }
            .padding(.horizontal, 16).frame(height: 64)
            if showsResult { resultRow.transition(MotionTransition.row) }
        }
        .motion(Motion.snappy, value: test.phase)
        .disabled(monitor == nil || monitor?.denied == true)
        SettingsNote(text: L("Records up to 5 seconds, plays it back and shows what an on-device model heard. Always recognized on this Mac — test recordings are never uploaded or saved."))
    }

    private var monitor: MicMonitor? { app.mic }
    private var test: MicTest { monitor?.test ?? MicTest() }
    private var showsResult: Bool { test.phase != .idle && !test.isRecording }

    private var recordButton: some View {
        Button { monitor?.toggleTest() } label: {
            Label(test.isRecording ? L("Stop") : L("Start test"),
                  systemImage: test.isRecording ? "stop.fill" : "record.circle")
                .contentTransition(.symbolEffect(.replace))
                .frame(minWidth: 96)
        }
        .buttonStyle(AXButtonStyle(kind: test.isRecording ? .primary : .secondary))
        .disabled(test.phase == .transcribing)
    }

    private var resultRow: some View {
        HStack(spacing: 12) {
            if let player = monitor?.player, player.canPlay {
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "stop.fill" : "play.fill")
                        .contentTransition(.symbolEffect(.replace)).frame(width: 28, height: 28)
                }
                .buttonStyle(.axIcon)
                .help(player.isPlaying ? L("Stop") : L("Play back"))
            }
            result.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.chip).frame(height: 1) }
    }

    @ViewBuilder private var result: some View {
        switch test.phase {
        case .transcribing:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L("Recognizing…")) }
                .foregroundStyle(Theme.secondary)
        case .heard(let text) where text.isEmpty:
            Text(L("No speech heard — try speaking closer to the microphone")).foregroundStyle(Theme.secondary)
        case .heard(let text):
            VStack(alignment: .leading, spacing: 6) {
                Text(text).textSelection(.enabled)
                heardBy
            }
        case .failed(let message):
            Text(L("Recognition failed: %@", message)).foregroundStyle(Theme.error)
        case .needsModel:
            HStack {
                Text(L("Download an on-device model to try recognition")).foregroundStyle(Theme.secondary)
                Button(L("Choose model")) { chooseModel() }.buttonStyle(.axLink)
            }
        case .idle, .recording:
            EmptyView()
        }
    }

    /// 「始终用本机模型识别，不上传：Cohere Nano · 0.4 秒」+ 换个本机模型再识别。
    @ViewBuilder private var heardBy: some View {
        if let by = monitor?.heardBy {
            HStack(spacing: 6) {
                Dot(color: CloudColors.local, size: 7)
                Text(L("Always recognized on device, never uploaded: %@ · %.1f s", by.model, by.seconds))
                Spacer(minLength: 8)
                let local = app.registry.installed.filter { !$0.isCloud }
                if local.count > 1 {
                    Menu(L("Try another on-device model")) {
                        ForEach(local, id: \.id) { model in Button(model.displayName) { app.retestMic(with: model.id) } }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
            }
            .font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
    }

    /// 模型表单挂在主窗口上：先把主窗口叫出来。
    private func chooseModel() {
        app.sheet = .models
        AXMacScene.showMain(openWindow)
    }
}

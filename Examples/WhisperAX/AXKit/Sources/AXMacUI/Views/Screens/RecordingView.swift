import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 03 录音中：已定稿黑字 + 识别中灰字 + 红色光标                         │
// │   页头：状态胶囊 · 麦克风菜单（切换即提示）· 语言菜单                  │
// │   底栏：红点 · 计时 · 波形 · 暂停 · 停止(⌘R)                         │
// └──────────────────────────────────────────────────────────────────┘

struct RecordingView: View {
    @Environment(AppStore.self) private var app

    var body: some View {
        if let session = app.live {
            VStack(spacing: 0) {
                header(session)
                LiveTextView(session: session)
                    .overlay(alignment: .bottom) { MicNoticeView(notice: session.notice).padding(.bottom, 12) }
                    .overlay(alignment: .top) {
                        if let error = session.transcriber.liveError { LiveErrorNotice(error: error).padding(.top, 12) }
                    }
                    .motion(Motion.snappy, value: session.transcriber.liveError)
                RecordingBar(session: session)
            }
        }
    }

    private func header(_ session: LiveSession) -> some View {
        PageHeader {
            Text(L("New recording")).font(.system(size: 14, weight: .semibold))
            StatusChip(session: session)
            ModelPill(liveFailed: session.transcriber.liveError != nil)
            Spacer()
            MicMenu(session: session)
            LanguageMenu(detected: session.transcriber.language)
        }
    }
}

// ─── 页头部件 ──────────────────────────────────────────────────────

/// 「本机 · Cohere Nano」/「云端 · Gemini Live 1」：选了什么模型，界面就只说一种话（设计稿 ModeIndicators）。
private struct ModelPill: View {
    @Environment(AppStore.self) private var app
    var liveFailed = false

    var body: some View {
        if let model = app.registry.selected {
            if let live = model.capabilities.roles?.liveName {
                EnginePill(text: L("Cloud · %@", live), tone: liveFailed ? .error : .cloud)
            } else {
                EnginePill(text: L("On device · %@", model.displayName), tone: .local)
            }
        }
    }
}

private struct StatusChip: View {
    let session: LiveSession

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(session.engineError == nil && session.transcriber.liveError == nil
                             ? Color(hex: 0xA12A2A) : Theme.errorInk)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(session.isPaused ? Theme.chip : Theme.errorWash, in: RoundedRectangle(cornerRadius: 6))
            .contentTransition(.opacity)
            .motion(Motion.snappy, value: title)
            .help(session.engineError ?? session.transcriber.liveError?.userMessage ?? "")
    }

    private var title: String {
        if session.engineError != nil { return L("Model failed to load — recording audio only") }
        if session.transcriber.liveError != nil { return L("Live text paused — recording continues") }
        if session.isPaused { return L("Paused") }
        return session.isTranscribing ? L("Live transcribing") : L("Loading model…")
    }
}

/// 麦克风菜单：设备表插拔即刷新（app.inputs）；切换后波形立刻是新设备的电平，并短暂提示「已切换到 xxx」。
private struct MicMenu: View {
    @Environment(AppStore.self) private var app
    let session: LiveSession

    var body: some View {
        Menu {
            ForEach(app.inputs) { device in
                Toggle(device.name, isOn: Binding(get: { session.device?.uid == device.uid },
                                                  set: { _ in session.switchDevice(device) }))
            }
        } label: {
            ToolbarPill(icon: "mic", title: session.device?.name ?? L("Default microphone"))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize()
    }
}

/// 语言菜单：自动 / 常用语言；录音中与设置页共用同一个偏好。
struct LanguageMenu: View {
    @Environment(AppStore.self) private var app
    @AppStorage(Prefs.language) private var language = ""
    var detected: String?

    static let codes = ["", "zh", "en", "ja", "ko", "fr", "de", "es", "it", "pt", "ru", "ar", "vi", "nl", "pl", "el"]

    var body: some View {
        Menu {
            ForEach(Self.codes, id: \.self) { code in
                Button(Format.language(code)) { app.setLanguage(code) }
            }
        } label: {
            ToolbarPill(icon: nil, title: L("Language: %@", label))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize()
    }

    private var label: String {
        guard language.isEmpty, let detected else { return Format.language(language) }
        return "\(L("Auto")) · \(Format.language(detected))"
    }
}

/// 页头里白底描边的小按钮外观（菜单标签用）。
struct ToolbarPill: View {
    let icon: String?
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            if let icon { Image(systemName: icon).font(.system(size: 11, weight: .semibold)) }
            Text(title)
            if icon != nil { Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.secondary) }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10).frame(height: 30)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.control))
    }
}

// ─── 实时文字 ──────────────────────────────────────────────────────

private struct LiveTextView: View {
    let session: LiveSession

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Spacer(minLength: 0)
                    ForEach(Array(paragraphs.dropLast().enumerated()), id: \.offset) { _, text in
                        Text(text).font(.system(size: 19)).lineSpacing(8)
                            .transition(.identity)      // 与刚淡出的尾段同位同字，直接接替
                    }
                    tail
                        .id(paragraphs.count)           // 新起一段 = 新视图：整段淡入
                        .transition(MotionTransition.rise)
                    LiveLegend().id("bottom")
                }
                .frame(maxWidth: .infinity, minHeight: 400, alignment: .bottomLeading)
                .padding(.horizontal, 64).padding(.vertical, 28)
                .textSelection(.enabled)
            }
            .defaultScrollAnchor(.bottom)
            .motion(value: session.transcriber.confirmed.count)
            .onChange(of: session.transcriber.confirmed.count) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    /// 已定稿分段每三段拼成一个自然段。
    private var paragraphs: [String] {
        let segments = session.transcriber.confirmed
        return stride(from: 0, to: segments.count, by: 3).map { Array(segments[$0..<min($0 + 3, segments.count)]).joinedText }
    }

    /// 最后一段已定稿文字 + 灰色识别中文字 + 红色光标，排在同一段里。
    /// 定稿时同一批字由灰转黑（interpolate）；未定稿文字的每轮刷新不带动画。
    private var tail: some View {
        let done = paragraphs.last ?? ""
        let pending = session.transcriber.hypothesis.trimmingCharacters(in: .whitespaces)
        return (Text(done)
            + Text(TextJoin.separator(done.last, pending.first) + pending).foregroundColor(Theme.pending)
            + Text(verbatim: " ▍").foregroundColor(Theme.red))
            .font(.system(size: 19)).lineSpacing(8)
            .contentTransition(.interpolate)
    }

}

/// 图例：已确认 / 识别中；云端实时另说明「到点续接、无时间戳」（全部读 Capabilities）。
private struct LiveLegend: View {
    @Environment(AppStore.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let note {
                Text(note).font(.system(size: 11)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 16) {
                LegendDot(color: Theme.ink, label: L("Confirmed"))
                LegendDot(color: Color(hex: 0xB5B5AF), label: L("Recognizing, may still change"))
            }
        }
        .padding(.top, 4)
    }

    private var note: String? {
        guard let model = app.registry.selected, let roles = model.capabilities.roles else { return nil }
        var parts = [roles.liveName]
        if let session = roles.liveSession {
            parts.append(L("reconnects every %lld minutes without interrupting the recording", Int(session / 60)))
        }
        if !model.capabilities.liveTimestamps {
            parts.append(L("live text has no timestamps; %@ adds them after you stop", roles.batchName))
        }
        return parts.joined(separator: " · ")
    }
}

private struct LegendDot: View {
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(label)
        }
        .font(.system(size: 11)).foregroundStyle(Theme.secondary)
    }
}

// ─── 底栏 ──────────────────────────────────────────────────────────

private struct RecordingBar: View {
    @Environment(AppStore.self) private var app
    let session: LiveSession

    var body: some View {
        HStack(spacing: 18) {
            Circle().fill(session.isPaused ? Theme.faint : Theme.red).frame(width: 10, height: 10)
                .morph(Morphs.recordLight)
                .motion(Motion.snappy, value: session.isPaused)
            Text(Format.clock(session.transcriber.duration))
                .font(.system(size: 17, weight: .semibold).monospacedDigit())
                .rollingNumber(Format.clock(session.transcriber.duration))
                .frame(width: 56, alignment: .leading)
            Waveform(levels: session.levels)
            Button { session.isPaused ? session.resume() : session.pause() } label: {
                Image(systemName: session.isPaused ? "play.fill" : "pause.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .font(.system(size: 15)).frame(width: 44, height: 44)
                    .background(Color.white, in: Circle())
                    .overlay(Circle().stroke(Theme.control))
            }
            .buttonStyle(AXPressStyle(scale: 0.92))
            .motion(Motion.snappy, value: session.isPaused)
            .help(session.isPaused ? L("Resume") : L("Pause"))
            stopButton
        }
        .padding(.horizontal, 28)
        .frame(height: 88)
        .background(Color.white)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private var stopButton: some View {
        Button { app.stopRecording() } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 12, height: 12)
                Text(L("Stop")).font(.system(size: 15, weight: .semibold))
                Text(verbatim: "⌘R").font(.system(size: 12)).foregroundStyle(Color(hex: 0xB5B5AF))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 22).frame(height: 44)
            .background(Theme.ink, in: Capsule())
        }
        .buttonStyle(.axPressDark)
    }
}

/// 录音波形：最近 bars 个电平，右侧未填满的格子为灰（设置页的监听 / 测试也用它）。
struct Waveform: View {
    let levels: [Float]
    var bars = LiveSession.barCount

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<bars, id: \.self) { i in
                let level = i < levels.count ? CGFloat(levels[i]) : 0
                RoundedRectangle(cornerRadius: 2)
                    .fill(i < levels.count ? Color(hex: 0xC25555) : Theme.border)
                    .frame(width: 3, height: 4 + level * 36)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: 44, alignment: .leading)
        .motion(Motion.level, value: levels)
        .clipped()
    }
}

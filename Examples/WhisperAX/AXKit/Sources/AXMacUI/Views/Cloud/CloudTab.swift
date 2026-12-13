import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 设置 › 云端（设计稿 SettingsCloud）                                 │
// │                                                                  │
// │   Google Gemini   API Key 卡片（CloudKeyCard，六种状态）            │
// │   试一下识别      CloudTryCard                                     │
// │   网络            直连 Google（跟随系统代理）/ 自定义中转 ax.cloudEndpoint │
// │   识别方式        逐字 / 智能整理 · 区分说话人 · 自定义词汇            │
// │   用量            本月预估 · 音频 · 请求 →「查看用量与费用」           │
// │   数据与隐私      免费层提示                                         │
// │                                                                  │
// │ 内容很长：整页滚动；「设置代理或中转」把视图滚到网络并切到中转。         │
// └──────────────────────────────────────────────────────────────────┘

struct CloudTab: View {
    @Environment(AppStore.self) private var app
    @AppStorage(Prefs.cloudEndpoint) private var endpoint = ""
    @State private var relay = !(UserDefaults.standard.string(forKey: Prefs.cloudEndpoint) ?? "").isEmpty

    /// DEBUG 自截图：整页展开、不滚动（DemoRemote tall）。
    nonisolated(unsafe) static var tall = false

    var body: some View {
        ScrollViewReader { proxy in
            if Self.tall {
                page(proxy)
            } else {
                ScrollView { page(proxy) }.frame(width: 600, height: 720)
            }
        }
        .background(Theme.sheet)
    }

    @ViewBuilder private func page(_ proxy: ScrollViewProxy) -> some View {
        if let model = app.trialModel {
            SettingsPage(width: 600) { content(model, proxy) }
        }
    }

    @ViewBuilder private func content(_ model: ModelDescriptor, _ proxy: ScrollViewProxy) -> some View {
        SettingsTitle(text: model.displayName).id("key")
        CloudKeyCard(model: model) { showRelay(proxy) }
        SettingsTitle(text: L("Try recognition"))
        CloudTryCard(model: model) { error in
            error == .regionUnavailable ? showRelay(proxy) : proxy.scrollTo("key", anchor: .top)
        }
        SettingsTitle(text: L("Network")).id("network")
        network(model)
        SettingsTitle(text: L("Recognition style"))
        RecognitionStyle(model: model)
        SettingsTitle(text: L("Usage"))
        UsageGlance()
        SettingsTitle(text: L("Data & privacy"))
        FreeTierNote().padding(14).background(Color.white, in: RoundedRectangle(cornerRadius: 12))
    }

    private func showRelay(_ proxy: ScrollViewProxy) {
        relay = true
        proxy.scrollTo("network", anchor: .top)
    }

    // ─── 网络 ──────────────────────────────────────────────────────

    private func network(_ model: ModelDescriptor) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Segmented(options: [(false, L("Direct to Google")), (true, L("Custom relay"))],
                      selection: Binding(get: { relay }, set: { relay = $0; if !$0 { endpoint = "" } }))
            if relay {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Relay address (replaces generativelanguage.googleapis.com)"))
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    TextField("https://gemini-relay.example.com", text: $endpoint)
                        .textFieldStyle(.roundedBorder).font(.system(size: 13))
                    if !endpoint.isEmpty, !Prefs.usesRelay {
                        Text(L("Enter a full address starting with https://")).font(.system(size: 12)).foregroundStyle(Theme.error)
                    }
                }
                .transition(MotionTransition.row)
            } else {
                Text(L("Requests go straight to Google and follow the macOS system proxy."))
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            NoteBox(text: L("The Gemini API isn't open to mainland China or Hong Kong; those regions need a proxy or your own relay. With a relay, your key and audio pass through that server."))
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
        .motion(Motion.snappy, value: relay)
        .onChange(of: endpoint) { Task { await app.registry.forget(model.id) } }   // 新地址下次请求生效
    }
}

// ─── 识别方式 ──────────────────────────────────────────────────────

private struct RecognitionStyle: View {
    let model: ModelDescriptor
    @AppStorage(Prefs.cloudMode) private var mode = TranscribeOptions.Mode.verbatim.rawValue
    @AppStorage(Prefs.diarize) private var diarize = false
    @State private var terms = Prefs.vocabularyTerms
    @State private var draft = ""

    static let maxTerms = 1000

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("Transcript style"))
                HStack(spacing: 8) {
                    choice(.verbatim, L("Verbatim"), L("Keeps every word and filler, word-level timestamps, can tell speakers apart"))
                    choice(.smart, L("Smart cleanup"), L("Drops “um, uh”, adds punctuation and paragraphs; no timestamps or speakers"))
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.chip).frame(height: 1) }
            SettingsRow(title: L("Tell speakers apart"), note: speakersNote) {
                Toggle("", isOn: $diarize).tint(Theme.toggleGreen).disabled(mode == TranscribeOptions.Mode.smart.rawValue)
            }
            vocabulary
        }
        .font(.system(size: 14))
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
        .toggleStyle(.switch)
        .motion(Motion.snappy, value: mode)
    }

    private var speakersNote: String {
        let c = model.capabilities
        let minutes = Int((c.diarizationLimit ?? 0) / 60)
        return L("Up to %lld people; audio longer than %lld minutes skips this step", c.maxSpeakers, minutes)
    }

    private func choice(_ value: TranscribeOptions.Mode, _ title: String, _ note: String) -> some View {
        let on = mode == value.rawValue
        return Button { mode = value.rawValue } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(note).font(.system(size: 12)).foregroundStyle(Theme.muted).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(on ? Theme.ink : Color(hex: 0xE4E4E0), lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var vocabulary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(L("Custom vocabulary"))
                Spacer()
                Text(L("%lld / %lld · cloud only", terms.count, Self.maxTerms)).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            FlowRow(spacing: 6) {
                ForEach(terms, id: \.self) { term in
                    HStack(spacing: 6) {
                        Text(term)
                        Button { set(terms.filter { $0 != term }) } label: {
                            Image(systemName: "xmark").font(.system(size: 7, weight: .heavy))
                                .frame(width: 16, height: 16).background(Color(hex: 0xDCDCD7), in: Circle())
                        }
                        .buttonStyle(.plain).accessibilityLabel(L("Remove %@", term))
                    }
                    .font(.system(size: 12)).padding(.leading, 10).padding(.trailing, 6).frame(height: 26)
                    .background(Theme.chip, in: Capsule())
                    .transition(MotionTransition.item)
                }
                TextField(L("+ Add"), text: $draft)
                    .textFieldStyle(.plain).font(.system(size: 12)).frame(width: 110)
                    .padding(.horizontal, 10).frame(height: 26)
                    .overlay(Capsule().strokeBorder(Color(hex: 0xB8B8B2), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                    .onSubmit(add)
            }
            .motion(Motion.snappy, value: terms)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func add() {
        let term = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        guard !term.isEmpty, !terms.contains(term), terms.count < Self.maxTerms else { return }
        set(terms + [term])
    }

    private func set(_ next: [String]) {
        terms = next
        UserDefaults.standard.set(next, forKey: Prefs.vocabulary)
    }
}

// ─── 用量摘要 ──────────────────────────────────────────────────────

private struct UsageGlance: View {
    @Environment(AppStore.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let s = app.ledger.summary(in: UsageRange.month.interval())
        Button { app.usageFocus = nil; openWindow(id: UsageView.windowID) } label: {
            HStack(spacing: 16) {
                stat(L("This month (est.)"), Money.text(s.costUSD), big: true)
                stat(L("Audio"), UsageRange.hours(s.audioSeconds))
                stat(L("Requests"), L("%lld times", s.requests))
                Spacer()
                Text(L("View usage & cost ›")).font(.system(size: 13)).foregroundStyle(CloudColors.link)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.axPress)
    }

    private func stat(_ label: String, _ value: String, big: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.muted)
            Text(value).font(.system(size: big ? 22 : 15, weight: big ? .bold : .semibold)).monospacedDigit()
        }
    }
}

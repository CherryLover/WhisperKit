import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 云端出错时：说清原因，下一步交给用户（设计稿 CloudErrors）             │
// │                                                                  │
// │   CloudErrorCard    进度页：整理 / 文件识别失败                      │
// │                     固定三个按钮：重试 · 检查设置 · 改用本机模型       │
// │                     （+ 需要时一条去 Google 的链接，+「放弃」）         │
// │   LiveErrorNotice   录音页：实时出字中断，录音继续                    │
// │                                                                  │
// │ 绝不自动换成本机模型：「改用本机模型」是用户点的，点了才切换并重跑。     │
// └──────────────────────────────────────────────────────────────────┘

struct CloudErrorCard: View {
    @Environment(AppStore.self) private var app
    @Environment(\.openSettings) private var openSettings
    let work: WorkState
    let error: CloudError

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold)).foregroundStyle(ink)
                .frame(width: 32, height: 32).background(wash, in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(error.title).font(.system(size: 14, weight: .semibold))
                    Text(context).font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                Text(message).font(.system(size: 13)).lineSpacing(3).foregroundStyle(Color(hex: 0x3A3A37))
                    .fixedSize(horizontal: false, vertical: true)
                Text(kept).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(work.kept.isEmpty ? CloudColors.warnInk : Theme.green)
                if case .link(let title, let url) = error.fix {
                    Link(title + " ↗", destination: url).font(.system(size: 12, weight: .semibold)).foregroundStyle(CloudColors.link)
                }
                buttons.padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(line))
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button(L("Retry")) { app.retryWork() }.buttonStyle(AXButtonStyle(kind: .primary, height: 30))
            Button(L("Check settings")) { SettingsTab.cloud.select(); openSettings() }
                .buttonStyle(AXButtonStyle(kind: .secondary, height: 30))
            Button(L("Use an on-device model")) { if app.useLocalModel() { app.retryWork() } }
                .buttonStyle(AXButtonStyle(kind: .secondary, height: 30))
            Spacer()
            Button(L("Discard")) { app.dismissWork() }.buttonStyle(.axLink).font(.system(size: 12))
        }
    }

    private var context: String {
        let batch = app.cloudModel?.capabilities.roles?.batchName ?? app.cloudModel?.displayName ?? ""
        switch work.kind {
        case .finalize: return L("After stopping · %@ polishing", batch)
        case .file(let name): return L("File · %@", name)
        }
    }

    private var message: String {
        TextJoin.join([error.userMessage, L("This request wasn't billed.")])
    }

    private var kept: String {
        guard !work.kept.isEmpty else { return L("No text yet") }
        return work.kind == .finalize ? L("The recording is kept — retrying doesn't need a new recording")
                                      : L("The audio is decoded and kept — retry anytime")
    }

    private var icon: String { error.tone == .neutral ? "wifi.exclamationmark" : "exclamationmark.triangle" }

    private var ink: Color { [.red: Theme.error, .orange: CloudColors.warnInk, .neutral: Color(hex: 0x3A3A37)][error.tone]! }
    private var wash: Color { [.red: Color(hex: 0xFDECEA), .orange: CloudColors.warnWash, .neutral: Theme.chip][error.tone]! }
    private var line: Color { [.red: Color(hex: 0xF2C9C5), .orange: Color(hex: 0xF0D9BC), .neutral: Color(hex: 0xE4E4E0)][error.tone]! }
}

/// 录音页：实时出字断了，录音还在继续。
struct LiveErrorNotice: View {
    let error: CloudError

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(CloudColors.warnInk)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Live text paused · %@", error.title)).font(.system(size: 13, weight: .semibold))
                Text(TextJoin.join([error.userMessage, L("Recording continues and the audio stays on this Mac; after you stop, the whole recording is recognized again.")]))
                    .font(.system(size: 12)).foregroundStyle(Color(hex: 0x4A4A46)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(CloudColors.warnWash, in: RoundedRectangle(cornerRadius: 10))
        .frame(maxWidth: 640)
        .transition(MotionTransition.rise)
    }
}

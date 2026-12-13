import AppKit
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 结果页底栏：播放 · 进度 · 上传状态 · 导出… · 复制全文                 │
// │ 上传失败时在底栏上方就地显示红色条：原因 + 重试 + 检查地址。           │
// │ 导出面板是窗口内浮层（同设计稿），由 ResultView 叠放。                 │
// └──────────────────────────────────────────────────────────────────┘

struct ResultBar: View {
    @Environment(AppStore.self) private var app
    let record: Record
    let playback: Playback?
    @Binding var exporting: Bool
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            if let report = record.upload, report.failed, !app.uploading.contains(record.id) {
                UploadFailureBanner(record: record, report: report)
                    .transition(MotionTransition.rise)
            }
            HStack(spacing: 14) {
                PlayerControls(playback: playback)
                UploadStatus(record: record)
                Button(L("Export…")) { exporting.toggle() }
                    .buttonStyle(AXButtonStyle(kind: .secondary, height: 38))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(exporting ? Theme.ink : .clear))
                Button(action: copy) { CopyLabel(copied: copied) }
                    .buttonStyle(AXButtonStyle(kind: .primary, height: 38))
                    .keyboardShortcut("c", modifiers: [.command, .shift])
            }
            .padding(.horizontal, 20)
            .frame(height: 76)
            .background(Color.white)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
        .motion(value: uploadPhase)
        .motion(Motion.snappy, value: copied)
    }

    /// 上传相关的可见状态：上传中 / 成功 / 失败 / 无。
    private var uploadPhase: Int {
        if app.uploading.contains(record.id) { return 1 }
        guard let report = record.upload else { return 0 }
        return report.failed ? 3 : 2
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(record.text, forType: .string)
        copied = true
        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
    }
}

/// 「复制全文」⇄「✓ 已复制」：对勾长出来，文字交叉淡化。
private struct CopyLabel: View {
    let copied: Bool

    var body: some View {
        HStack(spacing: 5) {
            if copied {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                    .transition(MotionTransition.item)
            }
            Text(copied ? L("Copied") : L("Copy all")).contentTransition(.opacity)
        }
    }
}

// ─── 播放器 ────────────────────────────────────────────────────────

private struct PlayerControls: View {
    let playback: Playback?

    var body: some View {
        let time = playback?.time ?? 0
        let duration = max(playback?.duration ?? 0, 0.01)
        Button { playback?.toggle() } label: {
            Image(systemName: playback?.isPlaying == true ? "pause.fill" : "play.fill")
                .contentTransition(.symbolEffect(.replace))
                .font(.system(size: 13)).frame(width: 40, height: 40)
                .background(Theme.chip, in: Circle())
        }
        .buttonStyle(AXPressStyle(scale: 0.92))
        .motion(Motion.snappy, value: playback?.isPlaying == true)
        .disabled(playback?.canPlay != true)
        Text(Format.clock(time)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.secondary)
            .rollingNumber(Format.clock(time))
        Scrubber(fraction: time / duration) { playback?.seek($0 * duration, autoplay: false) }
        Text(Format.clock(duration)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.secondary)
    }
}

private struct Scrubber: View {
    let fraction: Double
    let onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let x = geo.size.width * min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track).frame(height: 4)
                Capsule().fill(Theme.ink).frame(width: x, height: 4)
                Circle().fill(.white).overlay(Circle().stroke(Theme.ink, lineWidth: 2))
                    .frame(width: 14, height: 14).offset(x: x - 7)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { onSeek($0.location.x / max(geo.size.width, 1)) })
        }
        .frame(height: 20)
    }
}

// ─── 上传状态 ──────────────────────────────────────────────────────

private struct UploadStatus: View {
    @Environment(AppStore.self) private var app
    let record: Record

    var body: some View {
        if app.uploading.contains(record.id) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L("Uploading…"))
            }
            .font(.system(size: 12)).foregroundStyle(Theme.secondary)
            .transition(.opacity)
        } else if let report = record.upload, !report.failed {
            Label(L("Uploaded"), systemImage: "checkmark")
                .font(.system(size: 12)).foregroundStyle(Theme.green).fixedSize()
                .transition(MotionTransition.item)
        }
    }
}

private struct UploadFailureBanner: View {
    @Environment(AppStore.self) private var app
    @Environment(\.openSettings) private var openSettings
    let record: Record
    let report: UploadReport

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle").font(.system(size: 16, weight: .semibold))
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.system(size: 13, weight: .semibold))
                Text(L("The text is saved on this Mac and won't be lost")).font(.system(size: 12))
            }
            Spacer()
            Button(L("Retry")) { app.upload(record.id) }.buttonStyle(AXButtonStyle(kind: .danger, height: 30))
            Button(L("Check address")) { SettingsTab.upload.select(); openSettings() }
                .buttonStyle(AXButtonStyle(kind: .secondary, height: 30))
        }
        .foregroundStyle(Theme.errorInk)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Theme.errorWash, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 20).padding(.bottom, 10)
    }

    private var headline: String {
        report.channels.filter { !$0.ok }.map { channel in
            channel.kind == .text ? L("Text upload failed: %@", channel.detail) : L("Audio upload failed: %@", channel.detail)
        }.joined(separator: " · ")
    }
}

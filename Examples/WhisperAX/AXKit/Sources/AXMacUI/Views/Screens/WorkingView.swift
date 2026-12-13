import AXEngine
import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ 04 文件转写中 / 整理全文：进度卡片 + 已识别分段逐条出现。              │
// │ 两种场景只差标题文案；出错时进度卡片变成错误卡片，不弹窗。             │
// └──────────────────────────────────────────────────────────────────┘

struct WorkingView: View {
    @Environment(AppStore.self) private var app

    var body: some View {
        if let work = app.work {
            VStack(spacing: 0) {
                PageHeader {
                    Text(work.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if work.duration > 0 {
                        Text(Format.duration(work.duration)).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    }
                    Spacer()
                    if app.queue.waitingCount > 0 {
                        Text(L("%lld more in queue", app.queue.waitingCount))
                            .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                            .rollingNumber(app.queue.waitingCount)
                            .transition(.opacity)
                    }
                    NewRecordingButton(labeled: true)
                }
                Group {
                    if let error = work.cloudError {
                        CloudErrorCard(work: work, error: error).transition(MotionTransition.item)
                    } else {
                        ProgressCard(work: work)
                    }
                }
                .padding(.horizontal, 40).padding(.top, 20)
                .motion(value: work.cloudError)
                SegmentPreview(work: work)
            }
            .motion(value: app.queue.waitingCount)
        }
    }
}

private struct ProgressCard: View {
    @Environment(AppStore.self) private var app
    let work: WorkState

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: work.kind == .finalize ? "waveform" : "music.note")
                .font(.system(size: 18)).frame(width: 40, height: 40)
                .background(Theme.chip, in: RoundedRectangle(cornerRadius: 10))
            if let error = work.error {
                failure(error).transition(MotionTransition.item)
            } else {
                progress.transition(.opacity)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(hex: 0xE4E4E0)))
        .motion(value: work.error)
    }

    private var progress: some View {
        Group {
            VStack(spacing: 8) {
                HStack {
                    Text(verbatim: "\(stage) · \(Int(work.fraction * 100))%").fontWeight(.semibold)
                        .monospacedDigit()
                        .rollingNumber(Int(work.fraction * 100))
                    Spacer()
                    Text(detail).foregroundStyle(Theme.secondary)
                }
                .font(.system(size: 13))
                ProgressTrack(fraction: work.fraction)
            }
            Button(L("Cancel")) { app.cancelWork() }.buttonStyle(AXButtonStyle(kind: .secondary, height: 32))
        }
    }

    private func failure(_ message: String) -> some View {
        Group {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Transcription failed")).font(.system(size: 13, weight: .semibold))
                Text(message).font(.system(size: 12))
            }
            .foregroundStyle(Theme.errorInk)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(L("Back")) { app.dismissWork() }.buttonStyle(AXButtonStyle(kind: .primary, height: 32))
        }
    }

    private var stage: String {
        if let batch = app.cloudModel?.capabilities.roles?.batchName {
            return work.kind == .finalize ? L("Polishing full text with %@", batch) : L("Transcribing with %@", batch)
        }
        return work.kind == .finalize ? L("Polishing full text") : L("Transcribing")
    }

    private var detail: String {
        guard work.duration > 0 else { return L("Reading audio…") }
        let done = L("Processed %@ / %@", Format.clock(work.duration * work.fraction), Format.clock(work.duration))
        guard let left = work.remaining else { return done }
        return done + " · " + L("about %@ left", Format.duration(left))
    }
}

private struct SegmentPreview: View {
    let work: WorkState

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content.id("content")
            }
            .motion(value: work.segments.count)
            .onChange(of: work.segments.count) { proxy.scrollTo("content", anchor: .bottom) }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("Recognized text appears here as it comes in"))
                .font(.system(size: 12)).foregroundStyle(Theme.secondary)
            ForEach(Array(work.segments.enumerated()), id: \.offset) { i, segment in
                TimedLine(time: segment.start, text: segment.text)
                    .opacity(i == work.segments.count - 1 ? 0.55 : 1)
                    .transition(MotionTransition.rise)
            }
            if work.error == nil { skeleton.transition(.opacity) }
        }
        .padding(.horizontal, 64).padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var skeleton: some View {
        HStack(alignment: .top, spacing: 20) {
            Color.clear.frame(width: 44)
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geo in
                    VStack(alignment: .leading, spacing: 8) {
                        Capsule().fill(Color(hex: 0xEFEFEB)).frame(width: geo.size.width * 0.82, height: 12)
                        Capsule().fill(Color(hex: 0xEFEFEB)).frame(width: geo.size.width * 0.56, height: 12)
                    }
                }
                .frame(height: 32)
            }
        }
    }
}

/// 一行「时间戳 + 文字」，进度页与结果页共用。
struct TimedLine: View {
    let time: Double
    let text: String
    var showTime = true

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 20) {
            if showTime {
                Text(Format.clock(time)).font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.faint).frame(width: 44, alignment: .leading)
            }
            Text(text.trimmingCharacters(in: .whitespaces)).font(.system(size: 16)).lineSpacing(6)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

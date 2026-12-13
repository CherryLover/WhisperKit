import SwiftUI

// ┌──────────────────────────────────────────────────────────────────┐
// │ QueueSection：侧栏「转写队列」——批量拖入 / ⌘O 多选时出现             │
// │                                                                  │
// │   ● 播客片段.mp3        正在转写 · 47%      ✕  ← 取消（保留已出文字）│
// │   ○ 访谈录音 02.m4a     排队中             ✕  ← 移出队列           │
// │   ! 坏文件.mp3          失败原因           ✕  ← 清除               │
// │                                                                  │
// │ 完成的文件直接变成下方历史里的一条记录，不在这里停留。                │
// └──────────────────────────────────────────────────────────────────┘

struct QueueSection: View {
    @Environment(AppStore.self) private var app

    var body: some View {
        SectionLabel(title: L("Transcription queue"))
        ForEach(app.queue.items) { item in
            QueueRow(item: item, fraction: app.work?.itemID == item.id ? app.work?.fraction ?? 0 : 0) {
                app.cancel(item.id)
            }
            .transition(MotionTransition.row)
        }
    }
}

private struct QueueRow: View {
    let item: FileQueue.Item
    let fraction: Double
    let onCancel: () -> Void

    var body: some View {
        RowShell(selected: item.status == .running) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 9, weight: .bold)).foregroundStyle(tint)
                    .contentTransition(.symbolEffect(.replace))
                Text(item.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                Button(action: onCancel) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.axIcon).foregroundStyle(Theme.secondary)
                .help(isFailed ? L("Remove") : L("Cancel"))
            }
            Text(detail).font(.system(size: 11).monospacedDigit()).lineLimit(1)
                .foregroundStyle(isFailed ? Theme.error : Theme.secondary)
                .rollingNumber(detail)
        }
        .motion(Motion.snappy, value: item.status)
    }

    private var isFailed: Bool { if case .failed = item.status { true } else { false } }

    private var icon: String {
        switch item.status {
        case .running: "circle.fill"
        case .waiting: "circle"
        case .failed: "exclamationmark"
        }
    }

    private var tint: Color { isFailed ? Theme.error : item.status == .running ? Theme.red : Theme.faint }

    private var detail: String {
        switch item.status {
        case .running: "\(L("Transcribing")) · \(Int(fraction * 100))%"
        case .waiting: L("Waiting")
        case .failed(let message): message
        }
    }
}

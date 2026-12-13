import Foundation
import UniformTypeIdentifiers

// ┌──────────────────────────────────────────────────────────────────┐
// │ FileQueue：批量文件转写的排队表（纯值类型，无 IO，可单测）             │
// │                                                                  │
// │   add([url]) ──► [waiting, waiting, …]                           │
// │   next()     ──► 第一个 waiting → running（已有 running 时返回 nil）│
// │   finish(id) ──► 成功：出队；失败：留下 failed，等用户点 ✕          │
// │   remove(id) ──► 取消排队 / 清掉失败项                               │
// │                                                                  │
// │ 同一时刻最多一个 running：串行是引擎的天性，不是这里的限制。          │
// └──────────────────────────────────────────────────────────────────┘

struct FileQueue: Equatable, Sendable {
    struct Item: Identifiable, Equatable, Sendable {
        enum Status: Equatable, Sendable {
            case waiting, running
            case failed(String)
        }

        let id: UUID
        let url: URL
        var status: Status = .waiting

        init(url: URL, id: UUID = UUID()) {
            self.id = id
            self.url = url
        }

        var name: String { url.lastPathComponent }
    }

    private(set) var items: [Item] = []

    var isEmpty: Bool { items.isEmpty }
    var running: Item? { items.first { $0.status == .running } }
    var waitingCount: Int { items.filter { $0.status == .waiting }.count }

    /// 排队；不认识的文件类型直接丢弃（不会变成一条必然失败的任务）。返回真正入队的条目。
    @discardableResult
    mutating func add(_ urls: [URL]) -> [Item] {
        let added = urls.filter(Self.accepts).map { Item(url: $0) }
        items += added
        return added
    }

    /// 取下一个待处理项并标记为 running；已有 running 或没有待处理项时返回 nil。
    mutating func next() -> Item? {
        guard running == nil, let i = items.firstIndex(where: { $0.status == .waiting }) else { return nil }
        items[i].status = .running
        return items[i]
    }

    /// 一项结束：成功出队，失败留下原因。
    mutating func finish(_ id: UUID, failure: String? = nil) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        guard let failure else { items.remove(at: i); return }
        items[i].status = .failed(failure)
    }

    mutating func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    /// 按扩展名判断是不是音频 / 视频（与打开面板的 acceptedTypes 同源）。
    static func accepts(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return AudioDecoder.acceptedTypes.contains { type.conforms(to: $0) }
    }
}

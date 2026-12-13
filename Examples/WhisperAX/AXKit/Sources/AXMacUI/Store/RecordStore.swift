import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ RecordStore：历史记录的磁盘布局                                    │
// │                                                                  │
// │   <root>/Records/<uuid>/record.json                              │
// │                        audio.wav                                 │
// │                                                                  │
// │ 纯文件 IO，无缓存、无 UI 状态；内存里的列表由 AppStore 持有。         │
// └──────────────────────────────────────────────────────────────────┘

struct RecordStore: Sendable {
    let root: URL

    init(root: URL = URL.applicationSupportDirectory.appending(path: "WhisperAX/Records", directoryHint: .isDirectory)) {
        self.root = root
    }

    // ─── 读 ────────────────────────────────────────────────────────

    /// 读取全部记录，按创建时间倒序；损坏的条目跳过。
    func loadAll() -> [Record] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { try? load(jsonURL(in: $0)) }.sorted { $0.createdAt > $1.createdAt }
    }

    func audioURL(_ id: UUID) -> URL { folder(id).appending(path: "audio.wav") }

    func hasAudio(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: audioURL(id).path) }

    func samples(_ id: UUID) -> [Float] {
        (try? Data(contentsOf: audioURL(id))).map(Wav.decode) ?? []
    }

    // ─── 写 ────────────────────────────────────────────────────────

    /// 保存记录；samples 非空时一并写入 audio.wav。
    func save(_ record: Record, samples: [Float] = []) throws {
        try FileManager.default.createDirectory(at: folder(record.id), withIntermediateDirectories: true)
        try Self.encoder.encode(record).write(to: jsonURL(in: folder(record.id)), options: .atomic)
        guard !samples.isEmpty else { return }
        try Wav.encode(samples).write(to: audioURL(record.id), options: .atomic)
    }

    func delete(_ id: UUID) throws {
        try FileManager.default.removeItem(at: folder(id))
    }

    // ─── 内部 ──────────────────────────────────────────────────────

    private func folder(_ id: UUID) -> URL { root.appending(path: id.uuidString, directoryHint: .isDirectory) }
    private func jsonURL(in folder: URL) -> URL { folder.appending(path: "record.json") }

    private func load(_ url: URL) throws -> Record {
        try Self.decoder.decode(Record.self, from: Data(contentsOf: url))
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

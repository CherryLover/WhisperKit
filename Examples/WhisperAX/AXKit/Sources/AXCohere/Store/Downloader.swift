import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ Downloader：把一个 ModelSpec 的文件下载到本地                         │
// │                                                                  │
// │   <id>.partial/  ◄── 逐个文件 URLSessionDownloadTask（带字节进度）     │
// │        │ 全部成功                                                  │
// │        ▼ 一次 rename                                              │
// │   <id>/          ◄── installState 只看这里，因此永远不会半装           │
// │                                                                  │
// │ DownloadBoard 记录进行中的下载 / 最近的失败，供 installState 查询。    │
// └──────────────────────────────────────────────────────────────────┘

/// 进行中的下载 / 最近一次失败；锁保护，可在 URLSession 回调线程同步写。
final class DownloadBoard: @unchecked Sendable {
    static let shared = DownloadBoard()
    private let lock = NSLock()
    private var states: [String: InstallState] = [:]

    func state(_ id: String) -> InstallState? { lock.withLock { states[id] } }
    func set(_ id: String, _ state: InstallState?) { lock.withLock { states[id] = state } }

    /// 记录进度；只有前进超过 0.5% 才返回 true，用于给 UI 节流。
    func advance(_ id: String, to fraction: Double) -> Bool {
        lock.withLock {
            if case .downloading(let last) = states[id], fraction - last < 0.005, fraction < 1 { return false }
            states[id] = .downloading(fraction: fraction)
            return true
        }
    }
}

enum Downloader {
    /// 下载并安装；进度经 DownloadBoard 节流后回调。
    static func install(_ spec: ModelSpec, into final: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let board = DownloadBoard.shared
        board.set(spec.id, .downloading(fraction: 0))
        do {
            try await fetch(spec, into: final) { if board.advance(spec.id, to: $0) { progress($0) } }
            board.set(spec.id, nil)
        } catch {
            board.set(spec.id, error is CancellationError || (error as? URLError)?.code == .cancelled
                ? nil : .failed(message: error.localizedDescription))
            throw error
        }
    }

    private static func fetch(_ spec: ModelSpec, into final: URL,
                              progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let partial = final.deletingLastPathComponent().appending(path: "\(spec.id).partial", directoryHint: .isDirectory)
        try? fm.removeItem(at: partial)
        try fm.createDirectory(at: partial, withIntermediateDirectories: true)
        var done: Int64 = 0
        for file in spec.files {
            let base = done
            try await FileDownload.run(spec.url(of: file), to: partial.appending(path: file.name)) { written in
                progress(min(1, Double(base + written) / Double(spec.totalBytes)))
            }
            done += file.bytes
        }
        try? fm.removeItem(at: final)
        try fm.moveItem(at: partial, to: final)
        progress(1)
    }
}

// ─── 单文件下载 ────────────────────────────────────────────────────

/// 一个文件 = 一个 session + 一个 delegate；用 continuation 接回 async 世界。
final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let onBytes: @Sendable (Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?

    private init(destination: URL, onBytes: @escaping @Sendable (Int64) -> Void) {
        self.destination = destination
        self.onBytes = onBytes
    }

    static func run(_ url: URL, to destination: URL, onBytes: @escaping @Sendable (Int64) -> Void) async throws {
        let delegate = FileDownload(destination: destination, onBytes: onBytes)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite _: Int64) {
        onBytes(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            failure = EngineError.failed("HTTP \(status) downloading \(destination.lastPathComponent)")
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            failure = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error ?? failure {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}

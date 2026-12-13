import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ LiveSocket：Live 会话需要的最小 WebSocket 能力                       │
// │                                                                  │
// │   send(文本帧) · receive(文本或二进制帧 → 字符串) · close             │
// │   关闭 / 断网时 receive 抛 CloudError（关闭码 + 原因经 GeminiErrors）  │
// │                                                                  │
// │ 真实实现包 URLSessionWebSocketTask；测试换成脚本化的假 socket。        │
// └──────────────────────────────────────────────────────────────────┘

public protocol LiveSocket: AnyObject, Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close()
}

public typealias LiveSocketFactory = @Sendable (URLRequest) -> any LiveSocket

public final class URLSessionLiveSocket: LiveSocket, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    public static let make: LiveSocketFactory = { URLSessionLiveSocket($0) }

    public init(_ request: URLRequest) {
        task = URLSession.shared.webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1024 * 1024
        task.resume()
    }

    public func send(_ text: String) async throws {
        do { try await task.send(.string(text)) } catch { throw closed(error) }
    }

    public func receive() async throws -> String {
        let message: URLSessionWebSocketTask.Message
        do { message = try await task.receive() } catch { throw closed(error) }
        switch message {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: return ""
        }
    }

    public func close() {
        task.cancel(with: .normalClosure, reason: nil)
    }

    /// 服务端关闭时带关闭码与原因（如 1011 + "prepayment credits are depleted"）；否则按网络错误处理。
    private func closed(_ error: Error) -> Error {
        if error is CancellationError { return error }
        let code = task.closeCode.rawValue
        guard code != 0 else { return GeminiErrors.map(error) }
        let reason = task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
        return GeminiErrors.map(closeCode: code, reason: reason)
    }
}

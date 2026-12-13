import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ GeminiHTTP：REST 这一层（只依赖 Foundation）                        │
// │                                                                  │
// │   request ─► transport ─► 2xx ─► Data                             │
// │                       └─► 其它 ─► GeminiErrors.map ─► CloudError    │
// │   upload  ─► Files API 两步可恢复上传 ─► file uri                    │
// │   Key 只放请求头 x-goog-api-key，不进 URL、不进日志。                 │
// │                                                                  │
// │ 服务端有两种错误体，map 都认：                                       │
// │   Google RPC：{"error":{"code":400,"status":"INVALID_ARGUMENT",     │
// │               "details":[{"reason":"API_KEY_INVALID"}]}}（可能包在数组里）│
// │   Interactions：{"error":{"code":"payment_required","message":…}}  │
// └──────────────────────────────────────────────────────────────────┘

/// 发一个请求、拿回响应体与状态；测试里换成假的。
public typealias GeminiTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

public enum GeminiTransports {
    public static let urlSession: GeminiTransport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CloudError.badResponse }
        return (data, http)
    }
}

struct GeminiHTTP: Sendable {
    let base: URL
    let key: String
    let transport: GeminiTransport

    // ─── 基本请求 ──────────────────────────────────────────────────

    func request(_ path: String, method: String = "GET", json: Data? = nil,
                 headers: [String: String] = [:], timeout: TimeInterval = 60) -> URLRequest {
        var request = URLRequest(url: base.appending(path: path), timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        if json != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.httpBody = json
        return request
    }

    /// 发出请求；非 2xx、网络错误一律变成 CloudError。
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, HTTPURLResponse)
        do {
            (data, response) = try await transport(request)
        } catch {
            throw GeminiErrors.map(error)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw GeminiErrors.map(status: response.statusCode, body: data,
                                   retryAfter: response.value(forHTTPHeaderField: "Retry-After"))
        }
        return (data, response)
    }

    func json(_ path: String, method: String = "GET", body: [String: Any]? = nil,
              timeout: TimeInterval = 60) async throws -> [String: Any] {
        let payload = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        let (data, _) = try await send(request(path, method: method, json: payload, timeout: timeout))
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CloudError.badResponse
        }
        return object
    }

    // ─── Files API ─────────────────────────────────────────────────

    /// 两步可恢复上传：start 拿上传地址 → upload, finalize。返回 (uri, name)。
    func upload(_ data: Data, mimeType: String, name: String) async throws -> (uri: String, name: String) {
        let start = request("upload/v1beta/files", method: "POST",
                            json: try JSONSerialization.data(withJSONObject: ["file": ["display_name": name]]),
                            headers: ["X-Goog-Upload-Protocol": "resumable", "X-Goog-Upload-Command": "start",
                                      "X-Goog-Upload-Header-Content-Length": "\(data.count)",
                                      "X-Goog-Upload-Header-Content-Type": mimeType])
        let (_, started) = try await send(start)
        guard let target = started.value(forHTTPHeaderField: "X-Goog-Upload-URL").flatMap(URL.init(string:)) else {
            throw CloudError.badResponse
        }
        var put = URLRequest(url: target, timeoutInterval: 600)
        put.httpMethod = "POST"
        put.setValue("0", forHTTPHeaderField: "X-Goog-Upload-Offset")
        put.setValue("upload, finalize", forHTTPHeaderField: "X-Goog-Upload-Command")
        put.httpBody = data
        let (body, _) = try await send(put)
        let file = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["file"] as? [String: Any]
        guard let uri = file?["uri"] as? String, let fileName = file?["name"] as? String else { throw CloudError.badResponse }
        return (uri, fileName)
    }

    /// 用完即删（服务端 48 小时后也会自动删）；失败忽略。
    func deleteFile(_ name: String) async {
        _ = try? await send(request("v1beta/\(name)", method: "DELETE"))
    }
}

// ─── 错误映射 ──────────────────────────────────────────────────────

enum GeminiErrors {
    static func map(_ error: Error) -> Error {
        if let cloud = error as? CloudError { return cloud }
        guard let url = error as? URLError else { return error }
        switch url.code {
        case .cancelled: return CancellationError()
        case .timedOut: return CloudError.timeout
        default: return CloudError.network
        }
    }

    /// HTTP 状态 + 错误体 → CloudError。
    static func map(status: Int, body: Data, retryAfter: String? = nil) -> CloudError {
        let info = ErrorBody(body)
        if let known = classify(info) { return known }
        switch status {
        case 401: return .invalidKey
        case 402: return .paymentRequired
        case 403: return .permissionDenied
        case 404: return .modelUnavailable
        case 408, 504: return .timeout
        case 413: return .audioTooLong
        case 429: return .rateLimited(retryAfter: retryAfter.flatMap(Double.init) ?? info.retryDelay)
        case 500...: return .server(status: status)
        default: return .rejected(status: status, code: info.code ?? info.status ?? "")
        }
    }

    /// 只看错误体就能确定的原因（与 HTTP 状态无关）。
    static func classify(_ info: ErrorBody) -> CloudError? {
        let reasons = Set(info.reasons)
        let message = info.message.lowercased()
        if reasons.contains("API_KEY_INVALID") || info.code == "authentication" { return .invalidKey }
        if message.contains("location is not supported") { return .regionUnavailable }
        if info.code == "payment_required" || message.contains("prepayment credits") { return .paymentRequired }
        if reasons.contains("SERVICE_DISABLED") { return .serviceDisabled }
        if info.code == "model_not_found" { return .modelUnavailable }
        return nil
    }

    /// WebSocket 关闭（Live）：原因文字与 HTTP 错误体同一套判断。
    static func map(closeCode: Int, reason: String) -> CloudError {
        classify(ErrorBody(message: reason)) ?? .disconnected(code: closeCode)
    }
}

/// 两种错误体的公共视图。
struct ErrorBody {
    var code: String?
    var status: String?
    var message = ""
    var reasons: [String] = []
    var retryDelay: Double?

    init(message: String) { self.message = message }

    init(_ data: Data) {
        let root = try? JSONSerialization.jsonObject(with: data)
        let object = (root as? [[String: Any]])?.first ?? root as? [String: Any]
        guard let error = object?["error"] as? [String: Any] else { return }
        code = error["code"] as? String
        status = error["status"] as? String
        message = error["message"] as? String ?? ""
        let details = error["details"] as? [[String: Any]] ?? []
        reasons = details.compactMap { $0["reason"] as? String }
        retryDelay = details.compactMap { ($0["retryDelay"] as? String).flatMap(Duration.seconds) }.first
    }
}

extension Duration {
    /// "40s" / "0.100s" → 秒。
    static func seconds(_ text: String) -> Double? {
        Double(text.hasSuffix("s") ? String(text.dropLast()) : text)
    }
}

// ─── 音频编码 ──────────────────────────────────────────────────────

enum PCM {
    /// Float[-1,1] → 16-bit 小端 PCM。
    static func int16(_ samples: [Float]) -> Data {
        let pcm = samples.map { Int16(max(-1, min(1, $0)) * Float(Int16.max)) }
        return pcm.withUnsafeBytes { Data($0) }
    }

    /// 单声道 16-bit WAV（44 字节头 + PCM）。
    static func wav(_ samples: [Float], rate: Int = axSampleRate) -> Data {
        let body = int16(samples)
        var data = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        data.append(Data("RIFF".utf8)); put(UInt32(36 + body.count))
        data.append(Data("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(Data("data".utf8)); put(UInt32(body.count))
        return data + body
    }

    static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }
}

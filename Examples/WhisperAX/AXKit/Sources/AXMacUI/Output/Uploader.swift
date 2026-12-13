import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ Uploader：转写完成后把「文本」与「音频」推送到用户配置的接收端。       │
// │                                                                  │
// │   Job + Endpoints ──► run() ──┬─► text   POST application/json   │
// │                               └─► audio  POST multipart (WAV)    │
// │                                    │                             │
// │                                    ▼                             │
// │                              UploadReport（存进 Record）          │
// │                                                                  │
// │ 线协议与旧版 WhisperAX/Upload/TranscriptUploader 完全一致：         │
// │   文本 {"text","source","language","duration","createdAt"}        │
// │   音频 multipart 字段 audio_file（16kHz/单声道/16-bit WAV）+ source │
// └──────────────────────────────────────────────────────────────────┘

enum Uploader {
    /// 触发上传的场景，随文本一起发送，便于服务端区分来源。
    enum Source: String, Sendable {
        case file           // 选择文件转写完成
        case recording      // 录音结束后整段转写完成
        case stream         // 实时流式转写停止（Mac 新界面不再单独使用）
    }

    struct Job: Sendable {
        var source: Source
        var text: String
        var language: String
        /// 秒；取记录时长，不从采样推算（未保留音频时采样为空）。
        var duration: Double
        var samples: [Float]
        var sampleRate = axSampleRate
    }

    /// 两个通道的地址；nil 表示该通道未开启。
    struct Endpoints: Equatable, Sendable {
        var text: URL?
        var audio: URL?

        var isEmpty: Bool { text == nil && audio == nil }

        /// 从设置项读取（AppStorage 键与旧版相同）。
        static func current(_ defaults: UserDefaults = .standard) -> Endpoints {
            Endpoints(
                text: endpoint(defaults.bool(forKey: Prefs.enableTextUpload), defaults.string(forKey: Prefs.textUploadURL)),
                audio: endpoint(defaults.bool(forKey: Prefs.enableAudioUpload), defaults.string(forKey: Prefs.audioUploadURL))
            )
        }
    }

    // ─── 入口 ──────────────────────────────────────────────────────

    /// 依次执行已开启的通道；一个都没开时返回 nil。
    /// 音频通道开着却没有采样（关闭了「保留原始音频」后重试）→ 该通道明确记为失败，不发空 WAV。
    static func run(_ job: Job, to endpoints: Endpoints, session: URLSession = .shared) async -> UploadReport? {
        let plan: [(UploadReport.Channel.Kind, URL?, () -> URLRequestBody)] = [
            (.text, endpoints.text, { textRequest(job) }),
            (.audio, endpoints.audio, { audioRequest(job) }),
        ]
        var channels: [UploadReport.Channel] = []
        for (kind, url, build) in plan {
            guard let url else { continue }
            let missing = kind == .audio && job.samples.isEmpty
            channels.append(missing ? Self.audioNotKept : await send(kind, build(), to: url, session: session))
        }
        return channels.isEmpty ? nil : UploadReport(channels: channels)
    }

    /// 设置项 → URL：通道关闭、地址为空或没有 scheme → nil。
    static func endpoint(_ enabled: Bool, _ raw: String?) -> URL? {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return enabled ? URL(string: trimmed).flatMap { $0.scheme == nil ? nil : $0 } : nil
    }

    // ─── 请求体（纯函数，可单测）────────────────────────────────────

    struct URLRequestBody: Sendable {
        var contentType: String
        var body: Data
    }

    static func textRequest(_ job: Job, now: Date = Date()) -> URLRequestBody {
        let payload: [String: String] = [
            "text": job.text,
            "source": job.source.rawValue,
            "language": job.language,
            "duration": String(format: "%.2f", job.duration),
            "createdAt": ISO8601DateFormatter().string(from: now),
        ]
        let body = (try? JSONEncoder().encode(payload)) ?? Data()
        return URLRequestBody(contentType: "application/json", body: body)
    }

    static func audioRequest(_ job: Job, now: Date = Date(), boundary: String = "WhisperAX-\(UUID().uuidString)") -> URLRequestBody {
        let name = "whisperax-\(job.source.rawValue)-\(Int(now.timeIntervalSince1970)).wav"
        var body = Data()
        body.appendField("source", job.source.rawValue, boundary: boundary)
        body.appendFile("audio_file", name, "audio/wav", Wav.encode(job.samples, sampleRate: job.sampleRate), boundary: boundary)
        body.appendASCII("--\(boundary)--\r\n")
        return URLRequestBody(contentType: "multipart/form-data; boundary=\(boundary)", body: body)
    }

    static var audioNotKept: UploadReport.Channel {
        .init(kind: .audio, ok: false, detail: L("Original audio isn't kept"))
    }

    // ─── 网络 ──────────────────────────────────────────────────────

    private static func send(_ kind: UploadReport.Channel.Kind, _ payload: URLRequestBody, to url: URL,
                             session: URLSession) async -> UploadReport.Channel {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue(payload.contentType, forHTTPHeaderField: "Content-Type")
        do {
            let (_, response) = try await session.upload(for: request, from: payload.body)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            return .init(kind: kind, ok: (200..<300).contains(code), detail: "HTTP \(code)")
        } catch {
            return .init(kind: kind, ok: false, detail: error.localizedDescription)
        }
    }
}

// ─── multipart 构造 ────────────────────────────────────────────────

private extension Data {
    mutating func appendField(_ name: String, _ value: String, boundary: String) {
        appendASCII("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
    }

    mutating func appendFile(_ name: String, _ filename: String, _ mime: String, _ content: Data, boundary: String) {
        appendASCII("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n")
        appendASCII("Content-Type: \(mime)\r\n\r\n")
        append(content)
        appendASCII("\r\n")
    }
}

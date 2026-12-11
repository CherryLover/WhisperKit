//  For licensing see accompanying LICENSE.md file.
//  Copyright © 2024 Argmax, Inc. All rights reserved.

import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ TranscriptUploader                                               │
// │ 转写完成后把「文本」与「音频」推送到用户配置的接收端。              │
// │                                                                  │
// │   Job ──► run() ──┬─► postText   POST application/json           │
// │                   └─► postAudio  POST multipart/form-data (WAV)  │
// │                                                                  │
// │ 纯数据进、状态字符串出；不持有任何 UI 状态，View 只负责组装 Job。  │
// └──────────────────────────────────────────────────────────────────┘

enum TranscriptUploader {
    /// 触发上传的场景，随文本一起发送，便于服务端区分来源。
    enum Source: String, Sendable {
        case file           // 选择文件转写完成
        case recording      // 录音结束后整段转写完成
        case stream         // 实时流式转写停止
    }

    /// 一次上传任务。url 为 nil 表示该通道未开启。
    struct Job: Sendable {
        var source: Source
        var text: String
        var language: String
        var samples: [Float]
        var sampleRate: Int
        var textURL: URL?
        var audioURL: URL?
    }

    // ─── 入口 ──────────────────────────────────────────────────────

    /// 依次执行已开启的通道，返回一行可直接展示给用户的结果。
    static func run(_ job: Job) async -> String {
        var results: [String] = []
        if let url = job.textURL {
            results.append(await outcome("Text") { try await postText(job, to: url) })
        }
        if let url = job.audioURL {
            results.append(await outcome("Audio") { try await postAudio(job, to: url) })
        }
        return results.joined(separator: "  ·  ")
    }

    /// 把设置项解析成 URL：通道关闭或地址为空 → nil。
    static func endpoint(_ enabled: Bool, _ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return enabled ? URL(string: trimmed).flatMap { $0.scheme == nil ? nil : $0 } : nil
    }

    // ─── 通道 ──────────────────────────────────────────────────────

    /// 文本：保留旧版 `text` 字段，向后兼容；附带来源与元数据。
    static func postText(_ job: Job, to url: URL) async throws -> Int {
        let payload: [String: String] = [
            "text": job.text,
            "source": job.source.rawValue,
            "language": job.language,
            "duration": String(format: "%.2f", Double(job.samples.count) / Double(job.sampleRate)),
            "createdAt": ISO8601DateFormatter().string(from: Date()),
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await send(request, body: JSONEncoder().encode(payload))
    }

    /// 音频：16-bit PCM WAV，字段名沿用旧版 `audio_file`。
    static func postAudio(_ job: Job, to url: URL) async throws -> Int {
        let boundary = "WhisperAX-\(UUID().uuidString)"
        let name = "whisperax-\(job.source.rawValue)-\(Int(Date().timeIntervalSince1970)).wav"
        var body = Data()
        body.appendField("source", job.source.rawValue, boundary: boundary)
        body.appendFile("audio_file", name, "audio/wav", wav(job.samples, sampleRate: job.sampleRate), boundary: boundary)
        body.append("--\(boundary)--\r\n")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        return try await send(request, body: body)
    }

    // ─── 基础设施 ──────────────────────────────────────────────────

    private static func send(_ request: URLRequest, body: Data) async throws -> Int {
        let (_, response) = try await URLSession.shared.upload(for: request, from: body)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    private static func outcome(_ label: String, _ op: () async throws -> Int) async -> String {
        do {
            let code = try await op()
            return (200..<300).contains(code) ? "\(label) ✓ \(code)" : "\(label) ✗ HTTP \(code)"
        } catch {
            return "\(label) ✗ \(error.localizedDescription)"
        }
    }

    /// Float[-1, 1] 采样 → 单声道 16-bit PCM WAV。
    static func wav(_ samples: [Float], sampleRate: Int) -> Data {
        let pcm = samples.map { Int16(max(-1, min(1, $0)) * Float(Int16.max)) }
        let dataSize = UInt32(pcm.count * 2)
        var data = Data()
        data.append("RIFF")
        data.appendLE(36 + dataSize)
        data.append("WAVEfmt ")
        data.appendLE(UInt32(16))                  // fmt chunk size
        data.appendLE(UInt16(1))                   // PCM
        data.appendLE(UInt16(1))                   // mono
        data.appendLE(UInt32(sampleRate))
        data.appendLE(UInt32(sampleRate * 2))      // byte rate
        data.appendLE(UInt16(2))                   // block align
        data.appendLE(UInt16(16))                  // bits per sample
        data.append("data")
        data.appendLE(dataSize)
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }   // Apple 平台均为小端
        return data
    }
}

// ─── Data 构造辅助 ───────────────────────────────────────────────────

private extension Data {
    mutating func append(_ string: String) {
        append(Data(string.utf8))
    }

    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func appendField(_ name: String, _ value: String, boundary: String) {
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
    }

    mutating func appendFile(_ name: String, _ filename: String, _ mime: String, _ content: Data, boundary: String) {
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n")
        append("Content-Type: \(mime)\r\n\r\n")
        append(content)
        append("\r\n")
    }
}

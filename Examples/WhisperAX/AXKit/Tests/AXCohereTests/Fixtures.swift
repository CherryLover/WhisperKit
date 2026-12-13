import AVFoundation
import XCTest

// ┌──────────────────────────────────────────────────────────────────┐
// │ Fixtures：测试共用的数据入口                                         │
// │                                                                  │
// │   reference.json  ── Python（mlx-audio 0.6.10）导出的对照数值与文本    │
// │   audio(url)      ── 任意格式音频 → 16 kHz 单声道 Float（AVFoundation） │
// │   repoAudio(name) ── 仓库根 Tests/WhisperKitTests/Resources 下的音频    │
// │   modelRoot       ── 权重目录（env ▸ App 沙盒 ▸ 默认）                 │
// └──────────────────────────────────────────────────────────────────┘

struct Reference: Decodable {
    struct Mel: Decodable {
        let shape: [Int]
        let length: Int
        let rows: [Int]
        let values: [[Float]]
        let mean: Float
        let absmean: Float
    }

    struct TokenCase: Decodable {
        let ids: [Int]
        let text: String
    }

    struct Run: Decodable {
        let text: String
        let rtf: Double
    }

    let N: Int
    let nodither: Mel
    let dither: Mel
    let filterbank_row10: [Float]
    let filterbank_sum: Float
    let tokenizer: [TokenCase]
    let transcripts: [String: Run]
}

enum Fixtures {
    /// 测试包内资源；缺文件（例如被 .gitignore 挡掉的音频）时跳过用例，而不是崩溃。
    static func resource(_ name: String) throws -> URL {
        guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Resources") else {
            throw XCTSkip("missing test resource Resources/\(name)")
        }
        return url
    }

    static let reference: Reference = {
        try! JSONDecoder().decode(Reference.self, from: Data(contentsOf: resource("reference.json")))
    }()

    /// 与 Python 端完全相同的合成信号（float32）。
    static func syntheticSignal() -> [Float] {
        (0 ..< reference.N).map { i in
            let n = Double(i)
            let tone = 0.5 * sin(2 * .pi * 440 * n / 16_000) + 0.25 * sin(2 * .pi * 1234.5 * n / 16_000 + 0.3)
            return Float(tone * min(1, n / 4_000))
        }
    }

    /// 权重根目录：AX_COHERE_ROOT ▸ App 沙盒里已装好的 ▸ 默认目录。
    static var modelRoot: URL? {
        if let path = ProcessInfo.processInfo.environment["AX_COHERE_ROOT"] { return URL(fileURLWithPath: path) }
        let sandbox = FileManager.default.homeDirectoryForCurrentUser.appending(
            path: "Library/Containers/com.argmax.whisperkit.WhisperAX/Data/Library/Application Support/WhisperAX/Models")
        return FileManager.default.fileExists(atPath: sandbox.path) ? sandbox : nil
    }

    static func repoAudio(_ name: String) -> URL {
        URL(filePath: #filePath)  // …/Examples/WhisperAX/AXKit/Tests/AXCohereTests/Fixtures.swift
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Tests/WhisperKitTests/Resources/\(name)")
    }

    /// 任意音频文件 → 16 kHz 单声道 Float。
    static func audio(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: source)
        let converter = AVAudioConverter(from: file.processingFormat, to: target)!
        let ratio = target.sampleRate / file.processingFormat.sampleRate
        let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(file.length) * ratio) + 1024)!
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            status.pointee = consumed ? .endOfStream : .haveData
            defer { consumed = true }
            return consumed ? nil : source
        }
        if let error { throw error }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }

    /// 字符错误率（编辑距离 / 参考长度）。
    static func cer(_ hypothesis: String, _ reference: String) -> Double {
        let (a, b) = (Array(hypothesis), Array(reference))
        var row = Array(0 ... b.count)
        for (i, ca) in a.enumerated() {
            var next = [i + 1]
            for (j, cb) in b.enumerated() {
                next.append(min(row[j + 1] + 1, next[j] + 1, row[j] + (ca == cb ? 0 : 1)))
            }
            row = next
        }
        return Double(row[b.count]) / Double(max(b.count, 1))
    }
}

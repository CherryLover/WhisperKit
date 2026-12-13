import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ Wav：Float[-1,1] ⇄ 单声道 16-bit PCM WAV                           │
// │                                                                  │
// │ 存档、导出、上传共用同一种格式（与旧版 TranscriptUploader 一致）。  │
// │ decode 只认本模块写出的格式：找到 data 块，按 Int16 小端读出。       │
// └──────────────────────────────────────────────────────────────────┘

enum Wav {
    static func encode(_ samples: [Float], sampleRate: Int = axSampleRate) -> Data {
        let pcm = samples.map { Int16(max(-1, min(1, $0)) * Float(Int16.max)) }
        let dataSize = UInt32(pcm.count * 2)
        var data = Data()
        data.appendASCII("RIFF")
        data.appendLE(36 + dataSize)
        data.appendASCII("WAVEfmt ")
        data.appendLE(UInt32(16))                  // fmt chunk size
        data.appendLE(UInt16(1))                   // PCM
        data.appendLE(UInt16(1))                   // mono
        data.appendLE(UInt32(sampleRate))
        data.appendLE(UInt32(sampleRate * 2))      // byte rate
        data.appendLE(UInt16(2))                   // block align
        data.appendLE(UInt16(16))                  // bits per sample
        data.appendASCII("data")
        data.appendLE(dataSize)
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }   // Apple 平台均为小端
        return data
    }

    static func decode(_ data: Data) -> [Float] {
        guard let range = data.range(of: Data("data".utf8)), range.upperBound + 4 <= data.count else { return [] }
        let body = data[(range.upperBound + 4)...]
        return body.withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float($0) / Float(Int16.max) }
        }
    }
}

extension Data {
    mutating func appendASCII(_ string: String) {
        append(Data(string.utf8))
    }

    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}

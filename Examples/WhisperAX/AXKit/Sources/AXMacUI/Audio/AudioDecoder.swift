import AVFoundation
import AXEngine
import Foundation
import UniformTypeIdentifiers

// ┌──────────────────────────────────────────────────────────────────┐
// │ AudioDecoder：任意音频 / 视频文件 ──► 16kHz 单声道 Float            │
// │                                                                  │
// │ 一条路径通吃：AVAssetReader 取第一条音轨，让系统直接重采样输出       │
// │ LinearPCM Float32 —— m4a / mp3 / wav / mov / mp4 没有分支。         │
// └──────────────────────────────────────────────────────────────────┘

enum AudioDecoder {
    /// 拖放 / 打开面板可接受的类型。
    static let acceptedTypes: [UTType] = [.audio, .movie, .audiovisualContent]

    static func decode(_ url: URL) async throws -> [Float] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw EngineError.failed(L("This file has no audio track"))
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? EngineError.failed("Cannot read file") }
        return try drain(output, reader: reader)
    }

    private static let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: axSampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]

    private static func drain(_ output: AVAssetReaderTrackOutput, reader: AVAssetReader) throws -> [Float] {
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            samples += floats(in: buffer)
        }
        if reader.status == .failed { throw reader.error ?? EngineError.failed("Decode failed") }
        return samples
    }

    private static func floats(in buffer: CMSampleBuffer) -> [Float] {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return [] }
        let length = CMBlockBufferGetDataLength(block)
        var out = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
        out.withUnsafeMutableBytes { raw in
            _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }
        return out
    }
}

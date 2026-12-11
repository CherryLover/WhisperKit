import AVFoundation
import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ AudioCapture：麦克风 ──► 16kHz 单声道 Float                         │
// │                                                                  │
// │   AVAudioEngine.inputNode ──tap(原生格式)──► AVAudioConverter      │
// │                                              │                   │
// │                                  onChunk(采样, 电平) ◄─┘          │
// │                                                                  │
// │ 每次 start 都新建引擎：切换麦克风 = stop + start，没有别的路径。      │
// └──────────────────────────────────────────────────────────────────┘

final class AudioCapture: @unchecked Sendable {
    typealias Chunk = @Sendable (_ samples: [Float], _ level: Float) -> Void

    private var engine: AVAudioEngine?
    private let onChunk: Chunk

    init(onChunk: @escaping Chunk) {
        self.onChunk = onChunk
    }

    static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }

    func start(device: InputDevice?) throws {
        stop()
        let engine = AVAudioEngine()
        if let device { try engine.inputNode.auAudioUnit.setDeviceID(device.id) }
        let input = engine.inputNode.outputFormat(forBus: 0)
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(axSampleRate),
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: target) else {
            throw EngineError.failed("Unsupported input format")
        }
        let onChunk = onChunk
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: input) { buffer, _ in
            let samples = Self.convert(buffer, with: converter, to: target)
            onChunk(samples, Self.level(samples))
        }
        try engine.start()
        self.engine = engine
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    // ─── 采样处理 ──────────────────────────────────────────────────

    private static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter,
                                to format: AVAudioFormat) -> [Float] {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return [] }
        var fed = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = fed ? .noDataNow : .haveData
            defer { fed = true }
            return fed ? nil : buffer
        }
        guard let data = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
    }

    /// RMS 电平，映射到 0...1，供波形显示。
    private static func level(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))
        return min(1, rms * 8)
    }
}

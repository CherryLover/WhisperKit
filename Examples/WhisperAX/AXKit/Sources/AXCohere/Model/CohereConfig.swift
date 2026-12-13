import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ CohereConfig：config.json 的最小映射（cohere_asr_v2）               │
// │                                                                  │
// │   encoder_config ──► Conformer 维度 / 下采样                        │
// │   decoder_config ──► Transformer 维度 / GQA                        │
// │   quantization   ──► mlx-community 量化参数（可缺省 = 未量化）        │
// │                                                                  │
// │ 只解码推理需要的字段，其余（对齐头等）一概忽略。                       │
// └──────────────────────────────────────────────────────────────────┘

struct CohereConfig: Decodable {
    struct Rope: Decodable { let ropeTheta: Float }

    struct Encoder: Decodable {
        let hiddenSize: Int
        let numHiddenLayers: Int
        let numAttentionHeads: Int
        let intermediateSize: Int
        let rmsNormEps: Float
        let ropeParameters: Rope
        let mlpBias: Bool
        let convolutionBias: Bool
        let convKernelSize: Int
        let subsamplingFactor: Int
        let subsamplingConvChannels: Int
        let subsamplingConvKernelSize: Int
        let subsamplingConvStride: Int
        let numMelBins: Int
    }

    struct Decoder: Decodable {
        let vocabSize: Int
        let hiddenSize: Int
        let numHiddenLayers: Int
        let numAttentionHeads: Int
        let numKeyValueHeads: Int
        let headDim: Int
        let intermediateSize: Int
        let rmsNormEps: Float
        let ropeParameters: Rope
        let maxPositionEmbeddings: Int
        let encoderHiddenSize: Int
    }

    struct Quantization: Decodable {
        let groupSize: Int
        let bits: Int
    }

    let encoderConfig: Encoder
    let decoderConfig: Decoder
    let eosTokenId: Int
    let decoderStartTokenId: Int
    let quantization: Quantization?

    static func load(_ url: URL) throws -> CohereConfig {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(CohereConfig.self, from: Data(contentsOf: url))
    }
}

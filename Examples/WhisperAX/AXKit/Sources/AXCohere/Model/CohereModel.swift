import Foundation
import MLX
import MLXNN

// ┌──────────────────────────────────────────────────────────────────┐
// │ CohereModel：一个 ≤35 s 音频块 → 文本                               │
// │                                                                  │
// │   samples ─MelFrontend─► mel ─Encoder─► 记忆 ─Decoder(贪心)─► ids   │
// │                                                 └─Tokenizer─► 文本 │
// │                                                                  │
// │ 提示词：▁ <|startofcontext|> <|startoftranscript|> <|pnc|>          │
// │         <|verbatim|> <|lang|>                                     │
// │ 语言槽就是第一步「受约束的解码」：指定语言则直接填入；                    │
// │ 自动检测则取 14 个语言 token 中 logit 最大者 —— 同一条路径，             │
// │ 之后的解码永远带着一个确定的语言，没有 unklang 特例。                    │
// └──────────────────────────────────────────────────────────────────┘

/// 只装权重的根模块：键名 = safetensors 去掉 "model." 前缀。
final class CohereNetwork: Module {
    @ModuleInfo var encoder: ConformerEncoder
    @ModuleInfo var decoder: TransformerDecoder

    init(_ config: CohereConfig) {
        _encoder.wrappedValue = ConformerEncoder(config.encoderConfig)
        _decoder.wrappedValue = TransformerDecoder(config.decoderConfig)
    }
}

struct ChunkResult {
    let text: String
    let language: String
}

final class CohereModel {
    static let languages = ["ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"]
    static let maxNewTokens = 1024

    let config: CohereConfig
    let network: CohereNetwork
    let tokenizer: CohereTokenizer
    var frontend = MelFrontend()
    private let prefix: [Int]
    private let languageTokens: [String: Int]

    init(directory: URL) throws {
        config = try CohereConfig.load(directory.appending(path: "config.json"))
        tokenizer = try CohereTokenizer(url: directory.appending(path: "tokenizer.json"))
        network = CohereNetwork(config)
        try Self.loadWeights(into: network, config: config, url: directory.appending(path: "model.safetensors"))
        prefix = try Self.prefix(config, tokenizer)
        languageTokens = try Self.languageTokens(tokenizer)
    }

    /// 识别一个音频块；language 为 nil 时由模型自己选。
    func transcribe(_ samples: [Float], language: String?) -> ChunkResult {
        let (features, length) = frontend(samples)
        let dtype = network.encoder.outNorm.weight.dtype  // 计算精度跟随权重（bf16）
        let (encoded, valid) = network.encoder(features.asType(dtype), length: length)
        let session = network.decoder.session(encoded: encoded, valid: valid)
        let chosen = pickLanguage(session.feed(prefix), forced: language)
        let budget = min(Self.maxNewTokens, config.decoderConfig.maxPositionEmbeddings - prefix.count - 1)
        let ids = greedy(session, first: languageTokens[chosen]!, budget: budget)
        return ChunkResult(text: tokenizer.decode(ids).trimmingCharacters(in: .whitespaces), language: chosen)
    }

    private func pickLanguage(_ logits: MLXArray, forced: String?) -> String {
        if let forced, languageTokens[forced] != nil { return forced }
        let ids = Self.languages.map { Int32(languageTokens[$0]!) }
        let best = argMax(logits[MLXArray(ids)]).item(Int.self)
        return Self.languages[best]
    }

    private func greedy(_ session: DecoderSession, first: Int, budget: Int) -> [Int] {
        var tokens: [Int] = []
        var next = first
        for _ in 0 ..< budget {
            next = argMax(session.feed([next])).item(Int.self)
            if next == config.eosTokenId { break }
            tokens.append(next)
        }
        return tokens
    }
}

// ─── 加载 ──────────────────────────────────────────────────────────

extension CohereModel {
    static func loadWeights(into network: CohereNetwork, config: CohereConfig, url: URL) throws {
        // 只要编码器/解码器；对齐头（word_*）留待以后。
        let weights = try loadArrays(url: url).reduce(into: [String: MLXArray]()) { acc, item in
            guard item.key.hasPrefix("model.") else { return }
            acc[String(item.key.dropFirst("model.".count))] = item.value
        }
        if let q = config.quantization {
            quantize(model: network, groupSize: q.groupSize, bits: q.bits) { path, _ in
                weights["\(path).scales"] != nil
            }
        }
        try network.update(parameters: ModuleParameters.unflattened(weights), verify: [.all])
        network.train(false)
        eval(network)
    }

    static func prefix(_ config: CohereConfig, _ tokenizer: CohereTokenizer) throws -> [Int] {
        let names = ["<|startofcontext|>", "<|startoftranscript|>", "<|pnc|>", "<|verbatim|>"]
        return try [config.decoderStartTokenId] + names.map { try token($0, tokenizer) }
    }

    static func languageTokens(_ tokenizer: CohereTokenizer) throws -> [String: Int] {
        try Dictionary(uniqueKeysWithValues: languages.map { ($0, try token("<|\($0)|>", tokenizer)) })
    }

    private static func token(_ name: String, _ tokenizer: CohereTokenizer) throws -> Int {
        guard let id = tokenizer.id(of: name) else { throw CohereError.missingToken(name) }
        return id
    }
}

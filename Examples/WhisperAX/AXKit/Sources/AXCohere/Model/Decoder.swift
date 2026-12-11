import MLX
import MLXNN

// ┌──────────────────────────────────────────────────────────────────┐
// │ Decoder：轻量 Transformer 解码器（GQA + RoPE + QK-norm）             │
// │                                                                  │
// │   tokens ─embed─► DecoderLayer × N ─norm─► embed.asLinear ─► logits │
// │   DecoderLayer：自注意力(KV 缓存) → 交叉注意力(编码记忆) → SwiGLU      │
// │                                                                  │
// │ DecoderSession 持有一次解码的全部可变状态：自注意力缓存 + 交叉 K/V。   │
// │ 交叉 K/V 在会话开始时一次算好，之后每步只算新 token。                 │
// └──────────────────────────────────────────────────────────────────┘

final class DecoderLayer: Module {
    @ModuleInfo(key: "self_attn") var selfAttention: Attention
    @ModuleInfo(key: "encoder_attn") var crossAttention: Attention
    @ModuleInfo var mlp: FeedForward
    @ModuleInfo(key: "input_layernorm") var selfNorm: RMSNorm
    @ModuleInfo(key: "post_attention_layernorm") var crossNorm: RMSNorm
    @ModuleInfo(key: "final_layernorm") var mlpNorm: RMSNorm

    init(_ c: CohereConfig.Decoder) {
        let (d, eps, hd) = (c.hiddenSize, c.rmsNormEps, c.headDim)
        _selfAttention.wrappedValue = Attention(AttentionShape(
            hidden: d, heads: c.numAttentionHeads, kvHeads: c.numKeyValueHeads, headDim: hd,
            eps: eps, ropeBase: c.ropeParameters.ropeTheta, outputBias: false))
        _crossAttention.wrappedValue = Attention(AttentionShape(
            hidden: d, heads: c.numAttentionHeads, kvHeads: c.numAttentionHeads, headDim: hd,
            eps: eps, ropeBase: nil, outputBias: false))
        _mlp.wrappedValue = FeedForward(hidden: d, intermediate: c.intermediateSize, bias: false)
        _selfNorm.wrappedValue = RMSNorm(dimensions: d, eps: eps)
        _crossNorm.wrappedValue = RMSNorm(dimensions: d, eps: eps)
        _mlpNorm.wrappedValue = RMSNorm(dimensions: d, eps: eps)
    }

    func callAsFunction(_ x: MLXArray, slot: DecoderSession.Slot, crossMask: MLXArray) -> MLXArray {
        var x = x + selfAttend(selfNorm(x), cache: slot.cache)
        let (k, v) = slot.cross
        x = x + crossAttention.attend(crossAttention.queries(crossNorm(x)), k, v, mask: .array(crossMask))
        return x + mlp(mlpNorm(x))
    }

    private func selfAttend(_ h: MLXArray, cache: KVCache) -> MLXArray {
        let offset = cache.offset
        let (k, v) = selfAttention.keysValues(h, offset: offset)
        let (keys, values) = cache.append(k, v)
        let mask: MLXFast.ScaledDotProductAttentionMaskMode = h.dim(1) > 1 ? .causal : .none
        return selfAttention.attend(selfAttention.queries(h, offset: offset), keys, values, mask: mask)
    }
}

// ─── 解码器 ────────────────────────────────────────────────────────

final class TransformerDecoder: Module {
    @ModuleInfo(key: "embed_tokens") var embedTokens: Embedding
    let layers: [DecoderLayer]
    @ModuleInfo var norm: RMSNorm
    /// 编码器维度 → 解码器维度的桥。
    @ModuleInfo var proj: Linear

    init(_ c: CohereConfig.Decoder) {
        _embedTokens.wrappedValue = Embedding(embeddingCount: c.vocabSize, dimensions: c.hiddenSize)
        layers = (0 ..< c.numHiddenLayers).map { _ in DecoderLayer(c) }
        _norm.wrappedValue = RMSNorm(dimensions: c.hiddenSize, eps: c.rmsNormEps)
        _proj.wrappedValue = Linear(c.encoderHiddenSize, c.hiddenSize, bias: false)
    }

    /// 为一段编码记忆开启一次解码会话。
    func session(encoded: MLXArray, valid: MLXArray) -> DecoderSession {
        let memory = proj(encoded)
        let slots = layers.map { DecoderSession.Slot(cache: KVCache(), cross: $0.crossAttention.keysValues(memory)) }
        return DecoderSession(decoder: self, slots: slots, crossMask: valid[.newAxis, .newAxis, .newAxis, 0...])
    }

    /// ids [1, T] → 最后一个位置的 logits [vocab]
    func logits(_ ids: MLXArray, session: DecoderSession) -> MLXArray {
        var x = embedTokens(ids)
        for (layer, slot) in zip(layers, session.slots) {
            x = layer(x, slot: slot, crossMask: session.crossMask)
        }
        return embedTokens.asLinear(norm(x[0..., -1, 0...]))[0]
    }
}

// ─── 解码会话 ──────────────────────────────────────────────────────

struct DecoderSession {
    struct Slot {
        let cache: KVCache
        let cross: (MLXArray, MLXArray)
    }

    let decoder: TransformerDecoder
    let slots: [Slot]
    let crossMask: MLXArray

    /// 喂入若干 token，返回下一个 token 的 logits [vocab]。
    func feed(_ tokens: [Int]) -> MLXArray {
        decoder.logits(MLXArray(tokens.map(Int32.init))[.newAxis], session: self)
    }
}

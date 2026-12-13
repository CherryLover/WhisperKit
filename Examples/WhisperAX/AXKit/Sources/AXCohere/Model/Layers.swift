import MLX
import MLXNN

// ┌──────────────────────────────────────────────────────────────────┐
// │ Layers：编码器与解码器共用的积木                                     │
// │                                                                  │
// │   FeedForward  SwiGLU：down(silu(gate(x)) * up(x))                │
// │   Attention    q/k/v/o + QK-RMSNorm + 可选 RoPE                    │
// │                 拆成 queries / keysValues / attend 三步，           │
// │                 自注意力、带缓存的自注意力、交叉注意力只是不同组合，    │
// │                 模块内部没有任何 if cross 分支。                     │
// │   KVCache      解码器自注意力的增量 K/V                              │
// └──────────────────────────────────────────────────────────────────┘

final class FeedForward: Module, UnaryLayer {
    @ModuleInfo(key: "gate_proj") var gateProj: Linear
    @ModuleInfo(key: "up_proj") var upProj: Linear
    @ModuleInfo(key: "down_proj") var downProj: Linear

    init(hidden: Int, intermediate: Int, bias: Bool) {
        _gateProj.wrappedValue = Linear(hidden, intermediate, bias: bias)
        _upProj.wrappedValue = Linear(hidden, intermediate, bias: bias)
        _downProj.wrappedValue = Linear(intermediate, hidden, bias: bias)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        downProj(silu(gateProj(x)) * upProj(x))
    }
}

// ─── 注意力 ────────────────────────────────────────────────────────

struct AttentionShape {
    let hidden: Int
    let heads: Int
    let kvHeads: Int
    let headDim: Int
    let eps: Float
    /// nil = 不加旋转位置编码（交叉注意力）。
    let ropeBase: Float?
    let outputBias: Bool
}

final class Attention: Module {
    let shape: AttentionShape

    @ModuleInfo(key: "q_proj") var qProj: Linear
    @ModuleInfo(key: "k_proj") var kProj: Linear
    @ModuleInfo(key: "v_proj") var vProj: Linear
    @ModuleInfo(key: "o_proj") var oProj: Linear
    @ModuleInfo(key: "q_norm") var qNorm: RMSNorm
    @ModuleInfo(key: "k_norm") var kNorm: RMSNorm

    init(_ s: AttentionShape) {
        shape = s
        _qProj.wrappedValue = Linear(s.hidden, s.heads * s.headDim, bias: false)
        _kProj.wrappedValue = Linear(s.hidden, s.kvHeads * s.headDim, bias: false)
        _vProj.wrappedValue = Linear(s.hidden, s.kvHeads * s.headDim, bias: false)
        _oProj.wrappedValue = Linear(s.heads * s.headDim, s.hidden, bias: s.outputBias)
        _qNorm.wrappedValue = RMSNorm(dimensions: s.headDim, eps: s.eps)
        _kNorm.wrappedValue = RMSNorm(dimensions: s.headDim, eps: s.eps)
    }

    /// [B, T, D] → [B, H, T, hd]
    func queries(_ x: MLXArray, offset: Int = 0) -> MLXArray {
        rope(heads(qNorm(split(qProj(x), shape.heads))), offset: offset)
    }

    /// [B, S, D] → ([B, Hkv, S, hd], [B, Hkv, S, hd])
    func keysValues(_ x: MLXArray, offset: Int = 0) -> (MLXArray, MLXArray) {
        let k = rope(heads(kNorm(split(kProj(x), shape.kvHeads))), offset: offset)
        let v = heads(split(vProj(x), shape.kvHeads))
        return (k, v)
    }

    func attend(
        _ q: MLXArray, _ k: MLXArray, _ v: MLXArray,
        mask: MLXFast.ScaledDotProductAttentionMaskMode
    ) -> MLXArray {
        let scale = 1 / Float(shape.headDim).squareRoot()
        let y = MLXFast.scaledDotProductAttention(
            queries: q, keys: k, values: v, scale: scale, mask: mask)
        let (b, t) = (q.dim(0), q.dim(2))
        return oProj(y.transposed(0, 2, 1, 3).reshaped(b, t, -1))
    }

    private func split(_ x: MLXArray, _ count: Int) -> MLXArray {
        x.reshaped(x.dim(0), x.dim(1), count, shape.headDim)
    }

    private func heads(_ x: MLXArray) -> MLXArray { x.transposed(0, 2, 1, 3) }

    private func rope(_ x: MLXArray, offset: Int) -> MLXArray {
        guard let base = shape.ropeBase else { return x }
        return MLXFast.RoPE(
            x, dimensions: shape.headDim, traditional: false, base: base, scale: 1, offset: offset)
    }
}

// ─── 增量 K/V 缓存 ─────────────────────────────────────────────────

final class KVCache {
    private var keys: MLXArray?
    private var values: MLXArray?

    var offset: Int { keys?.dim(2) ?? 0 }

    func append(_ k: MLXArray, _ v: MLXArray) -> (MLXArray, MLXArray) {
        let k = keys.map { concatenated([$0, k], axis: 2) } ?? k
        let v = values.map { concatenated([$0, v], axis: 2) } ?? v
        (keys, values) = (k, v)
        return (k, v)
    }
}

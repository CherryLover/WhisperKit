import MLX
import MLXNN

// ┌──────────────────────────────────────────────────────────────────┐
// │ Encoder：FastConformer 风格编码器                                   │
// │                                                                  │
// │   mel [1, T, 128]                                                │
// │     └─ Subsampler  3 级 stride-2 卷积（8×）→ Linear → [1, T/8, D]   │
// │     └─ ConformerLayer × N                                        │
// │          ½FFN → MHSA(RoPE, QK-norm) → Conv(GLU, DW, BN) → ½FFN    │
// │     └─ out_norm (RMSNorm)                                        │
// │                                                                  │
// │ 批大小恒为 1：有效长度是一个 Int，掩码 = arange(T) < length。         │
// │ 权重键名与 mlx-community 转换后的 safetensors 一一对应。              │
// └──────────────────────────────────────────────────────────────────┘

/// 前 `length` 帧为 true 的时间掩码，形状 [T]。
func validMask(frames: Int, length: Int) -> MLXArray {
    MLXArray.arange(frames) .< MLXArray(Int32(length))
}

// ─── 下采样 ────────────────────────────────────────────────────────

final class Subsampler: Module {
    /// 与权重键 layers.N 对齐：[conv, silu, dw, pw, silu, dw, pw, silu]。
    /// 每遇到一个 SiLU 就是一级下采样的结束。
    let layers: [UnaryLayer]
    @ModuleInfo var linear: Linear
    let stride: Int

    init(_ c: CohereConfig.Encoder) {
        let (k, s, d) = (c.subsamplingConvKernelSize, c.subsamplingConvStride, c.subsamplingConvChannels)
        let levels = c.subsamplingFactor.trailingZeroBitCount  // 每级 stride 2，factor = 2^levels
        var stack: [UnaryLayer] = [
            Conv2d(inputChannels: 1, outputChannels: d, kernelSize: .init(k), stride: .init(s), padding: .init(k / 2)),
            SiLU(),
        ]
        for _ in 1 ..< levels {
            stack += [
                Conv2d(inputChannels: d, outputChannels: d, kernelSize: .init(k), stride: .init(s),
                       padding: .init(k / 2), groups: d),
                Conv2d(inputChannels: d, outputChannels: d, kernelSize: 1),
                SiLU(),
            ]
        }
        layers = stack
        stride = s
        let freq = c.numMelBins / c.subsamplingFactor
        _linear.wrappedValue = Linear(d * freq, c.hiddenSize)
    }

    /// [1, T, F] → ([1, T', D], 有效长度)
    func callAsFunction(_ features: MLXArray, length: Int) -> (MLXArray, Int) {
        var x = features.expandedDimensions(axis: -1)  // NHWC：H=时间，W=频率
        var length = length
        for layer in layers {
            x = layer(x)
            guard layer is SiLU else { continue }
            length = (length - 1) / stride + 1
            x = x * validMask(frames: x.dim(1), length: length)[.newAxis, 0..., .newAxis, .newAxis].asType(x.dtype)
        }
        // 与 PyTorch 的通道优先展平一致：[B, T, F, C] → [B, T, C·F]
        let (b, t) = (x.dim(0), x.dim(1))
        return (linear(x.transposed(0, 1, 3, 2).reshaped(b, t, -1)), length)
    }
}

// ─── 卷积模块 ──────────────────────────────────────────────────────

final class ConformerConv: Module {
    @ModuleInfo(key: "pointwise_conv1") var pointwise1: Conv1d
    @ModuleInfo(key: "depthwise_conv") var depthwise: Conv1d
    @ModuleInfo var norm: BatchNorm
    @ModuleInfo(key: "pointwise_conv2") var pointwise2: Conv1d

    init(_ c: CohereConfig.Encoder) {
        let (d, k, bias) = (c.hiddenSize, c.convKernelSize, c.convolutionBias)
        _pointwise1.wrappedValue = Conv1d(inputChannels: d, outputChannels: 2 * d, kernelSize: 1, bias: bias)
        _depthwise.wrappedValue = Conv1d(
            inputChannels: d, outputChannels: d, kernelSize: k, padding: k / 2, groups: d, bias: bias)
        _norm.wrappedValue = BatchNorm(featureCount: d, eps: 1e-5)
        _pointwise2.wrappedValue = Conv1d(inputChannels: d, outputChannels: d, kernelSize: 1, bias: bias)
    }

    func callAsFunction(_ x: MLXArray, valid: MLXArray) -> MLXArray {
        let halves = pointwise1(x).split(parts: 2, axis: -1)
        let gated = halves[0] * sigmoid(halves[1]) * valid[.newAxis, 0..., .newAxis].asType(x.dtype)
        return pointwise2(silu(norm(depthwise(gated))))
    }
}

// ─── Conformer 层 ──────────────────────────────────────────────────

final class ConformerLayer: Module {
    @ModuleInfo(key: "feed_forward1") var ff1: FeedForward
    @ModuleInfo(key: "feed_forward2") var ff2: FeedForward
    @ModuleInfo(key: "self_attn") var attention: Attention
    @ModuleInfo var conv: ConformerConv
    @ModuleInfo(key: "norm_feed_forward1") var normFF1: RMSNorm
    @ModuleInfo(key: "norm_feed_forward2") var normFF2: RMSNorm
    @ModuleInfo(key: "norm_self_att") var normAttention: RMSNorm
    @ModuleInfo(key: "norm_conv") var normConv: RMSNorm

    init(_ c: CohereConfig.Encoder) {
        let (d, eps) = (c.hiddenSize, c.rmsNormEps)
        _ff1.wrappedValue = FeedForward(hidden: d, intermediate: c.intermediateSize, bias: c.mlpBias)
        _ff2.wrappedValue = FeedForward(hidden: d, intermediate: c.intermediateSize, bias: c.mlpBias)
        _attention.wrappedValue = Attention(AttentionShape(
            hidden: d, heads: c.numAttentionHeads, kvHeads: c.numAttentionHeads,
            headDim: d / c.numAttentionHeads, eps: eps,
            ropeBase: c.ropeParameters.ropeTheta, outputBias: true))
        _conv.wrappedValue = ConformerConv(c)
        _normFF1.wrappedValue = RMSNorm(dimensions: d, eps: eps)
        _normFF2.wrappedValue = RMSNorm(dimensions: d, eps: eps)
        _normAttention.wrappedValue = RMSNorm(dimensions: d, eps: eps)
        _normConv.wrappedValue = RMSNorm(dimensions: d, eps: eps)
    }

    func callAsFunction(_ x: MLXArray, valid: MLXArray) -> MLXArray {
        var x = x + 0.5 * ff1(normFF1(x))
        let h = normAttention(x)
        let (k, v) = attention.keysValues(h)
        x = x + attention.attend(attention.queries(h), k, v, mask: .array(valid[.newAxis, .newAxis, .newAxis, 0...]))
        x = x + conv(normConv(x), valid: valid)
        return x + 0.5 * ff2(normFF2(x))
    }
}

// ─── 编码器 ────────────────────────────────────────────────────────

final class ConformerEncoder: Module {
    @ModuleInfo var subsampler: Subsampler
    let layers: [ConformerLayer]
    @ModuleInfo(key: "out_norm") var outNorm: RMSNorm

    init(_ c: CohereConfig.Encoder) {
        _subsampler.wrappedValue = Subsampler(c)
        layers = (0 ..< c.numHiddenLayers).map { _ in ConformerLayer(c) }
        _outNorm.wrappedValue = RMSNorm(dimensions: c.hiddenSize, eps: c.rmsNormEps)
    }

    /// mel [1, T, F] → (编码 [1, T', D], 有效掩码 [T'])
    func callAsFunction(_ features: MLXArray, length: Int) -> (MLXArray, MLXArray) {
        var (x, length) = subsampler(features, length: length)
        let valid = validMask(frames: x.dim(1), length: length)
        for layer in layers {
            x = layer(x, valid: valid)
        }
        return (outNorm(x), valid)
    }
}

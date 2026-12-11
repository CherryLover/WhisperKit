// ┌──────────────────────────────────────────────────────────────────┐
// │ Chunker：长音频按「安静处」切成 ≤35 s 的块（与参考实现一致）           │
// │                                                                  │
// │   pos ──────────── 35 s ────────────┤                            │
// │                         ├── 最后 5 s ──┤                          │
// │                         在这 5 s 里按 100 ms 窗找能量最低处作为切点    │
// │                                                                  │
// │ 纯函数，无 MLX 依赖：同样输入永远得到同样切点。                        │
// └──────────────────────────────────────────────────────────────────┘

enum Chunker {
    static let maxSamples = 35 * 16_000
    static let searchSamples = 5 * 16_000
    static let windowSamples = 1_600

    /// 把 [0, samples.count) 切成首尾相接的区间。
    static func ranges(_ samples: [Float]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        while start < samples.count {
            let end = cut(samples, from: start)
            ranges.append(start ..< end)
            start = end
        }
        return ranges
    }

    /// 从 start 起的下一个切点：剩余不足一块就到结尾，否则取尾部最安静的窗。
    private static func cut(_ samples: [Float], from start: Int) -> Int {
        let end = start + maxSamples
        guard end < samples.count else { return samples.count }
        let candidates = stride(from: end - searchSamples, to: end - windowSamples, by: windowSamples)
        return candidates.min { energy(samples, at: $0) < energy(samples, at: $1) } ?? end
    }

    private static func energy(_ samples: [Float], at index: Int) -> Float {
        samples[index ..< index + windowSamples].reduce(0) { $0 + $1 * $1 }
    }
}

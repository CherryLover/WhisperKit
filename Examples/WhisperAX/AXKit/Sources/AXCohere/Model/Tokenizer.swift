import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ CohereTokenizer：只做「id → 文本」的极简 SentencePiece-BPE 解码器    │
// │                                                                  │
// │   tokenizer.json ─► pieces[id]  +  special ids  +  name → id      │
// │                                                                  │
// │ 解码链与 HF tokenizers 一致：                                       │
// │   跳过 special → "▁"→" " → <0xHH> 字节回退 → 拼接 → 去掉一个前导空格 │
// │ 所有 piece 先化成字节再统一 UTF-8 解码，字节回退因此不是特例。          │
// └──────────────────────────────────────────────────────────────────┘

struct CohereTokenizer: Sendable {
    private let pieces: [Int: String]
    private let special: Set<Int>
    private let ids: [String: Int]

    init(url: URL) throws {
        let data = try Data(contentsOf: url)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = json["model"] as? [String: Any],
              let vocab = model["vocab"] as? [String: Int]
        else { throw CohereError.badFile(url.lastPathComponent) }
        let added = json["added_tokens"] as? [[String: Any]] ?? []
        var ids = vocab
        var special = Set<Int>()
        for token in added {
            guard let id = token["id"] as? Int, let content = token["content"] as? String else { continue }
            ids[content] = id
            if token["special"] as? Bool == true { special.insert(id) }
        }
        self.ids = ids
        self.special = special
        self.pieces = Dictionary(ids.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// 按名字查 token id，例如 "<|en|>"。
    func id(of token: String) -> Int? { ids[token] }

    func decode(_ tokens: [Int]) -> String {
        let bytes = tokens.lazy
            .filter { !special.contains($0) }
            .compactMap { pieces[$0] }
            .flatMap(Self.bytes(of:))
        let text = String(decoding: Array(bytes), as: UTF8.self)
        return text.hasPrefix(" ") ? String(text.dropFirst()) : text
    }

    /// "<0xE4>" → [0xE4]；其余 piece → 把 "▁" 换成空格后的 UTF-8。
    private static func bytes(of piece: String) -> [UInt8] {
        if piece.count == 6, piece.hasPrefix("<0x"), piece.hasSuffix(">"),
           let byte = UInt8(piece.dropFirst(3).prefix(2), radix: 16) {
            return [byte]
        }
        return Array(piece.replacingOccurrences(of: "\u{2581}", with: " ").utf8)
    }
}

enum CohereError: LocalizedError {
    case badFile(String)
    case missingToken(String)

    var errorDescription: String? {
        switch self {
        case .badFile(let name): "Malformed model file: \(name)"
        case .missingToken(let token): "Tokenizer has no token \(token)"
        }
    }
}

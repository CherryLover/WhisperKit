import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ ModelCatalog：每个模型从哪下、下哪些文件、放在哪                       │
// │                                                                  │
// │   ModelSpec ── repo@revision + [文件名: 字节数]                      │
// │       │                                                          │
// │       ├─ approxBytes = 文件字节之和（UI 显示的下载体积，唯一来源）       │
// │       └─ directory   = ~/Library/Application Support/WhisperAX/    │
// │                        Models/<model id>/                        │
// │                                                                  │
// │ 权重来自 mlx-community 的 mlx-audio 转换（8-bit affine, group 64），  │
// │ 固定到具体 commit，防止上游改动悄悄换掉权重。                          │
// └──────────────────────────────────────────────────────────────────┘

struct ModelSpec: Sendable {
    struct File: Sendable {
        let name: String
        let bytes: Int64
    }

    let id: String
    let repo: String
    let revision: String
    let files: [File]

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    func url(of file: File) -> URL {
        URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(file.name)")!
    }
}

enum ModelCatalog {
    static let specs: [ModelSpec] = [
        ModelSpec(
            id: "cohere-transcribe-2-nano",
            repo: "mlx-community/cohere-transcribe-2.0-nano-8bit",
            revision: "a672c2ff33b580749bd81473b4526a1a0b021e9f",
            files: [
                .init(name: "config.json", bytes: 2_422),
                .init(name: "tokenizer.json", bytes: 1_816_684),
                .init(name: "model.safetensors", bytes: 564_756_357),
            ]),
        ModelSpec(
            id: "cohere-transcribe-2",
            repo: "mlx-community/cohere-transcribe-2.0-8bit",
            revision: "062c60e1cbad7fdb2591235b569fb8ba6b709f8b",
            files: [
                .init(name: "config.json", bytes: 2_424),
                .init(name: "tokenizer.json", bytes: 1_816_684),
                .init(name: "model.safetensors", bytes: 2_567_665_059),
            ]),
    ]

    static func spec(_ id: String) -> ModelSpec? { specs.first { $0.id == id } }

    /// 默认模型根目录；CohereProvider(root:) 可换（测试指向 App 沙盒里已装好的权重）。
    static var defaultRoot: URL {
        URL.applicationSupportDirectory.appending(path: "WhisperAX/Models", directoryHint: .isDirectory)
    }

    static func directory(_ id: String, in root: URL = defaultRoot) -> URL {
        root.appending(path: id, directoryHint: .isDirectory)
    }

    /// 文件齐全即视为已安装（下载先落到 .partial 目录，整体改名才算完成）。
    static func isInstalled(_ spec: ModelSpec, in root: URL = defaultRoot) -> Bool {
        let dir = directory(spec.id, in: root)
        return spec.files.allSatisfy { FileManager.default.fileExists(atPath: dir.appending(path: $0.name).path) }
    }
}

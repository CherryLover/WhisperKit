// swift-tools-version: 5.10
//
// ┌──────────────────────────────────────────────────────────────────┐
// │ AXKit — WhisperAX 的 fork 专属代码，全部收在这个本地包里            │
// │                                                                  │
// │   AXEngine  ← 协议与数据类型（零依赖，唯一真相源）                   │
// │      ▲            ▲            ▲              ▲                  │
// │   AXWhisper    AXCohere     AXGemini       AXMacUI ──► 组合三个 Provider │
// │  (WhisperKit)   (MLX)   (Foundation 云端)  (SwiftUI, macOS)       │
// │                                                                  │
// │ UI 只认 AXEngine 协议，不 import 任何具体引擎的类型。               │
// └──────────────────────────────────────────────────────────────────┘

import PackageDescription

let package = Package(
    name: "AXKit",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "AXEngine", targets: ["AXEngine"]),
        .library(name: "AXMacUI", targets: ["AXMacUI"]),
    ],
    dependencies: [
        .package(name: "argmax-oss-swift", path: "../../.."),
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.33.0"),
    ],
    targets: [
        .target(name: "AXEngine"),
        .target(
            name: "AXWhisper",
            dependencies: [
                "AXEngine",
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
            ]
        ),
        .target(
            name: "AXCohere",
            dependencies: [
                "AXEngine",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
            ]
        ),
        .target(name: "AXGemini", dependencies: ["AXEngine"]),
        .target(
            name: "AXMacUI",
            dependencies: ["AXEngine", "AXWhisper", "AXCohere", "AXGemini"],
            resources: [.process("Resources")]
        ),
        .testTarget(name: "AXEngineTests", dependencies: ["AXEngine"]),
        .testTarget(
            name: "AXCohereTests",
            dependencies: ["AXCohere", "AXEngine"],
            resources: [.copy("Resources")]
        ),
        .testTarget(name: "AXGeminiTests", dependencies: ["AXGemini", "AXEngine"]),
        .testTarget(name: "AXMacUITests", dependencies: ["AXMacUI", "AXEngine", "AXWhisper", "AXCohere", "AXGemini"]),
    ]
)

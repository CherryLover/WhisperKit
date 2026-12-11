// swift-tools-version: 5.10
//
// ┌──────────────────────────────────────────────────────────────────┐
// │ AXKit — WhisperAX 的 fork 专属代码，全部收在这个本地包里            │
// │                                                                  │
// │   AXEngine  ← 协议与数据类型（零依赖，唯一真相源）                   │
// │      ▲            ▲                ▲                             │
// │   AXWhisper    AXCohere         AXMacUI ──► 组合两个 Provider      │
// │  (WhisperKit)   (MLX)          (SwiftUI, macOS)                  │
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
            dependencies: ["AXEngine"]
        ),
        .target(
            name: "AXMacUI",
            dependencies: ["AXEngine", "AXWhisper", "AXCohere"],
            resources: [.process("Resources")]
        ),
        .testTarget(name: "AXEngineTests", dependencies: ["AXEngine"]),
        .testTarget(name: "AXMacUITests", dependencies: ["AXMacUI", "AXEngine", "AXWhisper"]),
    ]
)

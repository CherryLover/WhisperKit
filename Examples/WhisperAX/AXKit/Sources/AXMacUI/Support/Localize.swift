import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ 本地化：所有界面文案只走 L(...)                                    │
// │                                                                  │
// │   L("Copy all") ──► Bundle.module/Localizable.xcstrings ──► 复制全文│
// │                                                                  │
// │ 包内资源不会被 App 的 String Catalog 自动提取，所以统一用一个入口， │
// │ 方便 grep 出全部 key 与 catalog 对账（见 CLAUDE.md）。              │
// └──────────────────────────────────────────────────────────────────┘

/// 取本地化文案。key 即英文原文。
func L(_ key: String) -> String {
    Bundle.module.localizedString(forKey: key, value: nil, table: nil)
}

/// 带格式参数的本地化文案，格式符与 String(format:) 一致。
func L(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), arguments: args)
}

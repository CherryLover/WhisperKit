import AXEngine
import Foundation

// ┌──────────────────────────────────────────────────────────────────┐
// │ AppStore 的云端部分：用量入账 · 记录花费 · Key 导入（DEBUG）           │
// │                                                                  │
// │   UsageFeed ─► absorb ─► ledger.append                           │
// │                     └─► 有 recordID 且记录已存在 → 记录.cost 重算     │
// │   （实时事件可能早于记录落库、整理事件可能晚于，两边各算一次，结果一致） │
// └──────────────────────────────────────────────────────────────────┘

extension AppStore {
    /// 接上引擎的用量通道并读入账本（boot 时一次）。
    func connectUsage() {
        ledger.load()
        UsageFeed.connect { [weak self] event in
            Task { @MainActor in self?.absorb(event) }
        }
    }

    func absorb(_ event: UsageEvent) {
        ledger.append(event)
        guard let id = event.recordID, var record = records.first(where: { $0.id == id }) else { return }
        record.cost = ledger.cost(for: id)
        update(record)
    }

    /// 新记录入库前：带上这条记录目前为止的云端花费（本地模型为 nil）。
    func costSoFar(_ id: UUID) -> Double? {
        let cost = ledger.cost(for: id)
        return cost > 0 || ledger.events.contains { $0.recordID == id } ? cost : nil
    }

    /// 存 / 删 Key 之后刷新模型状态。
    func saveKey(_ key: String?, account: String) {
        try? keys.setSecret(key, for: account)
        Task {
            for model in registry.models where model.capabilities.keyAccount == account { await registry.forget(model.id) }
            await registry.refresh()
        }
    }

    /// 设置 › 云端：存 Key 并立即验证（模型卡片的「下载」= 验证）；验证结果写进 keyCheckedAt。
    func connectKey(_ key: String, model: ModelDescriptor) {
        guard let account = model.capabilities.keyAccount else { return }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        saveKey(trimmed, account: account)
        keySavedAt = Date()
        verifyKey(model)
    }

    func verifyKey(_ model: ModelDescriptor) {
        registry.download(model.id)
        keyCheckedAt = Date()
    }

    /// 当前保存的 Key（只用于设置页显示 / 打码；不进日志）。
    func storedKey(_ model: ModelDescriptor) -> String? {
        model.capabilities.keyAccount.flatMap(keys.secret)
    }

    #if DEBUG
    /// -AXGeminiKeyImport <容器内文件>：读入 Keychain 后删除该文件。Key 不进命令行、不进日志。
    func importKeyIfRequested() {
        guard let path = UserDefaults.standard.string(forKey: "AXGeminiKeyImport") else { return }
        let url = URL(fileURLWithPath: path)
        let key = (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try? FileManager.default.removeItem(at: url)
        guard !key.isEmpty else { NSLog("[AXAuto] key import: empty or unreadable"); return }
        let account = registry.models.compactMap(\.capabilities.keyAccount).first ?? "gemini"
        try? keys.setSecret(key, for: account)
        NSLog("[AXAuto] key import: stored %d chars, file removed", key.count)
    }
    #endif
}

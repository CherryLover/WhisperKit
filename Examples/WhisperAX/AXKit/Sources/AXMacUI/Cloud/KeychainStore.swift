import AXEngine
import Foundation
import Security

// ┌──────────────────────────────────────────────────────────────────┐
// │ KeychainStore：SecretStore 的 macOS 钥匙串实现                      │
// │                                                                  │
// │   service = <bundle id>.api-keys   account = Capabilities.keyAccount│
// │                                                                  │
// │ 每个 bundle id 各自一组条目（验证实例 …WhisperAX.verify-<slot> 与用户  │
// │ 实例互不影响；清理：security delete-generic-password -s <service>）。  │
// │ 只在请求时读出放进请求头，不缓存、不打日志。                          │
// └──────────────────────────────────────────────────────────────────┘

struct KeychainStore: SecretStore {
    static let shared = KeychainStore()

    let service: String

    init(service: String = (Bundle.main.bundleIdentifier ?? "com.argmax.whisperkit.WhisperAX") + ".api-keys") {
        self.service = service
    }

    func secret(_ account: String) -> String? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func setSecret(_ value: String?, for account: String) throws {
        SecItemDelete(base(account) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var item = base(account)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw EngineError.failed("Keychain error \(status)") }
    }

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}

import Foundation
import Security
import Synchronization

/// Where the Claude API key lives.
nonisolated protocol ClaudeKeyStore: Sendable {
    func load() throws -> String?
    func save(_ key: String) throws
    func delete() throws
}

/// The key in the data protection Keychain, like Postie's Google accounts (`KeychainAccountVault`).
nonisolated struct KeychainClaudeKeyStore: ClaudeKeyStore {
    private let service = "com.webroids.postie.claude-api-key"
    private let account = "anthropic"

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true
        ]
    }

    func load() throws -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    func save(_ key: String) throws {
        let data = Data(key.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(status: update) }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// For previews and tests, which must never touch the real Keychain.
nonisolated final class MemoryClaudeKeyStore: ClaudeKeyStore {
    private let key: Mutex<String?>
    init(_ key: String? = nil) { self.key = Mutex(key) }
    func load() throws -> String? { key.withLock { $0 } }
    func save(_ key: String) throws { self.key.withLock { $0 = key } }
    func delete() throws { key.withLock { $0 = nil } }
}

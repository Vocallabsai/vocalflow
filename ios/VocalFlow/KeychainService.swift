import Foundation
import Security

/// The Mac app's `KeychainService` API (store / retrieve / delete by key), but on iOS it really is
/// the Keychain: one generic-password item per key, readable after the first unlock since boot
/// (`kSecAttrAccessibleAfterFirstUnlock`), so a dictation started from the keyboard while the
/// phone is locked can still renew the login token. Not synced to iCloud; app-only (the keyboard
/// never needs the token).
final class KeychainService {
    private let service: String

    init(service: String = "ai.vocallabs.vocalflow") {
        self.service = service
    }

    func store(key: String, value: String) {
        let data = Data(value.utf8)
        let query = baseQuery(key)
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add.merge(update) { _, new in new }
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            if addStatus != errSecSuccess { NSLog("[keychain] add %@ failed: %d", key, addStatus) }
        } else if status != errSecSuccess {
            NSLog("[keychain] update %@ failed: %d", key, status)
        }
    }

    func retrieve(key: String) -> String? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func delete(key: String) {
        SecItemDelete(baseQuery(key) as CFDictionary)
    }

    private func baseQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }
}

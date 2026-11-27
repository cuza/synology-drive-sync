import DriveAPI
import Foundation
import Security

/// Keeps the account in one Keychain item that the app and the extension both read.
struct KeychainStore: AccountStore {
    enum KeychainError: Error {
        case status(OSStatus)
    }

    private var query: [String: Any] {
        // The access group needs the team prefix, which only the build knows.
        let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String ?? ""
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.cuza.SynologyDriveSync",
            kSecAttrAccount as String: "account",
            kSecAttrAccessGroup as String: prefix + "dev.cuza.SynologyDriveSync",
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    func load() throws -> Account? {
        var query = query
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError.status(status) }
        return try JSONDecoder().decode(Account.self, from: data)
    }

    func save(_ account: Account) throws {
        let data = try JSONEncoder().encode(account)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            // The extension runs in the background, so the item must be readable while the screen is locked.
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError.status(status) }
    }

    func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.status(status) }
    }
}

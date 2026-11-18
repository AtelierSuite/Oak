import Foundation
import Security

/// Secrets in the Keychain (#14): generic passwords, this device only, no iCloud sync.
nonisolated struct KeychainStore: Sendable {
    let service: String

    init(service: String = "com.tsubuzaki.Oak.secrets") {
        self.service = service
    }

    enum Key: String {
        case claudeAPIKey = "claude.apiKey"
        case claudeCustomHeaders = "claude.customHeaders"
    }

    func string(_ key: Key) -> String? {
        var query = base(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func set(_ value: String?, for key: Key) -> Bool {
        guard let value, !value.isEmpty else { return remove(key) }
        let data = Data(value.utf8)
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(base(key) as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = base(key)
            add.merge(attrs) { _, new in new }
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    @discardableResult
    func remove(_ key: Key) -> Bool {
        let status = SecItemDelete(base(key) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    var customHeaders: [String: String] {
        get {
            guard let json = string(.claudeCustomHeaders), let v = try? JSONValue.parse(json).objectValue else { return [:] }
            return v.compactMapValues(\.stringValue)
        }
    }

    func setCustomHeaders(_ headers: [String: String]) {
        set(headers.isEmpty ? nil : JSONValue.object(headers.mapValues(JSONValue.string)).jsonString, for: .claudeCustomHeaders)
    }

    private func base(_ key: Key) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }
}

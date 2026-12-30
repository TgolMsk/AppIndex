import Foundation
import Security

/// API 密钥只存在系统钥匙串里
enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.sheng.AppIndex.ai", kSecAttrAccount as String: account]
    }
    static func read(_ account: String) -> String {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
    @discardableResult static func write(_ value: String, _ account: String) -> Bool {
        if value.isEmpty {
            let s = SecItemDelete(query(account) as CFDictionary)
            return s == errSecSuccess || s == errSecItemNotFound
        }
        let data = [kSecValueData as String: Data(value.utf8)]
        let s = SecItemUpdate(query(account) as CFDictionary, data as CFDictionary)
        if s == errSecItemNotFound { return SecItemAdd(query(account).merging(data) { $1 } as CFDictionary, nil) == errSecSuccess }
        return s == errSecSuccess
    }
}

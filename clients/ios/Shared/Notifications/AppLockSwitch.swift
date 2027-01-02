import Foundation
import Security

/// The switch of App Lock, where the app and its notification service
/// extension both read it: the extension makes the buttons of a
/// notification, which open the app first while it is on. In the Keychain
/// beside the keys of the pushes, and not in a backup.
enum AppLockSwitch {
    private static var query: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app-lock",
            kSecAttrAccount as String: "on",
        ]
        if let group = PushKeys.group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    /// On as well when it cannot be told yet, before the iPhone is first
    /// unlocked: the app iOS starts then must not show itself open later.
    static func isOn() -> Bool {
        var request = query
        request[kSecReturnData as String] = true
        let status = SecItemCopyMatching(request as CFDictionary, nil)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    static func keep(_ isOn: Bool) -> Bool {
        let removed = SecItemDelete(query as CFDictionary)
        guard isOn else { return removed == errSecSuccess || removed == errSecItemNotFound }
        var item = query
        item[kSecValueData as String] = Data([1])
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

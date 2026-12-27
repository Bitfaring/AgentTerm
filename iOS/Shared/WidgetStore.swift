import AgentTermProtocol
import Foundation
import Security

/// Where the app leaves what its widgets show: one item of a keychain group
/// the app and its widget extension share, as the push keys have theirs
/// (`PushKeys`). The pairing tokens stay in the app's own group.
enum WidgetStore {
    static let agentsKind = "Agents"
    static let usageKind = "Usage"

    /// "<team>.com.manhpham.agentterm.widget", from the Info.plist.
    private static var query: [String: Any]? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AgentTermWidgetKeychainGroup") as? String, !group.isEmpty, !group.hasPrefix("$(")
        else { return nil }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "widget-snapshot",
            kSecAttrAccessGroup as String: group,
        ]
    }

    static func load() -> WidgetSnapshot? {
        guard var request = query else { return nil }
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    /// Keeps `snapshot` in place of the last one; nil keeps none.
    static func save(_ snapshot: WidgetSnapshot?) {
        guard let base = query else { return }
        SecItemDelete(base as CFDictionary)
        guard let snapshot, let data = try? JSONEncoder().encode(snapshot) else { return }
        var item = base
        item[kSecValueData as String] = data
        // Widgets are drawn on a locked phone too: after the first unlock.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess { NSLog("AgentTerm: the widgets' figures were not kept (\(status))") }
    }
}

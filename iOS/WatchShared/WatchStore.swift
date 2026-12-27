import AgentTermProtocol
import Foundation
import Security

/// The agents as the watch was last told of them, where its app and its
/// complications both read them: one item of a keychain group of theirs, as
/// the iPhone's widgets have (`WidgetStore`).
enum WatchStore {
    static let kind = "Agents"

    private static var query: [String: Any]? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AgentTermWatchKeychainGroup") as? String, !group.isEmpty, !group.hasPrefix("$(")
        else { return nil }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "watch-agents",
            kSecAttrAccessGroup as String: group,
        ]
    }

    static func load() -> WatchAgents? {
        guard var request = query else { return nil }
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(WatchAgents.self, from: data)
    }

    static func save(_ agents: WatchAgents?) {
        guard let base = query else { return }
        SecItemDelete(base as CFDictionary)
        guard let agents, let data = try? JSONEncoder().encode(agents) else { return }
        var item = base
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess { NSLog("AgentTerm: the watch's agents were not kept (\(status))") }
    }
}

/// How a kind of agent looks, in the app and the complications alike.
extension AgentCard.Kind {
    var symbol: String {
        switch self {
        case .permission: return "lock.fill"
        case .asking: return "questionmark.bubble.fill"
        case .done: return "checkmark.circle.fill"
        case .working: return "circle.dotted"
        case .unknown: return "terminal"
        }
    }
}

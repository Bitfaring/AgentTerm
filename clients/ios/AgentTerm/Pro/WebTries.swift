import AgentTermProtocol
import Foundation

/// How many pages of computers' web servers were opened without Pro. One
/// that did not open is not counted.
@MainActor
enum WebTries {
    private static let key = "pro.webPages"

    private static var used: Int {
        get { UserDefaults.standard.integer(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static var left: Int { max(0, ProPlan.freeWebPages - used) }
    static var mayOpen: Bool { ProStore.shared.isPro || left > 0 }

    static func opened() {
        if !ProStore.shared.isPro { used += 1 }
    }
}

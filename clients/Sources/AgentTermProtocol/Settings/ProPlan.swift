import Foundation

/// AgentTerm Pro, bought in the iPhone's app: what it adds, and the words
/// for it. The Mac's app and the host know nothing of it.
public enum ProPlan {
    public static let name = "AgentTerm Pro"

    /// What it is sold as, in the order it is shown.
    public enum Offer: String, CaseIterable, Sendable {
        case yearly, monthly, lifetime

        public var productID: String { AppChannel.releaseBundleIdentifier + ".pro." + rawValue }
        public var title: String {
            switch self {
            case .yearly: return "Yearly"
            case .monthly: return "Monthly"
            case .lifetime: return "Lifetime"
            }
        }
        public var period: String {
            switch self {
            case .yearly: return "per year"
            case .monthly: return "per month"
            case .lifetime: return "once"
            }
        }
    }

    public struct Feature: Identifiable, Sendable {
        public var symbol: String
        public var title: String
        public var detail: String
        public var id: String { title }
    }

    public static let features = [
        Feature(symbol: "applewatch", title: "Apple Watch", detail: "See which agent waits, and answer it from your wrist."),
        Feature(symbol: "square.grid.2x2", title: "Widgets", detail: "Your agents and what their accounts have left, on the Home and Lock Screen."),
        Feature(symbol: "waveform", title: "Siri and Shortcuts", detail: "Ask which agents are waiting, send them a message, or open one from Control Center."),
        Feature(symbol: "macbook.and.iphone", title: "More than one computer", detail: "Pair every computer you work on and switch between them."),
    ]

    public static let stillFree = "Everything else stays free: one computer, its terminals, and notifications with Allow and Deny."
    public static let renewal =
        "Monthly and yearly renew by themselves at the price shown until cancelled, at least a day before the period ends, in your Apple Account's subscriptions. Lifetime is paid once."
    public static let locked = "Part of AgentTerm Pro"
    public static let needed = "This is part of AgentTerm Pro. Open AgentTerm on your iPhone to get it."
    public static let noStore = "The App Store could not be reached. Check the connection and try again."
    public static let nothingToRestore = "No purchase of AgentTerm Pro was found for this Apple Account."
    public static let waiting = "The purchase waits for approval. AgentTerm Pro starts once it is given."

    public static let privacy = URL(string: "https://bitfaring.com/products/agentterm/privacy/")!
    /// Apple's standard terms, which hold for an app that has none of its own.
    public static let terms = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!

    /// Whether one more Mac can be paired. A Mac paired before stays, Pro or
    /// not, and can be paired again.
    public static func mayPair(_ name: String, with paired: [String], isPro: Bool) -> Bool {
        isPro || paired.isEmpty || paired.contains(name)
    }
}

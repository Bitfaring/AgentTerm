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

        public init?(productID: String) {
            guard let offer = Self.allCases.first(where: { $0.productID == productID }) else { return nil }
            self = offer
        }
    }

    /// What a subscription does when its paid period ends.
    public enum Renewal: Equatable, Sendable {
        /// The App Store has not said.
        case unknown
        /// It was cancelled.
        case stops
        /// It goes on, as itself or as the one it was changed to.
        case goesOn(Offer)
    }

    /// What an Apple Account has bought of Pro. Lifetime does not end a
    /// subscription, so it can have both.
    public struct Holding: Equatable, Sendable {
        public var hasLifetime: Bool
        public var subscription: Offer?
        public var renewal: Renewal
        /// When the subscription's paid period ends.
        public var until: Date?

        public init(hasLifetime: Bool = false, subscription: Offer? = nil, renewal: Renewal = .unknown, until: Date? = nil) {
            self.hasLifetime = hasLifetime
            self.subscription = subscription
            self.renewal = renewal
            self.until = until
        }

        public var current: Offer? { hasLifetime ? .lifetime : subscription }

        /// Whether a purchase of this one would change anything. Going back
        /// to the current one, after a change or a cancellation, is done in
        /// the App Store's own list of subscriptions.
        public func canBuy(_ offer: Offer) -> Bool { !hasLifetime && offer != subscription && renewal != .goesOn(offer) }

        /// Lifetime beside a subscription that is still charged for.
        public var paysTwiceWithLifetime: Bool { subscription != nil && renewal != .stops }

        /// The current plan and what becomes of it, for the top of the offer.
        public func status(day: (Date) -> String) -> String? {
            let date = until.map(day)
            if hasLifetime {
                guard let subscription, paysTwiceWithLifetime else { return "You have Lifetime: paid once, with nothing to renew." }
                return "You have Lifetime, and your \(subscription.title) subscription is still there. Cancel it under \(ProPlan.manage), or you go on paying for it."
            }
            guard let subscription else { return nil }
            let title = subscription.title
            switch renewal {
            case .goesOn(let next) where next != subscription: return "You have \(title)\(date.map { " until \($0)" } ?? ""), then \(next.title)."
            case .goesOn: return "You have \(title).\(date.map { " It renews on \($0)." } ?? "")"
            case .stops: return "You have \(title)\(date.map { " until \($0)" } ?? ""). It was cancelled and does not renew."
            case .unknown: return "You have \(title)\(date.map { ", paid until \($0)" } ?? "")."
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
        Feature(
            symbol: "globe", title: "Your computer's web pages",
            detail: "Touch http://localhost:3000 in a terminal and see the page your agent builds, live, over the same encrypted connection. Your first \(freeWebPages) pages are free."),
        Feature(symbol: "macbook.and.iphone", title: "More than two computers", detail: "Pair every computer you work on and see all their agents in one list."),
    ]

    public static let stillFree = "Everything else stays free: two computers, their terminals, pictures for your agents, reading Markdown files, and notifications with Allow and Deny."
    public static let renewal =
        "Monthly and yearly renew by themselves at the price shown until cancelled, at least a day before the period ends, in your Apple Account's subscriptions. Lifetime is paid once."
    public static let manage = "Manage Subscription"
    public static let yours = "Your plan"
    public static let lifetimeKeepsSubscription = "Lifetime does not end your subscription. Once you have it, cancel the subscription under \(manage)."
    public static let locked = "Part of AgentTerm Pro"
    public static let needed = "This is part of AgentTerm Pro. Open AgentTerm on your iPhone to get it."
    public static let noStore = "The App Store could not be reached. Check the connection and try again."
    public static let nothingToRestore = "No purchase of AgentTerm Pro was found for this Apple Account."
    public static let waiting = "The purchase waits for approval. AgentTerm Pro starts once it is given."

    public static let privacy = URL(string: "https://bitfaring.com/products/agentterm/privacy/")!
    /// Apple's standard terms, which hold for an app that has none of its own.
    public static let terms = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!

    /// How many computers can be paired without Pro.
    public static let freeComputers = 2

    /// How many pages of a computer's web servers open without Pro.
    public static let freeWebPages = 5
    public static func webPagesLeft(_ left: Int) -> String { left == 0 ? "That was your last free page." : "\(left) free page\(left == 1 ? "" : "s") left." }

    /// Whether one more computer can be paired. One paired before stays, Pro
    /// or not, and can be paired again.
    public static func mayPair(_ name: String, with paired: [String], isPro: Bool) -> Bool {
        isPro || paired.count < freeComputers || paired.contains(name)
    }
}

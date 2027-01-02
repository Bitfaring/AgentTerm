import Foundation

/// An agent as Siri, Shortcuts and the watch list it: what it is doing, and
/// what it can be told from there. Small, and with no more of what the agent
/// said than a notification shows.
public struct AgentCard: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case permission, asking, done, working
        /// Its turn ended early: by itself, or the user ended it.
        case stopped, interrupted
        /// It has not said what it is doing.
        case unknown

        public init(_ state: AgentState) {
            switch state {
            case .working: self = .working
            case .waitingForPermission: self = .permission
            case .waitingForAnswer: self = .asking
            case .done(_, .interrupted): self = .interrupted
            case .done(_, let stopped): self = stopped == nil ? .done : .stopped
            }
        }

        public var isWaiting: Bool { self == .permission || self == .asking }

        /// Its mark, the same in both apps, the widgets and on the watch. No
        /// padlock for a permission: that says what needs Pro.
        public var symbol: String {
            switch self {
            case .permission: return Self.waitingSymbol
            case .asking: return "questionmark.bubble.fill"
            case .done: return "checkmark.circle.fill"
            case .working: return "circle.dotted"
            case .stopped: return "xmark.octagon.fill"
            case .interrupted: return "stop.circle"
            case .unknown: return "terminal"
            }
        }

        /// That some agent waits for the user, whatever for.
        public static let waitingSymbol = "exclamationmark.bubble.fill"
    }

    public var session: SessionID
    public var name: String
    /// The last part of the folder it runs in.
    public var folder: String
    public var kind: Kind
    /// What it said or asks, as a notification has it.
    public var words: String?
    /// What it can be answered with, in its own words.
    public var choices: [String]
    /// Whether it takes words of the user's own.
    public var takesAReply: Bool
    /// Names the state it is in: what is sent to it goes only while it still
    /// is in that one (`PushNotice.digest`).
    public var digest: String?
    /// Done, and not seen on any device.
    public var isNew: Bool
    /// Why its turn ended early, when it did.
    public var stopped: AgentStop?

    public var id: SessionID { session }

    /// Nil for a session with no agent.
    public init?(_ info: SessionInfo) {
        guard info.agent != nil || info.typedAgent != nil else { return nil }
        session = info.id
        name = info.displayName
        folder = HostPath.name(info.cwd)
        isNew = info.unseen == true
        digest = info.state.map(PushNotice.digest)
        kind = info.mark ?? .unknown
        stopped = info.state?.stopped
        let notice = info.state.map { AgentNotice(session: info.id, name: info.displayName, folder: info.cwd, state: $0) }
        words = notice?.words
        choices = notice?.buttons.map(\.title) ?? []
        takesAReply = notice?.takesAReply ?? false
    }

    /// What it is doing, in the words of a notification.
    public var doing: String {
        switch kind {
        case .permission: return "needs permission"
        case .asking: return "asks a question"
        case .done: return "is done"
        case .working: return "is working"
        case .stopped: return (stopped ?? .error).name
        case .interrupted: return "was interrupted"
        case .unknown: return "is open"
        }
    }

    /// The agents of a Mac: first those that wait for the user, then what is
    /// done and not seen, what works, and the rest, each in the Mac's order.
    public static func cards(of sessions: [SessionInfo]) -> [AgentCard] {
        func rank(_ card: AgentCard) -> Int {
            if card.kind.isWaiting { return 0 }
            if card.kind == .done || card.kind == .stopped, card.isNew { return 1 }
            return card.kind == .working ? 2 : 3
        }
        return sessions.compactMap(AgentCard.init).enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }

    /// What can be sent to it of `text`, or why nothing can: a permission is
    /// answered with one of its choices alone, so that a sentence is never
    /// taken for leave.
    public func answer(_ text: String) -> Result<String, AgentErrand.Failure> {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.nothingToSend) }
        if let choice = choices.first(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) { return .success(choice) }
        guard takesAReply else { return .failure(kind == .permission ? .needsAChoice(choices) : .busy(name)) }
        return .success(text)
    }
}

/// What is asked of the Mac's agents without the app in front: by Siri,
/// Shortcuts and the watch.
public enum AgentErrand {
    /// Why it did not work, in words for the user.
    public enum Failure: Error, Codable, Equatable, Sendable, LocalizedError {
        case notPaired
        /// Part of AgentTerm Pro, which this account does not have.
        case needsPro
        case unreachable(String)
        case movedOn
        case ended
        case nothingToSend
        /// It takes one of these and nothing else; none when the command is
        /// too long to be read there.
        case needsAChoice([String])
        case busy(String)
        case refused(String)

        public var words: String {
            switch self {
            case .notPaired: return "Open AgentTerm on your iPhone and pair it with your computer first."
            case .needsPro: return ProPlan.needed
            case .unreachable(let mac): return "\(mac) could not be reached. Check that it is awake and that this iPhone is on its network or on Tailscale."
            case .movedOn: return PushWords.movedOn
            case .ended: return PushWords.sessionEnded
            case .nothingToSend: return "There is nothing to send."
            case .needsAChoice(let choices):
                return choices.isEmpty ? "Open the session to answer: the command is too long to be read here." : "It takes only \(choices.joined(separator: " or "))."
            case .busy(let name): return "\(name) is working. It takes a message once it is done."
            case .refused(let reason): return reason
            }
        }

        public var errorDescription: String? { words }
    }
}

/// What the watch asks its iPhone, which reaches the Mac: watchOS gives an
/// app no connection of the kind the host speaks.
public enum WatchRequest: Codable, Equatable, Sendable {
    case agents
    case answer(session: SessionID, digest: String, text: String)
}

/// What the iPhone answers the watch, and tells it when it changes.
public enum WatchReply: Codable, Equatable, Sendable {
    case agents(WatchAgents)
    case failed(AgentErrand.Failure)

    /// Its key in the application context.
    public static let key = "reply"
}

/// A Mac's agents as the watch was last told.
public struct WatchAgents: Codable, Equatable, Sendable {
    public var mac: String
    public var cards: [AgentCard]
    public var at: Date

    /// As many as go in one message to the watch, which is small.
    public static let most = 30

    public init(mac: String, cards: [AgentCard], at: Date) {
        self.mac = mac
        self.cards = Array(cards.prefix(Self.most))
        self.at = at
    }

    public var waiting: Int { cards.filter(\.kind.isWaiting).count }
    public var working: Int { cards.filter { $0.kind == .working }.count }
}

/// What Siri says.
public enum AgentWords {
    /// "Nothing waits on Studio. 2 are working."
    public static func waiting(_ cards: [AgentCard], mac: String) -> String {
        let waiting = cards.filter(\.kind.isWaiting)
        let working = cards.filter { $0.kind == .working }.count
        guard !waiting.isEmpty else {
            let rest = working == 0 ? "" : working == 1 ? " 1 is working." : " \(working) are working."
            return "No agent is waiting on \(mac)." + rest
        }
        let named = waiting.prefix(3).map { "\($0.name) \($0.doing)" }.joined(separator: ", ")
        let more = waiting.count - min(3, waiting.count)
        return named + (more > 0 ? ", and \(more) more \(more == 1 ? "waits" : "wait")." : ".")
    }
}

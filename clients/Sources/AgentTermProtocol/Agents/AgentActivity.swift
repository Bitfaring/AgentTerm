import Foundation

/// What an agent that works is at, and who works beside it, as its hooks
/// tell: beside `AgentState`, which says all that a device acts on. Never a
/// command or the name of a file: it is shown where others can look.
public struct AgentActivity: Codable, Equatable, Hashable, Sendable {
    /// Open: one a device does not know says nothing there.
    public struct Kind: RawRepresentable, Codable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let command = Kind(rawValue: "command")
        public static let editing = Kind(rawValue: "editing")
        public static let reading = Kind(rawValue: "reading")
        public static let searching = Kind(rawValue: "searching")
        public static let web = Kind(rawValue: "web")
        /// It makes its conversation shorter, by itself or asked to.
        public static let compacting = Kind(rawValue: "compacting")

        var words: String? {
            switch self {
            case .command: return "running a command"
            case .editing: return "editing files"
            case .reading: return "reading files"
            case .searching: return "searching"
            case .web: return "using the web"
            case .compacting: return "compacting"
            default: return nil
            }
        }
    }

    public var kind: Kind?
    /// How many subagents work for it; nil for none.
    public var subagents: Int?

    public init(kind: Kind? = nil, subagents: Int? = nil) {
        self.kind = kind
        self.subagents = subagents
    }

    public var isCompacting: Bool { kind == .compacting }

    /// "running a command · 2 subagents"; nil when it says nothing.
    public var words: String? {
        var parts = [kind?.words].compactMap(\.self)
        if let subagents, subagents > 0 { parts.append(subagents == 1 ? "1 subagent" : "\(subagents) subagents") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Why a turn ended before the agent was done with it.
public struct AgentStop: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// The plan's limit, or the credit, is used up.
    public static let limit = AgentStop(rawValue: "limit")
    public static let signIn = AgentStop(rawValue: "signIn")
    /// The agent's service, or what was asked of it, failed.
    public static let error = AgentStop(rawValue: "error")
    /// The user stopped it: nothing to tell them of.
    public static let interrupted = AgentStop(rawValue: "interrupted")

    /// As a state's name: "stopped: sign-in needed".
    public var name: String {
        switch self {
        case .limit: return "stopped: limit reached"
        case .signIn: return "stopped: sign-in needed"
        case .interrupted: return "interrupted"
        default: return "stopped by an error"
        }
    }
}

extension SessionInfo {
    /// What its agent is doing, in words: what it is at while it works, else
    /// its state's name. Nil when that is not known.
    public var doing: String? { doing(briefly: false) }

    /// Briefly, its subagents are left out, for a line that says more.
    public func doing(briefly: Bool) -> String? {
        var activity = activity
        if briefly { activity?.subagents = nil }
        if let activity, activity.isCompacting, state?.isWaiting != true { return activity.words }
        guard let state else { return nil }
        return state.isWorking ? activity?.words ?? state.name : state.name
    }

    /// The kind of its mark. An agent asked to compact is done with its turn
    /// still, and works.
    public var mark: AgentCard.Kind? {
        if activity?.isCompacting == true, state?.isWaiting != true { return .working }
        return state.map(AgentCard.Kind.init)
    }
}

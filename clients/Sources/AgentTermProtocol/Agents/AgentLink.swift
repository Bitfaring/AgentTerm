import Foundation

/// Whether an agent's session talks to AgentTerm (#129): its hooks, which
/// say what it is doing. AgentTerm starts an agent with no arguments of its
/// own: the hooks are in the agent's own configuration, which
/// `agenttermd setup` adds to when the user asks. What is shown is what the
/// host heard, not what is installed.
public struct AgentLink: Codable, Equatable, Sendable {
    /// Its hooks: heard from (true), not heard from after its first message
    /// (false), or not known yet (nil).
    public var hooks: Bool?

    public init(hooks: Bool? = nil) {
        self.hooks = hooks
    }

    public var isWhole: Bool { hooks == true }
    public var isMissing: Bool { hooks == false }
}

/// What both apps say of an agent's link to AgentTerm, in the same words
/// (principle 9).
public enum AgentLinkWords {
    /// The heading of the pane of Settings, and of the step of the
    /// onboarding, that sets them up.
    public static let title = "Agent Hooks"

    /// What the icon of a session says, in a word or two.
    public static func summary(_ link: AgentLink) -> String {
        switch link.hooks {
        case true?: return "Hooks connected"
        case false?: return "No hook response"
        case nil: return "Waiting for the first hook"
        }
    }

    /// Its hooks, in a line.
    public static func hooks(_ heard: Bool?) -> String {
        switch heard {
        case true?: return "Hooks: heard. Its state and notifications work."
        case false?: return "No hook event received after the first message. If the agent has responded, check \(title) in Settings on the computer it runs on."
        case nil: return "Hooks: not heard yet."
        }
    }

    /// The row of the mark's popover (#172).
    public static let hooksRow = "Hooks"

    public static func hooksStatus(_ heard: Bool?) -> String {
        switch heard {
        case true?: return "Heard"
        case false?: return "Not heard"
        case nil: return "Checking…"
        }
    }

    /// What to do when they are missing.
    public static let fix = "Settings > \(title) on the computer it runs on adds them to the agent's own configuration."

    /// An agent typed by hand in a shell, for the icon's help.
    public static func typed(_ name: String) -> String { "\(name), started by hand in this shell." }
}

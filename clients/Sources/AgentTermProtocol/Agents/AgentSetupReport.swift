import Foundation

/// One command that adds a part of what AgentTerm needs of an agent, or
/// takes it out, as typed in a terminal, with what it is for: AgentTerm's
/// (`agenttermd setup claude`), or the agent's own when it has one.
public struct AgentSetupStep: Codable, Equatable, Sendable {
    /// What it adds or takes out, and whose command it is, in a line.
    public var title: String
    public var command: String

    public init(title: String, command: String) {
        self.title = title
        self.command = command
    }
}

/// What an agent has of AgentTerm's in its own configuration (#129), as the
/// agent itself says it: AgentTerm's hooks, and for Claude Code the status
/// line AgentTerm reads its usage from; with the commands that add them and
/// take them out. Each build has its own (`AppChannel.agentSetupName`).
public struct AgentSetupState: Codable, Equatable, Identifiable, Sendable {
    /// "claude", "codex", "copilot" or "agy".
    public var agent: String
    /// As the user knows it: "Claude Code".
    public var name: String
    /// Its command was found on the Mac.
    public var installed: Bool
    /// What it has of AgentTerm's; nil when that is not known: it is not
    /// installed, or it could not be asked.
    public var hooks: Bool?
    /// It still has the MCP server a release before 0.16.0 gave it, whose
    /// program is gone: Install and Remove take it out.
    public var oldServer: Bool?
    /// Claude Code's status line; nil for an agent that has none.
    public var statusLine: Bool?
    /// The background server Codex's sessions share is out of the way
    /// (#140): not started by Codex itself, and not running. While it runs,
    /// a session's hooks are that server's and no session's;
    /// nil for an agent that has none.
    public var sharedServerOff: Bool?
    /// The commands that add what AgentTerm needs of it, in the order they
    /// are run, and those that take it out: what Install and Remove run.
    /// The agent's own first, AgentTerm's for what the agent has no command
    /// for (decided by the owner on 2026-11-18).
    public var steps: [AgentSetupStep]
    public var removeSteps: [AgentSetupStep]
    /// What else the user should know of it, when there is something.
    public var note: String?
    /// What is in the way of its setup now, or why the last setup or
    /// removal did not work, with the agent's own words.
    public var problem: String?

    public var id: String { agent }

    public init(
        agent: String, name: String, installed: Bool, hooks: Bool? = nil, oldServer: Bool? = nil, statusLine: Bool? = nil, sharedServerOff: Bool? = nil,
        steps: [AgentSetupStep] = [], removeSteps: [AgentSetupStep] = [], note: String? = nil, problem: String? = nil
    ) {
        self.agent = agent
        self.name = name
        self.installed = installed
        self.hooks = hooks
        self.oldServer = oldServer
        self.statusLine = statusLine
        self.sharedServerOff = sharedServerOff
        self.steps = steps
        self.removeSteps = removeSteps
        self.note = note
        self.problem = problem
    }

    /// Everything of AgentTerm's is there, and nothing is in its way.
    public var isSetUp: Bool { hooks == true && oldServer != true && statusLine != false && sharedServerOff != false }
    /// Installed, and missing something of AgentTerm's.
    public var needsSetup: Bool { installed && !isSetUp }
}

/// The agents' setup as the host found it.
public struct AgentSetupReport: Codable, Equatable, Sendable {
    public var agents: [AgentSetupState]
    /// The agents being set up or taken out now.
    public var busy: [String]

    public init(agents: [AgentSetupState], busy: [String] = []) {
        self.agents = agents
        self.busy = busy
    }

    /// An installed agent misses something of AgentTerm's.
    public var needsSetup: Bool { agents.contains { $0.needsSetup } }
}

/// What the pane and the onboarding say of the setup, in the same words
/// (principle 9).
public enum AgentSetupWords {
    public static let explanation =
        "AgentTerm starts an agent as you would, with nothing added. Its hooks, in the agent's own configuration, tell AgentTerm what the agent is doing: its state and notifications. Install adds them for all your folders; Remove takes them out. Outside AgentTerm they do nothing."
    public static let install = "Install"
    public static let remove = "Remove"
    public static let installAll = "Install for All"
    /// `computer` names the one the host is on, when it is not this one.
    public static func notInstalled(on computer: String? = nil) -> String { "Not installed on \(computer ?? "this Mac")." }
    public static let working = "Working…"
    public static let commandHeading = "Or run in a terminal:"
    public static let removeHeading = "To take them out:"

    /// Over Codex's own command that turns its shared server off, or on
    /// again.
    public static func sharedServerStep(_ name: String, on: Bool = false) -> String {
        on ? "Its shared server on again, with \(name)'s own command:" : "Its shared server off, with \(name)'s own command:"
    }

    /// Over Codex's own command that stops its shared server while it runs
    /// (#153).
    public static func sharedServerStopStep(_ name: String) -> String { "Its shared server stopped, with \(name)'s own command:" }

    /// Over AgentTerm's command: what it adds or takes out, for each agent.
    public static func ownStep(agent: String) -> String {
        agent == "claude" ? "Its hooks and the status line:" : "Its hooks:"
    }

    /// The MCP server of a release before 0.16.0 is still there.
    public static let oldServerLeft =
        "It still has the MCP server of an earlier AgentTerm, which is no longer part of it. Install takes it out."
    public static let statusLine = "Status line"
    public static let hooks = "Hooks"

    /// The background server Codex's sessions share, as a part of its
    /// setup: out of the way, in it, or not known.
    public static func sharedServer(off: Bool?) -> String {
        switch off {
        case true?: return "Shared server off"
        case false?: return "Shared server on"
        case nil: return "Shared server"
        }
    }

    /// What Install does about it, with which of Codex's own commands, and
    /// for what: the setting is Codex's, outside AgentTerm too.
    public static let sharedServerNote =
        "Codex runs its sessions through one background server they share, where AgentTerm cannot tell one session from another. Install turns that off for all of Codex, with `codex features disable daemon_auto_start`, and stops the server when it runs, with `codex app-server daemon stop`: Codex sessions started through it before then may stop. Remove turns it on again."

    /// Turned off, and still running: Install stops it (#153).
    public static let sharedServerRunning =
        "Codex's shared background server is still running, and Codex goes on using it. Install stops it, with `codex app-server daemon stop`."
}

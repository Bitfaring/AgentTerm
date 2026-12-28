#if os(macOS)
import AgentTermProtocol
import Foundation

/// What Claude Code has under way beside its main conversation, kept by the
/// host from one of its hooks to the next (#373).
///
/// It ends its turn (`Stop`) while a subagent or a command of that turn
/// still runs in the background, names them, and goes on by itself when one
/// ends: a prompt of its own, a `<task-notification>`, comes in. Until the
/// last of them is over the session works. Recorded with 2.1.358.
struct ClaudeTurn {
    /// What the last `Stop` said still runs.
    private var running: Set<String> = []
    /// What ran already when the user last sent a prompt, but for the
    /// agents: a server left running, say, which the turns after it do not
    /// wait for.
    private var leftRunning: Set<String> = []
    /// The subagent that waits for the user; nil: the main conversation, if
    /// any.
    private var asking: String?

    /// The state an event puts the session in, given the one it is in.
    mutating func change(event: String, input: [String: Any], from state: AgentState?, now: Date) -> AgentHooks.Change {
        let change = AgentHooks.change(agent: "claude", event: event, input: input, now: now)
        guard case .set(let next?) = change else { return change }
        if event == "UserPromptSubmit" {
            // One of its own says that something ended, not that the user
            // went on.
            if (input["prompt"] as? String)?.hasPrefix("<task-notification>") != true { leftRunning = running }
            return change
        }
        if next.isWaiting {
            asking = input["agent_id"] as? String
            return change
        }
        let isAsking = state?.isWaiting == true
        if event == "Stop" {
            let tasks = input["background_tasks"] as? [[String: Any]] ?? []
            running = Set(tasks.filter { !Self.isAgent($0) }.compactMap { $0["id"] as? String })
            let agents = Set(tasks.filter(Self.isAgent).compactMap { $0["id"] as? String })
            if isAsking, let asking, agents.contains(asking) { return .keep }
            return agents.isEmpty && running.isSubset(of: leftRunning) ? change : .set(.working(since: now))
        }
        // While one waits, what another does says nothing of it. A subagent
        // the main conversation waited for is over once its tool is.
        let ended = (input["tool_response"] as? [String: Any])?["agentId"] as? String
        if isAsking, asking != input["agent_id"] as? String, asking == nil || asking != ended { return .keep }
        return change
    }

    /// Whether a task is one that thinks, whose end always wakes the turn.
    private static func isAgent(_ task: [String: Any]) -> Bool {
        ["subagent", "workflow"].contains(task["type"] as? String)
    }
}
#endif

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
    /// The commands that run in the background: what the last `Stop` said,
    /// and what was started since. An interrupted turn has no `Stop`.
    private var running: Set<String> = []
    /// What ran already when the user last sent a prompt, but for the
    /// agents: a server left running, say, which the turns after it do not
    /// wait for.
    private var leftRunning: Set<String> = []
    /// Who waits for the user, the last to ask last: a subagent, or the
    /// main conversation (nil).
    private var waits: [(agent: String?, state: AgentState)] = []

    /// The state an event puts the session in, given the one it is in.
    mutating func change(event: String, input: [String: Any], from state: AgentState?, now: Date) -> AgentHooks.Change {
        let change = AgentHooks.change(agent: "claude", event: event, input: input, now: now)
        guard case .set(let next?) = change else { return change }
        // Interrupted, say: what waited does no more.
        if state?.isWaiting != true { waits = [] }
        let agent = input["agent_id"] as? String
        if event == "UserPromptSubmit" {
            // One of its own says that something ended, not that the user
            // went on.
            if let ended = Self.ended(in: input["prompt"] as? String ?? "") {
                return settle(change) { $0.map(ended.contains) ?? false }
            }
            leftRunning = running
            waits = []
            return change
        }
        // Ended, and nothing of it asks any more.
        if next.stopped != nil {
            waits = []
            return change
        }
        if next.isWaiting {
            waits.removeAll { $0.agent == agent }
            waits.append((agent, next))
            return change
        }
        if event == "Stop" {
            let tasks = input["background_tasks"] as? [[String: Any]] ?? []
            running = Set(tasks.filter { !Self.isAgent($0) }.compactMap { $0["id"] as? String })
            let agents = Set(tasks.filter(Self.isAgent).compactMap { $0["id"] as? String })
            let isOver = agents.isEmpty && running.isSubset(of: leftRunning)
            return settle(isOver ? change : .set(.working(since: now))) { !($0.map(agents.contains) ?? false) }
        }
        let response = input["tool_response"] as? [String: Any]
        if let started = response?["backgroundTaskId"] as? String { running.insert(started) }
        // While one waits, what another does says nothing of it. A subagent
        // the main conversation waited for is over once its tool is.
        let ended = response?["agentId"] as? String
        return settle(change) { $0 == agent || ($0 != nil && $0 == ended) }
    }

    /// What an event comes to once those it is over for wait no more: the
    /// session waits as long as one does, with that one's question.
    private mutating func settle(_ change: AgentHooks.Change, isOver: (String?) -> Bool) -> AgentHooks.Change {
        let isShownOver = waits.last.map { isOver($0.agent) } ?? true
        waits.removeAll { isOver($0.agent) }
        guard let last = waits.last else { return change }
        return isShownOver ? .set(last.state) : .keep
    }

    /// The tasks a prompt of Claude Code's own says are over; nil for a
    /// prompt of the user's.
    private static func ended(in prompt: String) -> Set<String>? {
        guard prompt.hasPrefix("<task-notification>") else { return nil }
        return Set(prompt.components(separatedBy: "<task-id>").dropFirst().map { String($0.prefix { $0 != "<" }) })
    }

    /// Whether a task is one that thinks, whose end always wakes the turn.
    private static func isAgent(_ task: [String: Any]) -> Bool {
        ["subagent", "workflow"].contains(task["type"] as? String)
    }
}
#endif

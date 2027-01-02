#if os(macOS)
import AgentTermProtocol
import Foundation

/// What a session's agent is at while it works, kept from one of its hooks
/// to the next: the kind of tool its main conversation uses, compacting, and
/// the subagents beside it. Recorded on 2027-01-02 with Claude Code 2.1.358,
/// Codex 0.180.0 and Copilot CLI 1.0.129; Antigravity tells nothing of it
/// that lasts (`AgentHooks.antigravity`).
struct AgentWork: Equatable {
    private var kind: AgentActivity.Kind?
    private var subagents: Set<String> = []

    /// What is told of it, in the state the session is in.
    func activity(in state: AgentState?) -> AgentActivity? {
        // Asked to compact, it is done with its turn all the while.
        if kind == .compacting, state?.isWaiting != true { return AgentActivity(kind: kind, subagents: shownSubagents) }
        guard state?.isWorking == true, kind != nil || !subagents.isEmpty else { return nil }
        return AgentActivity(kind: kind, subagents: shownSubagents)
    }

    private var shownSubagents: Int? { subagents.isEmpty ? nil : subagents.count }

    mutating func take(agent: String, event: String, input: [String: Any]) {
        // Copilot CLI has names of its own for the same events.
        let name = event.prefix(1).uppercased() + event.dropFirst()
        let subagent = (input["agent_id"] ?? input["agentId"]) as? String
        let subagentType = (input["agent_type"] ?? input["agentType"]) as? String
        if let subagent {
            if name == "SubagentStop" {
                subagents.remove(subagent)
            } else if subagentType?.isEmpty == false, name != "AgentStop" {
                // By any event of its own, should its start have been missed.
                // Claude Code's helpers of its own have no type.
                subagents.insert(subagent)
            }
            return
        }
        switch name {
        case "PreToolUse": kind = Self.kind(of: (input["tool_name"] ?? input["toolName"]) as? String)
        case "PostToolUse", "PostToolUseFailure":
            // What takes long is over when it is over. A file is read in no
            // time: that is what it is at until it does something else.
            if kind == .command || kind == .web { kind = nil }
        case "PreCompact":
            // Copilot CLI does not say when it has: asked to by the user,
            // nothing would come after it.
            if agent != "copilot" || input["trigger"] as? String == "auto" { kind = .compacting }
        case "Stop", "AgentStop":
            kind = nil
            // Claude Code names those that go on.
            if let tasks = input["background_tasks"] as? [[String: Any]] { subagents.formIntersection(tasks.compactMap { $0["id"] as? String }) }
        case "Interrupt", "StopFailure":
            self = AgentWork()
        case "PostCompact", "UserPromptSubmit", "UserPromptSubmitted": kind = nil
        default: break
        }
    }

    /// Escape, which ends the compacting the user asked for; no hook says so.
    /// - Returns: Whether it was compacting.
    mutating func stopCompacting() -> Bool {
        guard kind == .compacting else { return false }
        kind = nil
        return true
    }

    private static func kind(of tool: String?) -> AgentActivity.Kind? {
        switch tool?.lowercased() {
        case "bash", "powershell": return .command
        case "edit", "write", "notebookedit", "create", "apply_patch": return .editing
        case "read", "view": return .reading
        case "grep", "glob", "rg": return .searching
        case "webfetch", "websearch", "web_fetch", "web_search": return .web
        default: return nil
        }
    }
}
#endif

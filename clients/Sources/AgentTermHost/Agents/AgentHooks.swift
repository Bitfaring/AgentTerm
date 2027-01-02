#if os(macOS)
import AgentTermProtocol
import Foundation

/// How the host learns what the agent in a session is doing (#3): from the
/// agent itself, through its hooks, never from what is on the screen.
///
/// AgentTerm gives an agent nothing on its command line (#129): the hooks
/// are in the agent's own configuration, which `agenttermd setup` adds to
/// when the user asks (`AgentSetup`), and run in every session of that
/// agent. Each runs `agenttermd hook <agent> <event>`, which saves what it is
/// told in the file the session's environment names
/// (`AppChannel.eventsVariable`), and does nothing outside a session of
/// this build of AgentTerm.
public enum AgentHooks {
    static let claudeEvents = [
        "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse", "PostToolUseFailure", "Notification", "Stop", "StopFailure", "Interrupt",
        "SubagentStart", "SubagentStop", "PreCompact", "PostCompact",
    ]
    static let codexEvents = [
        "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse", "Stop", "Interrupt", "SubagentStart", "SubagentStop", "PreCompact", "PostCompact",
    ]
    static let copilotEvents = [
        "userPromptSubmitted", "preToolUse", "permissionRequest", "postToolUse", "postToolUseFailure", "agentStop", "subagentStart", "subagentStop", "preCompact",
    ]
    static let antigravityEvents = ["PreInvocation", "PreToolUse", "PostToolUse", "Stop"]

    /// What a hook runs.
    static func command(tool: String, agent: String, event: String) -> String {
        shellQuote(tool) + " hook " + agent + " " + event
    }

    /// A TOML basic string.
    static func tomlString(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: What a hook does

    /// How the file a session's environment names ends, for a host that takes
    /// every event: each is then a file of its own beside it. One that ends
    /// otherwise is from a host before 2.0, still running after an update,
    /// which reads the latest event in that very file.
    static let eventsSuffix = ".events"

    /// Saves what a hook was told, for the host. Two hooks can run at once:
    /// none writes over what another said.
    public static func save(_ input: Data, agent: String, event: String, to file: String, now: Date = Date()) {
        let told = (try? JSONSerialization.jsonObject(with: input)) ?? [:]
        var record: [String: Any] = ["agent": agent, "event": event, "at": now.timeIntervalSince1970, "input": told]
        // Written again below, an object's keys are in any order; the
        // questions of Copilot CLI's form are asked in the order they came in.
        if agent == "copilot", event == "preToolUse" {
            record[formOrder] = JSONKeys.order(ofObjectAt: ["toolArgs", "requestedSchema", "properties"], in: input)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: record) else { return }
        var place = file
        // In the order they began, by their names.
        if file.hasSuffix(eventsSuffix) { place += String(format: ".%015.0f-%d", now.timeIntervalSince1970 * 1_000, getpid()) }
        try? data.write(to: URL(fileURLWithPath: place), options: .atomic)
    }

    /// Where a record holds the order of a form's questions.
    static let formOrder = "order"

    /// What a hook prints back to its agent. Antigravity asks every
    /// `PreToolUse` hook for a decision; "allow" leaves it to its own rules
    /// (it asks the user as it would without the hook). The others need
    /// nothing.
    public static func reply(agent: String, event: String) -> String? {
        guard agent == "agy" else { return nil }
        return event == "PreToolUse" ? #"{"decision":"allow"}"# : "{}"
    }

    // MARK: What the host makes of it

    public enum Change: Equatable {
        /// The session's state becomes this (nil: not known).
        case set(AgentState?)
        /// The event says nothing new.
        case keep
    }

    /// The state an event puts a session in, from what each agent was seen
    /// to tell its hooks.
    public static func change(agent: String, event: String, input: [String: Any], now: Date = Date()) -> Change {
        switch agent {
        case "claude": return claude(event, input, now)
        case "codex": return codex(event, input, now)
        case "copilot": return copilot(event, input, now)
        case "agy": return antigravity(event, input, now)
        default: return .keep
        }
    }

    private static func claude(_ event: String, _ input: [String: Any], _ now: Date) -> Change {
        let tool = input["tool_name"] as? String
        let toolInput = input["tool_input"] as? [String: Any] ?? [:]
        switch event {
        case "UserPromptSubmit", "PostToolUse": return .set(.working(since: now))
        // What `PostToolUse` is for a tool that failed; or the user stopped
        // it, which `Interrupt` says.
        case "PostToolUseFailure": return input["is_interrupt"] as? Bool == true ? .keep : .set(.working(since: now))
        case "PreToolUse", "PermissionRequest":
            if tool == "AskUserQuestion", let question = claudeQuestions(toolInput).first { return .set(.waitingForAnswer(question)) }
            if event == "PreToolUse" { return .set(.working(since: now)) }
            return .set(.waitingForPermission(permission(tool: tool, input: toolInput)))
        case "Notification":
            guard input["notification_type"] as? String == "elicitation_dialog" else { return .keep }
            return .set(.waitingForAnswer(AgentQuestion(text: input["message"] as? String ?? "")))
        case "Stop": return .set(.done(said: input["last_assistant_message"] as? String))
        case "StopFailure": return .set(.done(said: input["last_assistant_message"] as? String, stopped: claudeStop(input["error"] as? String)))
        case "Interrupt": return .set(.done(said: nil, stopped: .interrupted))
        // By itself, in the middle of a turn. Asked to, it is done still.
        case "PreCompact": return input["trigger"] as? String == "auto" ? .set(.working(since: now)) : .keep
        default: return .keep
        }
    }

    /// The errors Claude Code names, which its documentation lists; the first
    /// two and "server_error" were seen with 2.1.358.
    private static func claudeStop(_ error: String?) -> AgentStop {
        switch error {
        case "rate_limit", "billing_error": return .limit
        case "authentication_failed", "oauth_org_not_allowed", "account_on_hold", "cloud_credential_error": return .signIn
        default: return .error
        }
    }

    private static func codex(_ event: String, _ input: [String: Any], _ now: Date) -> Change {
        switch event {
        case "UserPromptSubmit", "PreToolUse", "PostToolUse": return .set(.working(since: now))
        case "PermissionRequest":
            let toolInput = input["tool_input"] as? [String: Any] ?? [:]
            return .set(.waitingForPermission(permission(tool: input["tool_name"] as? String, input: toolInput, reason: toolInput["description"] as? String)))
        case "Stop": return .set(.done(said: input["last_assistant_message"] as? String))
        case "Interrupt": return .set(.done(said: nil, stopped: .interrupted))
        case "PreCompact": return input["trigger"] as? String == "auto" ? .set(.working(since: now)) : .keep
        default: return .keep
        }
    }

    private static func copilot(_ event: String, _ input: [String: Any], _ now: Date) -> Change {
        let tool = input["toolName"] as? String
        switch event {
        case "userPromptSubmitted", "postToolUse", "postToolUseFailure": return .set(.working(since: now))
        case "preToolUse":
            if tool == "ask_user" { return .set(.waitingForAnswer(copilotQuestions(input).first ?? AgentQuestion(text: ""))) }
            return .set(.working(since: now))
        case "permissionRequest":
            let toolInput = input["toolInput"] as? [String: Any] ?? [:]
            return .set(.waitingForPermission(AgentQuestion(text: describe(tool: tool, input: toolInput))))
        // A subagent of its own says so too, while the turn goes on.
        case "agentStop": return input["agentId"] == nil ? .set(.done(said: nil)) : .keep
        case "preCompact": return input["trigger"] as? String == "auto" ? .set(.working(since: now)) : .keep
        default: return .keep
        }
    }

    /// Antigravity says nothing when it waits for permission: its question
    /// comes after `PreToolUse`, with nothing in between. So while a tool
    /// runs, its state is not known: running and waiting look the same.
    private static func antigravity(_ event: String, _ input: [String: Any], _ now: Date) -> Change {
        switch event {
        case "PreInvocation", "PostToolUse": return .set(.working(since: now))
        case "PreToolUse":
            if let question = antigravityQuestions(input).first { return .set(.waitingForAnswer(question)) }
            return .set(nil)
        case "Stop":
            // Background work of its own may still run.
            guard input["fullyIdle"] as? Bool != false else { return .keep }
            return .set(.done(said: nil))
        default: return .keep
        }
    }

    // MARK: Questions

    /// Every question an event asks, in order (#382): one after another in
    /// the agent's terminal, which no hook tells. Empty when it asks none.
    static func questions(agent: String, event: String, input: [String: Any]) -> [AgentQuestion] {
        switch (agent, event) {
        case ("claude", "PreToolUse"), ("claude", "PermissionRequest"):
            guard input["tool_name"] as? String == "AskUserQuestion" else { return [] }
            return claudeQuestions(input["tool_input"] as? [String: Any] ?? [:])
        case ("copilot", "preToolUse"): return input["toolName"] as? String == "ask_user" ? copilotQuestions(input) : []
        case ("agy", "PreToolUse"): return antigravityQuestions(input)
        default: return []
        }
    }

    private static func claudeQuestions(_ input: [String: Any]) -> [AgentQuestion] {
        numbered(
            (input["questions"] as? [[String: Any]] ?? []).compactMap { one in
                guard let text = one["question"] as? String, !text.isEmpty else { return nil }
                let options = (one["options"] as? [[String: Any]] ?? []).filter { $0["label"] is String }
                let details = options.map { $0["description"] as? String ?? "" }
                return AgentQuestion(
                    text: text, choices: options.compactMap { $0["label"] as? String }, several: one["multiSelect"] as? Bool == true ? true : nil,
                    details: details.allSatisfy(\.isEmpty) ? nil : details)
            })
    }

    private static func antigravityQuestions(_ input: [String: Any]) -> [AgentQuestion] {
        let call = input["toolCall"] as? [String: Any] ?? [:]
        guard call["name"] as? String == "ask_question" else { return [] }
        return numbered(
            ((call["args"] as? [String: Any])?["questions"] as? [[String: Any]] ?? []).compactMap { one in
                guard let text = one["question"] as? String, !text.isEmpty else { return nil }
                return AgentQuestion(text: text, choices: one["options"] as? [String] ?? [], several: one["is_multi_select"] as? Bool == true ? true : nil)
            })
    }

    /// Copilot CLI asks with a form: a message, and a field for each question.
    private static func copilotQuestions(_ input: [String: Any]) -> [AgentQuestion] {
        guard let asked = input["toolArgs"] as? [String: Any] else { return [] }
        let message = asked["message"] as? String ?? ""
        let fields = (asked["requestedSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]] ?? [:]
        let order = (input[formOrder] as? [String] ?? []).filter { fields[$0] != nil }
        let names = order + fields.keys.filter { !order.contains($0) }.sorted()
        let questions = names.compactMap { name -> AgentQuestion? in
            guard let field = fields[name] else { return nil }
            let isList = field["type"] as? String == "array"
            let choices = isList ? labels(field["items"] as? [String: Any] ?? [:]) : field["type"] as? String == "boolean" ? ["Yes", "No"] : labels(field)
            let title = field["title"] as? String ?? name
            return AgentQuestion(text: names.count > 1 || message.isEmpty ? title : message, choices: choices, several: isList ? true : nil)
        }
        return questions.isEmpty ? [AgentQuestion(text: message)] : numbered(questions)
    }

    /// The choices of a form's field, as they are shown.
    private static func labels(_ field: [String: Any]) -> [String] {
        if let titled = (field["oneOf"] ?? field["anyOf"]) as? [[String: Any]] { return titled.compactMap { ($0["title"] ?? $0["const"]) as? String } }
        return field["enum"] as? [String] ?? []
    }

    private static func numbered(_ questions: [AgentQuestion]) -> [AgentQuestion] {
        guard questions.count > 1 else { return questions }
        return questions.enumerated().map { index, question in
            var question = question
            question.number = index + 1
            question.of = questions.count
            return question
        }
    }

    /// What Claude Code or Codex asks leave for. Only a shell command can be
    /// allowed away from the session: of anything else (an edit, another
    /// server's tool) the hook's line does not say all it would do.
    private static func permission(tool: String?, input: [String: Any], reason: String? = nil) -> AgentQuestion {
        if tool == "Bash", let command = input["command"] as? String, !command.isEmpty { return PermissionChoice.question(command: command, reason: reason) }
        return AgentQuestion(text: reason.flatMap { $0.isEmpty ? nil : $0 } ?? describe(tool: tool, input: input))
    }

    /// What a tool wants to do, in a line: the command it runs, the file it
    /// changes, else its name.
    static func describe(tool: String?, input: [String: Any]) -> String {
        for key in ["command", "file_path", "path", "url"] {
            if let value = input[key] as? String, !value.isEmpty { return value }
        }
        return tool ?? "a tool"
    }

    // MARK: Notes

    /// What is said of a session whose agent's state cannot all be known,
    /// before it said anything (`beforeAnyEvent`) and after.
    ///
    /// Codex 0.169 asks to review hooks that are new or changed when its
    /// session starts, and runs none of them when told to go on without:
    /// it keeps one trusted hash for each place a hook is given in, so the
    /// first session after AgentTerm is installed asks, and so does each
    /// after the released and dev builds took turns (tried 2026-11-15; the
    /// trial of #59 had them trusted already). Until its hooks first report,
    /// a Codex session says so, and what to do.
    public static func note(agent: String?, beforeAnyEvent: Bool) -> String? {
        switch agent {
        case "agy":
            return "Antigravity does not say when it waits for permission. While it runs a tool, its state is not shown."
        case "codex" where beforeAnyEvent:
            return "Codex shows its state once AgentTerm's hooks run. If it asks to review hooks, choose “Trust all and continue”; without them its state is not known."
        default:
            return nil
        }
    }

    /// Input that may have stopped a turn: Escape alone, or Control C.
    /// After it the state is not known until the agent says more.
    public static func mayStopATurn(_ input: Data) -> Bool {
        input == Data([0x1b]) || input.contains(0x03)
    }
}
#endif

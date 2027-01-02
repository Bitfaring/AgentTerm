import AgentTermClient
import AgentTermProtocol
import XCTest

@testable import AgentTermHost

/// What an agent is at while it works, and why its turn ended early
/// (WORK-1…WORK-6). What the agents tell their hooks was recorded on
/// 2027-01-02 with Claude Code 2.1.358, Codex 0.180.0 and Copilot CLI 1.0.129.
final class AgentWorkTests: XCTestCase {
    private let working = AgentState.working(since: Date(timeIntervalSince1970: 0))

    private func object(_ json: String) throws -> [String: Any] { try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]) }

    /// What is told after each event, in words.
    private func words(_ agent: String, _ events: [(String, String)], in state: AgentState? = nil) throws -> [String?] {
        var work = AgentWork()
        return try events.map { event, json in
            work.take(agent: agent, event: event, input: try object(json))
            return work.activity(in: state ?? working)?.words
        }
    }

    /// WORK-1: the kind of tool, by each agent's own names.
    func testWhatEachAgentIsAt() throws {
        XCTAssertEqual(
            try words(
                "claude",
                [
                    ("UserPromptSubmit", "{}"), ("PreToolUse", #"{"tool_name":"Bash","tool_input":{"command":"sleep 3"}}"#), ("PostToolUse", #"{"tool_name":"Bash"}"#),
                    ("PreToolUse", #"{"tool_name":"Read"}"#), ("PostToolUse", #"{"tool_name":"Read"}"#), ("PreToolUse", #"{"tool_name":"Edit"}"#),
                    ("PreToolUse", #"{"tool_name":"Grep"}"#), ("PreToolUse", #"{"tool_name":"WebFetch"}"#), ("PostToolUseFailure", #"{"tool_name":"WebFetch"}"#),
                    ("PreToolUse", #"{"tool_name":"mcp__db__query"}"#),
                ]),
            [nil, "running a command", nil, "reading files", "reading files", "editing files", "searching", "using the web", nil, nil])
        XCTAssertEqual(
            try words("codex", [("PreToolUse", #"{"tool_name":"Bash"}"#), ("PreToolUse", #"{"tool_name":"apply_patch"}"#), ("PreToolUse", #"{"tool_name":"collaborationwait_agent"}"#)]),
            ["running a command", "editing files", nil])
        XCTAssertEqual(
            try words("copilot", ["bash", "view", "edit", "grep"].map { ("preToolUse", #"{"toolName":"\#($0)"}"#) }),
            ["running a command", "reading files", "editing files", "searching"])
    }

    /// WORK-2: subagents are counted, and what they do is not taken for what
    /// the agent itself does. Claude Code's helpers, which have no type, are
    /// none.
    func testSubagentsAreCounted() throws {
        let one = #""agent_id":"a1","agent_type":"general-purpose""#, two = #""agent_id":"a2","agent_type":"Explore""#
        XCTAssertEqual(
            try words(
                "claude",
                [
                    ("PreToolUse", #"{"tool_name":"Agent"}"#), ("SubagentStart", "{\(one)}"), ("SubagentStart", "{\(two)}"), ("PreToolUse", #"{\#(one),"tool_name":"Bash"}"#),
                    ("PreToolUse", #"{"tool_name":"Read"}"#), ("SubagentStop", #"{"agent_id":"helper","agent_type":""}"#), ("SubagentStop", "{\(one)}"),
                    ("Stop", #"{"background_tasks":[{"id":"a2","type":"subagent"}]}"#), ("SubagentStop", "{\(two)}"),
                ]),
            [nil, "1 subagent", "2 subagents", "2 subagents", "reading files · 2 subagents", "reading files · 2 subagents", "reading files · 1 subagent", "1 subagent", nil])
        let copilot = #""agentId":"c1","agentType":"general-purpose""#
        XCTAssertEqual(
            try words(
                "copilot",
                [
                    ("subagentStart", #"{\#(copilot),"agentName":"general-purpose"}"#), ("userPromptSubmitted", #"{\#(copilot),"prompt":"x"}"#),
                    ("agentStop", "{\(copilot)}"), ("subagentStop", "{\(copilot)}"), ("postToolUse", #"{"toolName":"task"}"#),
                ]), ["1 subagent", "1 subagent", "1 subagent", nil, nil])
        XCTAssertEqual(AgentHooks.change(agent: "copilot", event: "agentStop", input: try object("{\(copilot)}")), .keep, "a subagent's end is not the turn's")
        XCTAssertEqual(AgentHooks.change(agent: "copilot", event: "agentStop", input: [:]), .set(.done(said: nil)))
    }

    /// WORK-3: compacting, in the middle of a turn and asked for after one,
    /// which leaves the session done as it was.
    func testCompactingIsSaid() throws {
        for agent in ["claude", "codex"] {
            XCTAssertEqual(try words(agent, [("PreCompact", #"{"trigger":"manual"}"#), ("PostCompact", #"{"trigger":"manual"}"#)], in: .done(said: "Hi.")), ["compacting", nil])
            XCTAssertEqual(AgentHooks.change(agent: agent, event: "PreCompact", input: ["trigger": "manual"]), .keep)
            XCTAssertEqual(AgentHooks.change(agent: agent, event: "PostCompact", input: ["trigger": "manual"]), .keep)
        }
        // Copilot CLI does not say when it has.
        XCTAssertEqual(try words("copilot", [("preCompact", #"{"trigger":"manual"}"#)], in: .done(said: nil)), [nil])
        XCTAssertEqual(try words("copilot", [("preCompact", #"{"trigger":"auto"}"#), ("preToolUse", #"{"toolName":"view"}"#)]), ["compacting", "reading files"])

        var session = SessionInfo(id: 1, title: "t", cwd: "/", size: .default, createdAt: Date(), state: .done(said: "Hi."))
        session.activity = AgentActivity(kind: .compacting)
        XCTAssertEqual(session.doing, "compacting")
        XCTAssertEqual(session.mark, .working)
        session.state = .waitingForPermission(AgentQuestion(text: "ls"))
        XCTAssertEqual(session.doing, "waiting for permission")
    }

    /// WORK-4: why a turn ended early, as Claude Code named it.
    func testATurnThatEndedEarlySaysWhy() throws {
        func stop(_ error: String) throws -> AgentHooks.Change {
            AgentHooks.change(agent: "claude", event: "StopFailure", input: try object(#"{"error":"\#(error)","last_assistant_message":"API Error"}"#))
        }
        for (error, why) in [
            ("rate_limit", AgentStop.limit), ("billing_error", .limit), ("authentication_failed", .signIn), ("server_error", .error), ("something_new", .error),
        ] { XCTAssertEqual(try stop(error), .set(.done(said: "API Error", stopped: why)), error) }
        for agent in ["claude", "codex"] {
            XCTAssertEqual(AgentHooks.change(agent: agent, event: "Interrupt", input: [:]), .set(.done(said: nil, stopped: .interrupted)))
        }
        // The user's own doing is not told them; the rest is.
        func notices(_ state: AgentState) -> [AgentNotice] {
            var told: [SessionID: AgentState] = [:]
            return AgentNotice.notices(in: [SessionInfo(id: 1, title: "t", cwd: "/", size: .default, createdAt: Date(), state: state)], told: &told)
        }
        XCTAssertEqual(notices(.done(said: nil, stopped: .interrupted)), [])
        XCTAssertEqual(notices(.done(said: "API Error", stopped: .limit)).first?.why, "stopped: limit reached")
        XCTAssertEqual(notices(.done(said: "x", stopped: .signIn)).first?.takesAReply, false)
        // An earlier app knows it as done, and its answer names it so.
        let stopped = AgentState.done(said: "API Error", stopped: .limit)
        XCTAssertTrue(stopped.isNamed(by: .done(said: "API Error")))
        XCTAssertEqual(PushNotice.digest(stopped), PushNotice.digest(.done(said: "API Error")))
        struct Earlier: Decodable { enum State: Decodable { case done(said: String?) } }
        XCTAssertNoThrow(try JSONDecoder().decode(Earlier.State.self, from: JSONEncoder().encode(stopped)))
    }

    /// What waited in a turn that ended waits no more.
    func testNothingWaitsAfterAnEnd() throws {
        var turn = ClaudeTurn()
        let now = Date()
        let asks = turn.change(event: "PermissionRequest", input: try object(#"{"agent_id":"a1","tool_name":"Bash","tool_input":{"command":"ls"}}"#), from: working, now: now)
        guard case .set(let asking?) = asks, asking.isWaiting else { return XCTFail("\(asks)") }
        XCTAssertEqual(turn.change(event: "Interrupt", input: [:], from: asking, now: now), .set(.done(said: nil, stopped: .interrupted)))
        XCTAssertEqual(turn.change(event: "UserPromptSubmit", input: ["prompt": "go on"], from: nil, now: now), .set(.working(since: now)))
        XCTAssertEqual(turn.change(event: "Stop", input: [:], from: working, now: now), .set(.done(said: nil)))
        // A tool that failed has no `PostToolUse`: it was allowed all the same.
        _ = turn.change(event: "PermissionRequest", input: try object(#"{"tool_name":"Bash","tool_input":{"command":"ls"}}"#), from: working, now: now)
        XCTAssertEqual(turn.change(event: "PostToolUseFailure", input: ["tool_name": "Bash"], from: asking, now: now), .set(.working(since: now)))
    }

    // MARK: - In a session

    /// WORK-5: hooks that run at once are all heard, each in a file of its
    /// own, and no file is left. What a turn ended with is told.
    func testHooksThatRunAtOnceAreAllHeard() throws {
        let folder = try ReviewCore.Folder("work")
        defer { folder.remove() }
        let server = HostServer(configuration: folder.configuration())
        let port = try server.start()
        defer { server.stop() }
        let connection = AgentTermConnection(host: "127.0.0.1", port: port, credential: .token(ReviewCore.token), clientName: "phone", kind: .iphone)
        var told: [String?] = []
        var notices: [Notice] = []
        connection.onMessage = { message in
            switch message {
            case .sessions(let list): if told.last != list.first?.doing { told.append(list.first?.doing) }
            case .notice(let notice): notices.append(notice)
            default: break
            }
        }
        connection.connect()
        let script = folder.root.appendingPathComponent("claude")
        let hook = shellQuote(HookLine.tool.path) + " hook claude"
        try """
        #!/bin/sh
        say() { printf '%s' "$2" | \(hook) "$1"; }
        say UserPromptSubmit '{}'
        for n in 1 2 3 4 5 6 7 8; do say SubagentStart "{\\"agent_id\\":\\"a$n\\",\\"agent_type\\":\\"Explore\\"}" & done; wait
        sleep 1
        for n in 1 2 3 4 5 6; do say SubagentStop "{\\"agent_id\\":\\"a$n\\",\\"agent_type\\":\\"Explore\\"}" & done; wait
        say PreToolUse '{"tool_name":"Bash"}'
        sleep 1
        say Interrupt '{"source":"user"}'
        sleep 1
        say UserPromptSubmit '{}'
        say StopFailure '{"error":"rate_limit","last_assistant_message":"You have reached your limit."}'
        sleep 60
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        connection.send(.create(CreateRequest(command: script.path, cwd: folder.root.path, title: "agent")))
        XCTAssertTrue(ReviewCore.spin(15) { told.last == "stopped: limit reached" }, "\(told)")
        XCTAssertTrue(told.contains("8 subagents"), "\(told)")
        XCTAssertTrue(told.contains("running a command · 2 subagents"), "\(told)")
        XCTAssertTrue(told.contains("interrupted"), "\(told)")
        XCTAssertTrue(ReviewCore.spin { notices.count == 1 }, "\(notices)")
        XCTAssertEqual(notices.first?.state, .done(said: "You have reached your limit.", stopped: .limit))
        ReviewCore.spin(0.5) { false }
        XCTAssertEqual(server.eventsDirectory.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) }, [])
    }

    /// WORK-3: Escape ends the compacting the user asked for after a turn,
    /// which no hook tells; the turn stays done.
    func testEscapeEndsCompacting() throws {
        let folder = try ReviewCore.Folder("compact")
        defer { folder.remove() }
        let server = HostServer(configuration: folder.configuration())
        let client = ReviewCore.Client(port: try server.start(), name: "phone", kind: .iphone)
        defer {
            client.connection.close()
            server.stop()
        }
        var info: SessionInfo? { client.messages.lazy.compactMap { if case .sessions(let list) = $0 { return list.first } else { return nil } }.last }
        let script = folder.root.appendingPathComponent("claude")
        let hook = shellQuote(HookLine.tool.path) + " hook claude"
        try """
        #!/bin/sh
        printf '{"last_assistant_message":"Hi."}' | \(hook) Stop
        printf '{"trigger":"manual"}' | \(hook) PreCompact
        exec cat
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        client.connection.send(.create(CreateRequest(command: script.path, cwd: folder.root.path, title: "agent")))
        XCTAssertTrue(ReviewCore.spin { info?.doing == "compacting" }, "\(String(describing: info))")
        XCTAssertEqual(info?.isBusy, true, "it is closed without asking")
        client.connection.sendInput(Data([0x1B]), to: try XCTUnwrap(info?.id))
        XCTAssertTrue(ReviewCore.spin(3) { info?.activity == nil }, "\(String(describing: info))")
        XCTAssertEqual(info?.state, .done(said: "Hi."))
        XCTAssertEqual(info?.isBusy, false)
    }

    /// WORK-6, by hand only, as it spends a little of the owner's accounts:
    /// what the real agents are said to be at through tools, a subagent and
    /// an interrupt (`AGENTTERM_TRIAL_WORK=<a folder they trust> swift test
    /// --filter testTheRealAgentsSayWhatTheyAreAt`). It prints all it was told.
    func testTheRealAgentsSayWhatTheyAreAt() throws {
        guard let trusted = ProcessInfo.processInfo.environment["AGENTTERM_TRIAL_WORK"] else { throw XCTSkip("by hand only") }
        let folder = try ReviewCore.Folder("work-trial")
        defer { folder.remove() }
        var configuration = folder.configuration()
        configuration.home = FileManager.default.homeDirectoryForCurrentUser.path
        let server = HostServer(configuration: configuration)
        let port = try server.start()
        defer { server.stop() }
        let connection = AgentTermConnection(host: "127.0.0.1", port: port, credential: .token(ReviewCore.token), clientName: "phone", kind: .iphone)
        var sessions: [SessionInfo] = []
        var told: [SessionID: [String]] = [:]
        connection.onMessage = { message in
            guard case .sessions(let list) = message else { return }
            sessions = list
            for one in list where told[one.id]?.last != one.doing ?? "-" { told[one.id, default: []].append(one.doing ?? "-") }
        }
        connection.connect()
        let plugin = folder.root.appendingPathComponent("plugin")
        func write(_ json: Any, _ path: String) throws {
            let file = plugin.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: json).write(to: file)
        }
        let hook = { (agent: String, event: String) in AgentHooks.command(tool: HookLine.tool.path, agent: agent, event: event) }
        let about = ["name": "agentterm-trial", "version": "0.0.0", "description": "The trial's hooks"]
        try write(about, "claude/.claude-plugin/plugin.json")
        try write(["hooks": Dictionary(uniqueKeysWithValues: AgentHooks.claudeEvents.map { ($0, [["hooks": [["type": "command", "command": hook("claude", $0)]]]]) })], "claude/hooks/hooks.json")
        try write(about.merging(["hooks": "hooks.json"]) { $1 }, "copilot/plugin.json")
        try write(
            ["version": 1, "hooks": Dictionary(uniqueKeysWithValues: AgentHooks.copilotEvents.map { ($0, [["type": "command", "bash": hook("copilot", $0), "timeoutSec": 10] as [String: Any]]) })]
                as [String: Any],
            "copilot/hooks.json")
        let codexHooks = AgentHooks.codexEvents.map { event in
            "-c " + shellQuote("hooks.\(event)=[{hooks=[{type=\"command\",command=\(AgentHooks.tomlString(hook("codex", event)))}]}]")
        }.joined(separator: " ")
        let ask = shellQuote(
            "Do these one after another, one tool call each, and nothing else: run `sleep 3` in the shell; read a.txt; edit a.txt so that one becomes two; start one subagent that runs `sleep 5` in the shell and says ok, and wait for it; then run `sleep 50` in the shell, in the foreground."
        )
        let place = { (agent: String) in URL(fileURLWithPath: trusted).appendingPathComponent(agent) }
        let agents = [
            "claude":
                "--model haiku --effort low --strict-mcp-config --permission-mode acceptEdits --plugin-dir \(shellQuote(plugin.path))/claude --allowedTools 'Bash(sleep:*)' Read Edit Agent -- \(ask)",
            "copilot": "--model claude-haiku-4.5 --plugin-dir \(shellQuote(plugin.path))/copilot --allow-all-tools -i \(ask)",
            "codex":
                "-m gpt-6-luna -c 'model_reasoning_effort=\"low\"' -c \(shellQuote("projects={\"\(place("codex").path)\"={trust_level=\"trusted\"}}")) --dangerously-bypass-hook-trust --sandbox workspace-write --ask-for-approval never \(codexHooks) \(ask)",
        ]
        for (agent, flags) in agents {
            try FileManager.default.createDirectory(at: place(agent), withIntermediateDirectories: true)
            try "one\n".write(to: place(agent).appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            let bin = folder.root.appendingPathComponent(agent)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            let script = bin.appendingPathComponent(agent)
            try "#!/bin/zsh -l\nexec \(agent) \(flags)\n".write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            connection.send(.create(CreateRequest(command: script.path, cwd: place(agent).path, title: agent, size: TermSize(cols: 100, rows: 40))))
        }
        XCTAssertTrue(ReviewCore.spin { sessions.count == 3 })
        var stopped: Set<SessionID> = []
        for one in sessions { connection.send(.attach(session: one.id, size: one.size)) }
        ReviewCore.spin(75) {
            for one in sessions where !stopped.contains(one.id) && told[one.id]?.contains(where: { $0.contains("subagent") }) == true {
                // The long command, once the subagent is over.
                guard one.doing == "running a command" else { continue }
                stopped.insert(one.id)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { connection.sendInput(Data([0x1b]), to: one.id) }
            }
            return sessions.allSatisfy { told[$0.id]?.last == "interrupted" || stopped.contains($0.id) && $0.doing == nil }
        }
        for one in sessions { print("WORK \(one.title): \(told[one.id] ?? [])") }
        for one in sessions {
            // Codex edits with a command of its shell.
            for wanted in ["running a command", "1 subagent"] + (one.title == "codex" ? [] : ["editing files"]) {
                XCTAssertTrue(told[one.id]?.contains { $0.contains(wanted) } == true, "\(one.title): \(wanted)")
            }
        }
    }

    /// A host from before 2.0 that runs on after an update reads the latest
    /// event in the very file it named.
    func testAnEarlierHostFindsTheLatestEvent() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("session-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        for event in ["PreToolUse", "Stop"] { AgentHooks.save(Data("{}".utf8), agent: "claude", event: event, to: file.path) }
        let record = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        XCTAssertEqual(record?["event"] as? String, "Stop")
    }
}

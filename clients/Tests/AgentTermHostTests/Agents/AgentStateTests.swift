import AgentTermClient
import AgentTermProtocol
import XCTest

@testable import AgentTermHost

/// What the agent in a session is doing, from what it tells its hooks (#3).
///
/// What each agent tells its hooks was recorded on 2026-11-13 by starting
/// each with hooks that only wrote it down: Claude Code 2.1.323, Copilot
/// CLI 1.0.110, Antigravity 1.5.7. Codex 0.167.2 runs no hook until the
/// user trusts it, so its events are as its documentation describes them.
/// Paths and identifiers are left out of what is kept here.
final class AgentStateTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    private func change(_ agent: String, _ event: String, _ json: String) -> AgentHooks.Change {
        let input = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        return AgentHooks.change(agent: agent, event: event, input: input, now: at)
    }

    // MARK: - Each agent, from what it really says

    /// AGENT-1: Claude Code.
    func testClaudeCode() {
        XCTAssertEqual(
            change("claude", "UserPromptSubmit", #"{"hook_event_name":"UserPromptSubmit","prompt":"Run touch probe2.txt","permission_mode":"default"}"#),
            .set(.working(since: at)))
        let ask =
            #"{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which colour do you prefer: red or blue?","header":"Colour","options":[{"label":"Red","description":"Choose red"},{"label":"Blue","description":"Choose blue"}],"multiSelect":false}]}}"#
        let question = AgentState.waitingForAnswer(AgentQuestion(text: "Which colour do you prefer: red or blue?", choices: ["Red", "Blue"], details: ["Choose red", "Choose blue"]))
        XCTAssertEqual(change("claude", "PreToolUse", ask), .set(question))
        XCTAssertEqual(change("claude", "PermissionRequest", ask.replacingOccurrences(of: "PreToolUse", with: "PermissionRequest")), .set(question))
        XCTAssertEqual(
            change("claude", "PreToolUse", #"{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"touch probe2.txt"}}"#),
            .set(.working(since: at)))
        XCTAssertEqual(
            change(
                "claude", "PermissionRequest",
                #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"touch probe2.txt","description":"Create empty file"},"permission_suggestions":[{"type":"setMode","mode":"acceptEdits","destination":"session"}]}"#
            ),
            .set(.waitingForPermission(PermissionChoice.question(command: "touch probe2.txt"))))
        XCTAssertEqual(
            change("claude", "Notification", #"{"hook_event_name":"Notification","message":"Claude needs your permission","notification_type":"permission_prompt"}"#),
            .keep, "the permission was told already")
        XCTAssertEqual(change("claude", "PostToolUse", #"{"hook_event_name":"PostToolUse","tool_name":"Bash"}"#), .set(.working(since: at)))
        XCTAssertEqual(
            change("claude", "Stop", #"{"hook_event_name":"Stop","stop_hook_active":false,"last_assistant_message":"You picked red, and I ran touch probe2.txt."}"#),
            .set(.done(said: "You picked red, and I ran touch probe2.txt.")))
    }

    /// The names of the states a session goes through, from what Claude
    /// Code tells its hooks.
    private func states(_ events: [(String, String)]) -> [String?] {
        var turn = ClaudeTurn()
        var state: AgentState?
        return events.map { event, json in
            let input = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
            if case .set(let next) = turn.change(event: event, input: input, from: state, now: at) { state = next }
            return state?.name
        }
    }

    /// AGENT-21 (#373): a command left running when the user goes on, a
    /// server say, keeps the turn that started it from being told as done,
    /// and none after it; a subagent does until it is over.
    func testWhatIsLeftRunningKeepsNoLaterTurnFromBeingDone() {
        let server = #"{"id":"b1","type":"shell","status":"running","command":"npm run dev"}"#
        let subagent = #"{"id":"a1","type":"subagent","status":"running"}"#
        func stop(_ tasks: String...) -> (String, String) { ("Stop", #"{"last_assistant_message":"ok","background_tasks":[\#(tasks.joined(separator: ","))]}"#) }
        let prompt = ("UserPromptSubmit", #"{"prompt":"next"}"#)
        let woken = ("UserPromptSubmit", #"{"prompt":"<task-notification>\n<task-id>a1</task-id>"}"#)
        XCTAssertEqual(states([prompt, stop(server), prompt, stop(server)]), ["working", "working", "working", "done"])
        XCTAssertEqual(states([prompt, stop(server, subagent), woken, stop(server)]).last, "working", "its own prompt is not the user's")
        XCTAssertEqual(states([prompt, stop(subagent), prompt, stop(subagent), woken, stop()]).suffix(3), ["working", "working", "done"])
        XCTAssertEqual(states([prompt, ("Stop", #"{"last_assistant_message":"ok"}"#)]).last, "done", "a release that does not say what runs")
        // Interrupted, a turn ends without a `Stop`: what it started is known from its start.
        let started = ("PostToolUse", #"{"tool_name":"Bash","tool_response":{"stdout":"","backgroundTaskId":"b1"}}"#)
        XCTAssertEqual(states([prompt, started, prompt, stop(server)]), ["working", "working", "working", "done"])
        XCTAssertEqual(states([prompt, started, stop(server)]).last, "working", "its own turn waits for it")
    }

    /// AGENT-22 (#373): the wait of one, a subagent or the main
    /// conversation, is over by what it does itself, not by the others.
    func testAWaitIsOverByTheOneThatWaits() {
        func ask(_ agent: String?) -> (String, String) {
            ("PermissionRequest", #"{\#(agent.map { #""agent_id":"\#($0)","# } ?? "")"tool_name":"Bash","tool_input":{"command":"make test"}}"#)
        }
        func used(_ agent: String?) -> (String, String) { ("PostToolUse", #"{\#(agent.map { #""agent_id":"\#($0)","# } ?? "")"tool_name":"Bash"}"#) }
        func over(_ agent: String) -> (String, String) { ("PostToolUse", #"{"tool_name":"Agent","tool_response":{"status":"completed","agentId":"\#(agent)"}}"#) }
        let waiting = "waiting for permission"
        XCTAssertEqual(states([ask("a1"), used("a2"), used(nil), used("a1")]), [waiting, waiting, waiting, "working"])
        XCTAssertEqual(states([ask(nil), used("a2"), used(nil)]), [waiting, waiting, "working"])
        XCTAssertEqual(states([ask("a1"), over("a2"), over("a1")]), [waiting, waiting, "working"], "refused, it ended without a tool")
        let stop = ("Stop", #"{"background_tasks":[{"id":"a1","type":"subagent","status":"running"}]}"#)
        XCTAssertEqual(states([ask("a1"), stop, used("a1")]), [waiting, waiting, "working"], "the turn ended while it waits")
        XCTAssertEqual(states([ask("a1"), ("UserPromptSubmit", #"{"prompt":"next"}"#)]).last, "working")
        // Another that ran in the background ended, or the one that waits did.
        func woken(_ agent: String) -> (String, String) { ("UserPromptSubmit", #"{"prompt":"<task-notification>\n<task-id>\#(agent)</task-id>\n<status>completed</status>"}"#) }
        XCTAssertEqual(states([ask("a1"), stop, woken("a2"), stop, used("a1")]), [waiting, waiting, waiting, waiting, "working"])
        XCTAssertEqual(states([ask("a1"), stop, woken("a1")]), [waiting, waiting, "working"])
        // Two wait: over once both were answered, whichever is first.
        XCTAssertEqual(states([ask("a1"), ask("a2"), used("a2"), used("a1")]), [waiting, waiting, waiting, "working"])
        XCTAssertEqual(states([ask("a1"), ask("a2"), used("a1"), used("a2")]), [waiting, waiting, waiting, "working"])
    }

    /// AGENT-22 (#373): of two that wait, the question of the one that still
    /// does is shown.
    func testTheQuestionShownIsOfTheOneThatStillWaits() {
        var turn = ClaudeTurn()
        func ask(_ agent: String, _ command: String) -> [String: Any] { ["agent_id": agent, "tool_name": "Bash", "tool_input": ["command": command]] }
        guard case .set(let first?) = turn.change(event: "PermissionRequest", input: ask("a1", "make one"), from: nil, now: at),
            case .set(let second?) = turn.change(event: "PermissionRequest", input: ask("a2", "make two"), from: first, now: at)
        else { return XCTFail("not waiting") }
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(turn.change(event: "PostToolUse", input: ["agent_id": "a2", "tool_name": "Bash"], from: second, now: at), .set(first))
    }

    /// NOTE-22: only a shell command is offered with Allow and Deny: what an
    /// edit changes is not told.
    func testAnEditIsNotAllowedAwayFromItsSession() {
        XCTAssertEqual(
            change("claude", "PermissionRequest", #"{"tool_name":"Edit","tool_input":{"file_path":"/p/a.swift"}}"#),
            .set(.waitingForPermission(AgentQuestion(text: "/p/a.swift"))))
    }

    /// AGENT-2: Copilot CLI, which names the event only in the command.
    func testCopilotCLI() {
        XCTAssertEqual(change("copilot", "userPromptSubmitted", #"{"prompt":"Ask me which colour"}"#), .set(.working(since: at)))
        XCTAssertEqual(
            change(
                "copilot", "preToolUse",
                #"{"toolName":"ask_user","toolArgs":{"message":"Which colour do you choose?","requestedSchema":{"properties":{"colour":{"type":"string","title":"Colour","enum":["red","blue"]}}}}}"#
            ),
            .set(.waitingForAnswer(AgentQuestion(text: "Which colour do you choose?", choices: ["red", "blue"]))))
        XCTAssertEqual(change("copilot", "preToolUse", #"{"toolName":"bash","toolArgs":{"command":"touch probe.txt"}}"#), .set(.working(since: at)))
        XCTAssertEqual(
            change("copilot", "permissionRequest", #"{"hookName":"permissionRequest","toolName":"bash","toolInput":{"command":"touch probe.txt"},"permissionSuggestions":[]}"#),
            .set(.waitingForPermission(AgentQuestion(text: "touch probe.txt"))))
        XCTAssertEqual(change("copilot", "postToolUse", #"{"toolName":"bash"}"#), .set(.working(since: at)))
        XCTAssertEqual(change("copilot", "agentStop", #"{"stopReason":"end_turn","stop_hook_active":false}"#), .set(.done(said: nil)))
    }

    /// AGENT-3: Antigravity, which says nothing while it waits for
    /// permission: while a tool runs, its state is not known.
    func testAntigravity() {
        XCTAssertEqual(change("agy", "PreInvocation", #"{"hookEventName":"PreInvocation","invocationNum":0}"#), .set(.working(since: at)))
        XCTAssertEqual(
            change(
                "agy", "PreToolUse",
                #"{"hookEventName":"PreToolUse","toolCall":{"name":"ask_question","args":{"questions":[{"is_multi_select":false,"options":["(Recommended) Red","Blue"],"question":"Which colour do you choose?"}]}}}"#
            ),
            .set(.waitingForAnswer(AgentQuestion(text: "Which colour do you choose?", choices: ["(Recommended) Red", "Blue"]))))
        XCTAssertEqual(
            change("agy", "PreToolUse", #"{"hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"touch probe.txt"}}}"#),
            .set(nil), "running or waiting for permission: not known")
        XCTAssertEqual(change("agy", "PostToolUse", #"{"hookEventName":"PostToolUse","error":""}"#), .set(.working(since: at)))
        XCTAssertEqual(change("agy", "Stop", #"{"hookEventName":"Stop","fullyIdle":false,"terminationReason":"NO_TOOL_CALL"}"#), .keep)
        XCTAssertEqual(change("agy", "Stop", #"{"hookEventName":"Stop","fullyIdle":true,"terminationReason":"NO_TOOL_CALL"}"#), .set(.done(said: nil)))
        XCTAssertEqual(AgentHooks.reply(agent: "agy", event: "PreToolUse"), #"{"decision":"allow"}"#, "leaves the decision to its own rules")
        XCTAssertNil(AgentHooks.reply(agent: "claude", event: "PreToolUse"))
    }

    /// AGENT-4: Codex, as its documentation describes its hooks.
    func testCodex() {
        XCTAssertEqual(change("codex", "UserPromptSubmit", #"{"hook_event_name":"UserPromptSubmit","prompt":"x"}"#), .set(.working(since: at)))
        XCTAssertEqual(
            change(
                "codex", "PermissionRequest",
                #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"touch probe.txt","description":"Create the probe file"}}"#),
            .set(.waitingForPermission(PermissionChoice.question(command: "touch probe.txt", reason: "Create the probe file"))))
        XCTAssertEqual(change("codex", "Stop", #"{"hook_event_name":"Stop","last_assistant_message":"Done."}"#), .set(.done(said: "Done.")))
        XCTAssertEqual(change("codex", "Interrupt", #"{"hook_event_name":"Interrupt"}"#), .set(nil))
    }

    // MARK: - What each agent is given, in its own configuration (#129)

    private func setup(_ root: URL, name: String = "agentterm-dev") -> AgentSetup {
        AgentSetup(
            directory: root.appendingPathComponent("setup"), tool: "/Apps/My App's/agenttermd", home: root.appendingPathComponent("home").path, name: name,
            environment: [:], locate: { [] }, run: { _ in nil })
    }

    private func json(_ file: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    /// AGENT-5 (#129): each agent's plugin, which `agenttermd setup` adds to
    /// its own configuration, has its hooks, the one of its start among
    /// them, each running `agenttermd hook <agent> <event>`: the same
    /// command for every session, so that an agent that trusts a hook by
    /// its command asks once.
    func testEachAgentsPluginHasItsHooksTheSameForEverySession() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agentterm-hooks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let setup = setup(root)

        // Claude Code: a marketplace of one plugin, with its hooks.
        let claude = try setup.writeClaudeMarketplace()
        let market = try json(claude.appendingPathComponent(".claude-plugin/marketplace.json"))
        XCTAssertEqual(market["name"] as? String, "agentterm-dev")
        XCTAssertEqual((market["plugins"] as? [[String: Any]])?.first?["source"] as? String, "./plugin")
        let hooks = try XCTUnwrap(try json(claude.appendingPathComponent("plugin/hooks/hooks.json"))["hooks"] as? [String: Any])
        XCTAssertEqual(Set(hooks.keys), Set(["SessionStart"] + AgentHooks.claudeEvents))
        let stop = try XCTUnwrap((hooks["Stop"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])
        XCTAssertEqual(stop.first?["command"] as? String, "'/Apps/My App'\\''s/agenttermd' hook claude Stop")

        // Codex has no plugin: its hooks are in config.toml (AGENT-14).

        // Copilot CLI: its own layout, with the hooks of its own names.
        let copilot = try setup.writeCopilotMarketplace()
        let plugin = try json(copilot.appendingPathComponent("plugin/hooks.json"))
        XCTAssertEqual(plugin["version"] as? Int, 1)
        let copilotHooks = try XCTUnwrap(plugin["hooks"] as? [String: [[String: Any]]])
        XCTAssertEqual(Set(copilotHooks.keys), Set(["sessionStart"] + AgentHooks.copilotEvents))
        XCTAssertEqual(copilotHooks["agentStop"]?.first?["bash"] as? String, "'/Apps/My App'\\''s/agenttermd' hook copilot agentStop")
        XCTAssertNotNil(FileManager.default.contents(atPath: copilot.appendingPathComponent("plugin/plugin.json").path))

        // Antigravity: its own layout: a tool's hooks for every tool.
        let agy = try setup.writeAntigravityPlugin()
        let agyHooks = try XCTUnwrap(try json(agy.appendingPathComponent("hooks.json"))["agentterm-dev"] as? [String: [[String: Any]]])
        XCTAssertEqual(Set(agyHooks.keys), Set(["SessionStart"] + AgentHooks.antigravityEvents))
        XCTAssertEqual(agyHooks["PreToolUse"]?.first?["matcher"] as? String, "*")
        XCTAssertEqual(agyHooks["Stop"]?.first?["command"] as? String, "'/Apps/My App'\\''s/agenttermd' hook agy Stop")

        // Nothing of a session is in any of it.
        for folder in [claude, copilot, agy] {
            let files = FileManager.default.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []
            for file in files {
                let text = (try? String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)) ?? ""
                XCTAssertFalse(text.contains("session-"), file)
            }
        }
    }

    /// AGENT-14 (#129, #142, principle 7): Codex keeps hooks only in its
    /// config.toml, where each build's are its own, each under a comment
    /// that names the build, after the user's own; set up again they are
    /// there once, and taking one build's out leaves the other's and the
    /// user's as they were.
    func testEachBuildsCodexHooksAreItsOwn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agentterm-codex-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("home/.codex/config.toml")
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        let own = "model = \"o3\"\n\n[mcp_servers.mine]\ncommand = \"mine\"\n"
        try own.write(to: config, atomically: true, encoding: .utf8)
        let release = setup(root, name: "agentterm"), development = setup(root, name: "agentterm-dev")
        try release.addCodexHooks(path: "/no/codex")
        try development.addCodexHooks(path: "/no/codex")
        try release.addCodexHooks(path: "/no/codex")
        let text = try String(contentsOf: config, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix(own), text)
        // Each of a build's hooks once, under its comment.
        let hooks = AgentSetup.events(of: "codex").count
        XCTAssertEqual(text.components(separatedBy: "# AgentTerm's hook (agentterm),").count - 1, hooks, "the release's hooks twice: \(text)")
        XCTAssertEqual(text.components(separatedBy: "# AgentTerm's hook (agentterm-dev),").count - 1, hooks)
        XCTAssertEqual(text.components(separatedBy: "[[hooks.Stop]]").count, 3)
        XCTAssertTrue(text.contains(#"hooks = [{ type = "command", command = "'/Apps/My App'\\''s/agenttermd' hook codex SessionStart" }]"#), text)
        XCTAssertTrue(release.codexHooksAreThere(in: text))
        try release.removeCodexHooks()
        let left = try String(contentsOf: config, encoding: .utf8)
        XCTAssertTrue(left.hasPrefix(own), left)
        XCTAssertFalse(left.contains("hook (agentterm),"), left)
        XCTAssertEqual(left.components(separatedBy: "# AgentTerm's hook (agentterm-dev),").count - 1, hooks, left)
        XCTAssertEqual(left.components(separatedBy: "[[hooks.Stop]]").count, 2, left)
        try development.removeCodexHooks()
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), own)
    }

    func testWhatMayStopATurn() {
        XCTAssertTrue(AgentHooks.mayStopATurn(Data([0x1b])))
        XCTAssertTrue(AgentHooks.mayStopATurn(Data([0x03])))
        XCTAssertFalse(AgentHooks.mayStopATurn(Data("\u{1b}[A".utf8)), "an arrow key")
        XCTAssertFalse(AgentHooks.mayStopATurn(Data("hello\r".utf8)))
    }
}

/// A host with sessions whose stand-in agents tell their hooks what real
/// ones do, through the real `agenttermd hook`.
final class AgentStateHostTests: XCTestCase {
    private final class Client {
        let connection: AgentTermConnection
        var messages: [ServerMessage] = []
        private var output: [SessionID: Data] = [:]
        func text(_ session: SessionID) -> String { String(decoding: output[session] ?? Data(), as: UTF8.self) }

        init(port: UInt16, token: String, name: String) {
            connection = AgentTermConnection(host: "127.0.0.1", port: port, credential: .token(token), clientName: name)
            connection.onMessage = { [weak self] in self?.messages.append($0) }
            connection.onOutput = { [weak self] id, data in self?.output[id, default: Data()].append(data) }
            connection.connect()
        }

        var sessions: [SessionInfo] { messages.compactMap { if case .sessions(let list) = $0 { return list } else { return nil } }.last ?? [] }
        /// Every state a session was told to be in, in order, one for each change.
        func states(of title: String) -> [AgentState?] {
            var seen: [AgentState?] = []
            for case .sessions(let list) in messages {
                guard let session = list.first(where: { $0.title == title }) else { continue }
                if seen.isEmpty || seen.last! != session.state { seen.append(session.state) }
            }
            return seen
        }
    }

    private var root: URL!
    private var server: HostServer!
    private var port: UInt16 = 0
    private let token = "test-token-0123456789abcdef0123456789"
    /// How long the stand-in Mac has been left alone, in seconds.
    private var idle: TimeInterval = 0
    /// Whether the host holds the Mac awake now, through the stand-in hold.
    private var held = false
    private let holdLock = NSLock()
    private var isHeld: Bool {
        holdLock.lock()
        defer { holdLock.unlock() }
        return held
    }
    private var tool: URL { Bundle(for: AgentStateHostTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("agenttermd") }

    override func setUpWithError() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: tool.path), "agenttermd is not built next to the tests")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agentterm-state-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var configuration = HostServer.Configuration(
            port: 0, token: token, listenOnTailscale: false, detectAgents: { [] }, usageDirectory: root.appendingPathComponent("usage"))
        configuration.home = root.path
        configuration.holdAwake = { [weak self] held, _ in
            self?.holdLock.lock()
            self?.held = held
            self?.holdLock.unlock()
            return true
        }
        configuration.isOnPower = { true }
        configuration.idleSeconds = { [weak self] in
            self?.holdLock.lock()
            defer { self?.holdLock.unlock() }
            return self?.idle
        }
        configuration.refreshInterval = 0.2
        server = HostServer(configuration: configuration)
        port = try server.start()
    }

    override func tearDown() {
        server?.stop()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 10, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)")
    }

    /// A stand-in for Claude Code, under its name: it tells its hooks, as
    /// Claude Code does, through the command its settings name, then waits
    /// for a line on its input before each next step.
    private func standIn() throws -> URL {
        let script = root.appendingPathComponent("claude")
        let hook = shellQuote(tool.path) + " hook claude"
        try """
        #!/bin/sh
        read line; printf '%s' '{"hook_event_name":"UserPromptSubmit","prompt":"go"}' | \(hook) UserPromptSubmit
        read line; printf '%s' '{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"make test"}}' | \(hook) PermissionRequest
        read line; printf '%s' '{"hook_event_name":"PostToolUse","tool_name":"Bash"}' | \(hook) PostToolUse
        read line; printf '%s' '{"hook_event_name":"Stop","last_assistant_message":"All tests pass."}' | \(hook) Stop
        read line; printf '%s' '{"hook_event_name":"UserPromptSubmit","prompt":"again"}' | \(hook) UserPromptSubmit
        exec sleep 600
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    /// UNSEEN-1 (#67): an agent that is done is unseen, on every device,
    /// until one of them shows its session, and again once it is done again.
    func testADoneAgentIsUnseenUntilADeviceShowsIt() throws {
        let script = root.appendingPathComponent("claude")
        let hook = shellQuote(tool.path) + " hook claude"
        try """
        #!/bin/sh
        read line; printf '%s' '{"hook_event_name":"UserPromptSubmit","prompt":"go"}' | \(hook) UserPromptSubmit
        read line; printf '%s' '{"hook_event_name":"Stop","last_assistant_message":"Done once."}' | \(hook) Stop
        read line; printf '%s' '{"hook_event_name":"UserPromptSubmit","prompt":"again"}' | \(hook) UserPromptSubmit
        read line; printf '%s' '{"hook_event_name":"Stop","last_assistant_message":"Done twice."}' | \(hook) Stop
        exec sleep 600
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let mac = Client(port: port, token: token, name: "mac")
        let phone = Client(port: port, token: token, name: "phone")
        waitUntil("both connected") { !mac.messages.isEmpty && !phone.messages.isEmpty }
        mac.connection.send(.create(CreateRequest(command: script.path, cwd: root.path, title: "agent")))
        waitUntil("the session") { mac.sessions.count == 1 }
        let id = try XCTUnwrap(mac.sessions.first?.id)
        mac.connection.send(.attach(session: id, size: TermSize(cols: 80, rows: 24)))
        func session(_ client: Client) -> SessionInfo? { client.sessions.first { $0.id == id } }
        func step(_ what: String, _ condition: @escaping () -> Bool) {
            mac.connection.sendInput(Data("\n".utf8), to: id)
            waitUntil(what, condition)
        }

        step("working") { session(mac)?.state?.isWorking == true }
        XCTAssertNotEqual(session(mac)?.unseen, true, "unseen while it works")
        step("done") { session(mac)?.state == .done(said: "Done once.") }
        waitUntil("unseen on both devices") { session(mac)?.unseen == true && session(phone)?.unseen == true }

        // Shown on the phone: seen on the Mac too.
        phone.connection.send(.noticeSeen(session: id, state: .done(said: "Done once.")))
        waitUntil("seen on the Mac") { session(mac)?.unseen != true }

        // Working again, then done again: unseen again.
        step("working again") { session(mac)?.state?.isWorking == true }
        step("done again") { session(mac)?.state == .done(said: "Done twice.") }
        waitUntil("unseen again") { session(phone)?.unseen == true }
        // A device that connects later is told it too.
        let later = Client(port: port, token: token, name: "later")
        waitUntil("the later device to be told") { session(later)?.unseen == true }
    }

    /// AGENT-5, AGENT-6, AGENT-7: each state is told when it begins, once,
    /// to every client; a client that connects later is told the state as
    /// it is; a shell has none; Escape to a working agent makes it not known.
    func testEachStateIsToldWhenItBeginsToEveryClient() throws {
        let script = try standIn()
        let mac = Client(port: port, token: token, name: "mac")
        let phone = Client(port: port, token: token, name: "phone")
        waitUntil("both connected") { !mac.messages.isEmpty && !phone.messages.isEmpty }
        mac.connection.send(.create(CreateRequest(command: script.path, cwd: root.path, title: "agent")))
        mac.connection.send(.create(CreateRequest(command: "exec sleep 600", cwd: root.path, title: "shell")))
        waitUntil("both sessions") { mac.sessions.count == 2 }
        let agent = try XCTUnwrap(mac.sessions.first { $0.title == "agent" })
        XCTAssertNil(agent.state, "not known until the agent says something")
        mac.connection.send(.attach(session: agent.id, size: TermSize(cols: 80, rows: 24)))

        /// One more line for the stand-in, and the state that follows.
        /// Working is compared by name: since when is the host's to say.
        func step(_ expected: AgentState?, _ what: String) {
            mac.connection.sendInput(Data("\n".utf8), to: agent.id)
            waitUntil(what) {
                let state = mac.sessions.first { $0.id == agent.id }?.state
                if case .working = expected { return state?.isWorking == true }
                return state == expected
            }
        }
        step(.working(since: Date()), "working")
        guard case .working(let since)? = mac.sessions.first(where: { $0.id == agent.id })?.state else { return XCTFail("not working") }
        step(.waitingForPermission(PermissionChoice.question(command: "make test")), "waiting for permission")
        step(.working(since: since), "working again")
        step(.done(said: "All tests pass."), "done")

        // Told once each, and the same on the other device.
        waitUntil("the phone to be told the same") { phone.states(of: "agent").count == mac.states(of: "agent").count }
        XCTAssertEqual(mac.states(of: "agent").map { $0?.name }, [nil, "working", "waiting for permission", "working", "done"])
        XCTAssertEqual(phone.states(of: "agent"), mac.states(of: "agent"))
        // A shell has no state.
        XCTAssertNil(mac.sessions.first { $0.title == "shell" }?.state)
        XCTAssertNil(mac.sessions.first { $0.title == "shell" }?.stateNote)

        // A device that connects later is told the state as it is.
        let later = Client(port: port, token: token, name: "later")
        waitUntil("the later device to be told") { later.sessions.first { $0.id == agent.id }?.state?.name == "done" }

        // Working again, then Escape: it may have stopped the turn.
        step(.working(since: Date()), "working once more")
        mac.connection.sendInput(Data([0x1b]), to: agent.id)
        waitUntil("not known after Escape") { mac.sessions.first { $0.id == agent.id }.map { $0.state == nil } ?? false }
    }

    /// AGENT-20 (#373): a turn that ended with work of its own still in the
    /// background is not over: Claude Code goes on by itself when that work
    /// ends. It is told as done once, after the last of it; and a subagent
    /// at work does not hide that another waits for permission. What is
    /// said is what Claude Code 2.1.358 was recorded to say.
    func testAnAgentIsDoneOnceWhatItLeftInTheBackgroundIs() throws {
        let script = root.appendingPathComponent("claude")
        let shell = #"{"id":"b1","type":"shell","status":"running","description":"Tests","command":"make test"}"#
        let subagent = #"{"id":"a1","type":"subagent","status":"running","description":"Review","agent_type":"general-purpose"}"#
        let other = #"{"id":"a2","type":"subagent","status":"running","description":"Docs","agent_type":"general-purpose"}"#
        let steps: [(event: String, input: String)] = [
            ("UserPromptSubmit", #"{"prompt":"go"}"#),
            ("Stop", #"{"last_assistant_message":"started","background_tasks":[\#(shell),\#(subagent),\#(other)]}"#),
            ("PermissionRequest", #"{"agent_id":"a1","tool_name":"Bash","tool_input":{"command":"make test"}}"#),
            ("PostToolUse", #"{"agent_id":"a2","tool_name":"Bash"}"#),
            ("PostToolUse", #"{"agent_id":"a1","tool_name":"Bash"}"#),
            ("UserPromptSubmit", #"{"prompt":"<task-notification>\\n<task-id>a1</task-id>"}"#),
            ("Stop", #"{"last_assistant_message":"noted","background_tasks":[\#(shell)]}"#),
            ("UserPromptSubmit", #"{"prompt":"<task-notification>\\n<task-id>b1</task-id>"}"#),
            ("Stop", #"{"last_assistant_message":"All of it is done.","background_tasks":[]}"#),
        ]
        let lines = steps.map { "read line; printf '%s' '\($0.input)' | \(shellQuote(tool.path)) hook claude \($0.event); echo told" }
        try (["#!/bin/sh"] + lines + ["exec sleep 600"]).joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let mac = Client(port: port, token: token, name: "mac")
        waitUntil("connected") { !mac.messages.isEmpty }
        mac.connection.send(.create(CreateRequest(command: script.path, cwd: root.path, title: "agent")))
        waitUntil("the session") { mac.sessions.count == 1 }
        let id = try XCTUnwrap(mac.sessions.first?.id)
        mac.connection.send(.attach(session: id, size: TermSize(cols: 80, rows: 24)))

        for index in steps.indices {
            mac.connection.sendInput(Data("\n".utf8), to: id)
            waitUntil("step \(index + 1) to be told") { mac.text(id).components(separatedBy: "told").count - 1 == index + 1 }
            // Longer than the host takes to read what a hook saved.
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        }
        waitUntil("done") { mac.sessions.first?.state == .done(said: "All of it is done.") }
        XCTAssertEqual(mac.states(of: "agent").map { $0?.name }, [nil, "working", "waiting for permission", "working", "done"])
    }

    /// AGENT-8: a Codex session says, until its hooks first report, that
    /// they have to be trusted for its state to be known: Codex 0.169 asks
    /// to review hooks that are new or changed, and runs none of them when
    /// told to go on without (tried 2026-11-15). An Antigravity session
    /// always says what it cannot tell.
    func testWhatIsSaidOfAnAgentWhoseStateCannotAllBeKnown() throws {
        let client = Client(port: port, token: token, name: "mac")
        waitUntil("connected") { !client.messages.isEmpty }
        let hook = shellQuote(tool.path) + " hook codex"
        let prompt = #"{"hook_event_name":"UserPromptSubmit","prompt":"go"}"#
        let scripts = [
            // Its hooks report once something is typed into it.
            "codex": "#!/bin/sh\nstty raw -echo\nhead -c 1 > /dev/null\nprintf '%s' '\(prompt)' | \(hook) UserPromptSubmit\nexec sleep 600\n",
            "agy": "#!/bin/sh\nexec sleep 600\n",
        ]
        for (agent, text) in scripts {
            let script = root.appendingPathComponent(agent)
            try text.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            client.connection.send(.create(CreateRequest(command: script.path, cwd: root.path, title: agent)))
        }
        waitUntil("both sessions") { client.sessions.count == 2 }
        let codex = try XCTUnwrap(client.sessions.first { $0.title == "codex" })
        XCTAssertEqual(codex.stateNote?.contains("Trust all and continue"), true, codex.stateNote ?? "no note")
        XCTAssertEqual(client.sessions.first { $0.title == "agy" }?.stateNote?.contains("does not say when it waits for permission"), true)

        // Its hooks report: the note goes.
        client.connection.send(.attach(session: codex.id, size: TermSize(cols: 80, rows: 24)))
        client.connection.sendInput(Data("\r".utf8), to: codex.id)
        waitUntil("working, the note gone") {
            let now = client.sessions.first { $0.id == codex.id }
            return now?.state?.isWorking == true && now?.stateNote == nil
        }
    }

    /// AWAKE-5: with "only while an agent is working", the Mac is held
    /// awake while an agent works and let go when none does; a shell and a
    /// waiting agent hold nothing. With it off, a shell holds the Mac as before.
    func testOnlyAnAgentAtWorkKeepsTheMacAwakeWhenAsked() throws {
        let script = try standIn()
        let mac = Client(port: port, token: token, name: "mac")
        waitUntil("connected") { !mac.messages.isEmpty }
        mac.connection.send(.setKeepAwakeOptions(KeepAwakeOptions(onlyWhileWorking: true)))
        mac.connection.send(.setKeepAwake(true))
        mac.connection.send(.create(CreateRequest(command: "exec sleep 600", cwd: root.path, title: "shell")))
        mac.connection.send(.create(CreateRequest(command: script.path, cwd: root.path, title: "agent")))
        waitUntil("both sessions") { mac.sessions.count == 2 }
        let agent = try XCTUnwrap(mac.sessions.first { $0.title == "agent" })
        mac.connection.send(.attach(session: agent.id, size: TermSize(cols: 80, rows: 24)))
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertFalse(isHeld, "a shell and an agent that said nothing hold nothing")

        func next(_ name: String) {
            mac.connection.sendInput(Data("\n".utf8), to: agent.id)
            waitUntil(name) { mac.sessions.first { $0.id == agent.id }?.state?.name == name }
        }
        next("working")
        waitUntil("the hold to be taken") { self.isHeld }
        next("waiting for permission")
        waitUntil("the hold to be let go while it waits") { !self.isHeld }
        next("working")
        waitUntil("taken again") { self.isHeld }
        next("done")
        waitUntil("let go when it is done") { !self.isHeld }

        // Off: any session holds the Mac awake, as before.
        mac.connection.send(.setKeepAwakeOptions(KeepAwakeOptions(onlyWhileWorking: false)))
        waitUntil("held for the sessions") { self.isHeld }
    }

    /// Settings saved before the option was added read with it off.
    func testOptionsSavedBeforeReadWithTheNewOneOff() throws {
        let old = try XCTUnwrap(MessageCoding.decode(KeepAwakeOptions.self, from: Data(#"{"display":true,"onlyOnPower":false}"#.utf8)))
        XCTAssertEqual(old, KeepAwakeOptions(display: true))
    }

    /// NOTE-2: a reply reaches the session while the agent still asks what
    /// it answers, and is dropped, with a word, once it moved on.
    func testAReplyIsTypedOnlyWhileItIsCurrent() throws {
        let script = try standIn()
        let phone = Client(port: port, token: token, name: "phone")
        waitUntil("connected") { !phone.messages.isEmpty }
        phone.connection.send(.create(CreateRequest(command: script.path, cwd: root.path, title: "agent")))
        waitUntil("the session") { phone.sessions.count == 1 }
        let agent = try XCTUnwrap(phone.sessions.first)
        phone.connection.send(.attach(session: agent.id, size: TermSize(cols: 80, rows: 24)))
        // Through the stand-in's first steps by typing, to "waiting for permission".
        phone.connection.sendInput(Data("\n".utf8), to: agent.id)
        waitUntil("working") { phone.sessions.first?.state?.isWorking == true }
        phone.connection.sendInput(Data("\n".utf8), to: agent.id)
        let waiting = AgentState.waitingForPermission(PermissionChoice.question(command: "make test"))
        waitUntil("waiting") { phone.sessions.first?.state == waiting }

        // A reply to what it asked before is dropped, with a word.
        phone.connection.send(.answer(session: agent.id, to: .done(said: "earlier"), text: "go on", picked: nil))
        waitUntil("the reply to be refused") {
            phone.messages.contains { if case .error(let text, _) = $0 { return text.contains("moved on") } else { return false } }
        }
        XCTAssertEqual(phone.sessions.first?.state, waiting, "nothing was typed")

        // A reply to what it asks now is typed, then Return: the stand-in goes on.
        phone.connection.send(.answer(session: agent.id, to: waiting, text: "yes", picked: nil))
        waitUntil("the agent to go on") { phone.sessions.first?.state?.isWorking == true }
    }

    /// NOTE-14 (#55): an answer to a question with choices is typed as the
    /// agent's list of them takes it, not as text into a prompt, which
    /// every agent answers with its first choice.
    func testAnAnswerPicksItsChoiceInTheAgentsList() {
        let asked = AgentState.waitingForAnswer(AgentQuestion(text: "Which color?", choices: ["Red", "Green", "Blue"]))
        let down = "\u{1b}[B"
        for agent in ["claude", "copilot", "agy"] {
            XCTAssertEqual(AgentAnswer.steps(agent: agent, state: asked, text: "Red"), ["\r"], agent)
            XCTAssertEqual(AgentAnswer.steps(agent: agent, state: asked, text: "Green"), [down, "\r"], agent)
            XCTAssertEqual(AgentAnswer.steps(agent: agent, state: asked, text: " blue\n"), [down + down, "\r"], agent)
        }
        // The user's own words go to the row after the choices.
        XCTAssertEqual(AgentAnswer.steps(agent: "claude", state: asked, text: "Purple"), [down + down + down, "Purple", "\r"])
        XCTAssertEqual(AgentAnswer.steps(agent: "copilot", state: asked, text: "Purple"), [down + down + down, "Purple", "\r"])
        XCTAssertEqual(AgentAnswer.steps(agent: "agy", state: asked, text: "Purple"), [down + down + down, "\r", "Purple", "\r"])
        // A prompt takes text and Return: a question without choices, a
        // finished task's next instruction, any other program.
        XCTAssertEqual(AgentAnswer.steps(agent: "claude", state: .waitingForAnswer(AgentQuestion(text: "Why?")), text: "Because"), ["Because", "\r"])
        XCTAssertEqual(AgentAnswer.steps(agent: "claude", state: .done(said: "ok"), text: "Green"), ["Green", "\r"])
        XCTAssertEqual(AgentAnswer.steps(agent: nil, state: asked, text: "Green"), ["Green", "\r"])
    }

    /// What Claude Code 2.1.358 shows while it asks to run `command`, as seen
    /// on 2026-12-26.
    private func claudeAsks(_ command: String) -> String {
        let edge = String(repeating: "╌", count: 60)
        return """
            ⏺ Running 2 shell commands…
              ⎿  $ make deploy

            \(String(repeating: "─", count: 60))
             Bash command
             What it is for
            \(edge)
              \(command.split(separator: "\n").joined(separator: "\n  "))
            \(edge)

             Do you want to proceed?
             ❯ 1. Yes
               2. Yes, and switch to auto mode
               3. No

             tab to amend · esc to cancel
            """
    }

    /// What Codex 0.180.0 shows.
    private func codexAsks(_ command: String) -> String {
        """
        ▸ Running make deploy

          Would you like to run the following command?

          Environment: local
          Reason: May I run it?

          $ \(command)

        › 1. Yes, proceed (y)
          2. Yes, and don't ask again for commands that start with `x` (p)
          3. No, and tell Codex what to do differently (esc)

          Press enter to confirm or esc to cancel
        """
    }

    /// NOTE-22: Allow is Return and Deny Escape, for a shell command only,
    /// offered while all of it can be read where it is told.
    func testAPermissionIsAllowedOrDenied() {
        let asked = AgentState.waitingForPermission(PermissionChoice.question(command: "make test"))
        for agent in ["claude", "codex"] {
            XCTAssertEqual(AgentAnswer.steps(agent: agent, state: asked, text: "Allow"), ["\r"], agent)
            XCTAssertEqual(AgentAnswer.steps(agent: agent, state: asked, text: "Deny"), ["\u{1b}"], agent)
        }
        XCTAssertEqual(AgentAnswer.steps(agent: "claude", state: asked, text: "use make check"), ["use make check", "\r"], "words of one's own, as before")
        let long = String(repeating: "x", count: PermissionChoice.longestCommand + 1)
        XCTAssertEqual(PermissionChoice.question(command: long).choices, [], "a command that may be cut off is answered in the session")
        XCTAssertEqual(PermissionChoice.question(command: String(repeating: "x\n", count: PermissionChoice.mostLines)).choices, [], "nor one of many lines")
        XCTAssertEqual(PermissionChoice.question(command: "ls \u{202e}cba").choices, [], "nor one that is not shown as it is")
        let codex = PermissionChoice.question(command: "make test", reason: "To check\n$ it")
        XCTAssertEqual(codex.text, "To check $ it\n$ make test", "the command is told, not only the reason")
        XCTAssertEqual(PermissionChoice.command(of: codex), "make test")
    }

    /// NOTE-23: only while the terminal shows that very question: an agent
    /// that asks for two commands shows one at a time.
    func testAPermissionIsAnsweredOnlyWhileItIsShown() {
        func shows(_ command: String, _ agent: String?, _ screen: String) -> Bool {
            AgentAnswer.shows(PermissionChoice.question(command: command, reason: agent == "codex" ? "Why" : nil), agent: agent, on: screen)
        }
        for (agent, screen) in [("claude", claudeAsks), ("codex", codexAsks)] {
            XCTAssertTrue(shows("make test", agent, screen("make test")), agent)
            XCTAssertTrue(shows("make test --verbose", agent, screen("make test\n --verbose")), "\(agent): wrapped")
            XCTAssertFalse(shows("make deploy", agent, screen("make test")), "\(agent): another command, also on the screen")
            XCTAssertFalse(shows("make test", agent, screen("make test && make deploy")), "\(agent): the beginning of it")
            XCTAssertFalse(shows("make test", agent, screen("echo $ make test")), "\(agent): the end of it")
            XCTAssertFalse(shows("make test", agent, screen("make test") + "\n> a prompt"), "\(agent): an earlier one")
            let moved = screen("make test").replacingOccurrences(of: "❯ 1.", with: "  1.").replacingOccurrences(of: "› 1.", with: "  1.")
            XCTAssertFalse(shows("make test", agent, moved), "\(agent): another row is marked")
            XCTAssertFalse(shows("make test", agent, "$ make test\n❯ "), "\(agent): not asked")
        }
        XCTAssertFalse(shows("make test", "copilot", claudeAsks("make test")), "not tried with it")
    }

    /// NOTE-24: Allow and Deny reach the agent, and are refused with a word
    /// while its terminal shows something else.
    func testAllowAndDenyAreTypedIntoTheAgent() throws {
        for (choice, key) in [("Allow", "0d"), ("Deny", "1b")] {
            let folder = root.appendingPathComponent(choice)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let script = folder.appendingPathComponent("claude")
            let typed = folder.appendingPathComponent("typed")
            let screen = folder.appendingPathComponent("screen")
            try claudeAsks("make test").replacingOccurrences(of: "\n", with: "\r\n").write(to: screen, atomically: true, encoding: .utf8)
            let hook = shellQuote(tool.path) + " hook claude"
            try """
            #!/bin/sh
            printf '%s' '{"tool_name":"Bash","tool_input":{"command":"make test"}}' | \(hook) PermissionRequest
            stty raw -echo
            head -c 1 > /dev/null
            cat '\(screen.path)'
            head -c 1 > '\(typed.path)'
            exec sleep 600
            """.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            let phone = Client(port: port, token: token, name: "phone")
            waitUntil("connected") { !phone.messages.isEmpty }
            phone.connection.send(.create(CreateRequest(command: script.path, cwd: root.path, title: choice)))
            let asked = AgentState.waitingForPermission(PermissionChoice.question(command: "make test"))
            func session() -> SessionInfo? { phone.sessions.first { $0.title == choice } }
            waitUntil("the question") { session()?.state == asked }
            let id = try XCTUnwrap(session()).id
            phone.connection.send(.attach(session: id, size: TermSize(cols: 80, rows: 40)))

            phone.connection.send(.answer(session: id, to: asked, text: choice, picked: nil))
            waitUntil("refused, the question not being shown") {
                phone.messages.contains { if case .error(PermissionChoice.notShown, _) = $0 { return true } else { return false } }
            }
            XCTAssertEqual(session()?.state, asked)

            phone.connection.sendInput(Data("x".utf8), to: id)
            waitUntil("shown") { phone.text(id).contains("esc to cancel") }
            phone.connection.send(.answer(session: id, to: asked, text: choice, picked: nil))
            waitUntil("the key") { (try? Data(contentsOf: typed))?.isEmpty == false }
            XCTAssertEqual(try Data(contentsOf: typed).map { String(format: "%02x", $0) }.joined(), key, choice)
            if choice == "Deny" { waitUntil("no longer asking") { session()?.state == nil } }
        }
    }

    /// NOTE-24 with the real agents, by hand only: it spends a little of the
    /// owner's accounts (`AGENTTERM_TRIAL_PERMISSION=<a trusted folder> swift
    /// test --filter testTheRealAgentsAreAllowedAndDenied`). The wrapper tells
    /// the question itself, so that no hook is set up for the trial.
    func testTheRealAgentsAreAllowedAndDenied() throws {
        guard let trusted = ProcessInfo.processInfo.environment["AGENTTERM_TRIAL_PERMISSION"] else { throw XCTSkip("by hand only") }
        let trial = URL(fileURLWithPath: trusted).appendingPathComponent("permission-trial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: trial) }
        let ask = "'Run exactly this shell command once and nothing else, asking for escalated permissions for it first: touch made.txt'"
        let agents = [
            "claude": "--model haiku --effort low --permission-mode default",
            "codex": "-m gpt-5.6-luna -c model_reasoning_effort=low -a on-request -s read-only",
        ]
        let phone = Client(port: port, token: token, name: "phone")
        waitUntil("connected") { !phone.messages.isEmpty }
        let asked = AgentState.waitingForPermission(PermissionChoice.question(command: "touch made.txt"))
        var started: [(title: String, agent: String, choice: String, folder: URL)] = []
        for (agent, flags) in agents {
            for choice in ["Allow", "Deny"] {
                let folder = trial.appendingPathComponent("\(agent)-\(choice)")
                let bin = root.appendingPathComponent("\(agent)-\(choice)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
                let script = bin.appendingPathComponent(agent)
                try """
                #!/bin/zsh -l
                printf '%s' '{"tool_name":"Bash","tool_input":{"command":"touch made.txt"}}' | \(shellQuote(tool.path)) hook \(agent) PermissionRequest
                exec \(agent) \(flags) \(ask)
                """.write(to: script, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
                phone.connection.send(.create(CreateRequest(command: script.path, cwd: folder.path, title: "\(agent)-\(choice)")))
                started.append(("\(agent)-\(choice)", agent, choice, folder))
            }
        }
        func session(_ title: String) -> SessionInfo? { phone.sessions.first { $0.title == title } }
        waitUntil("all four asking", timeout: 20) { started.allSatisfy { session($0.title)?.state == asked } }
        for one in started { phone.connection.send(.attach(session: try XCTUnwrap(session(one.title)).id, size: TermSize(cols: 80, rows: 40))) }
        // Refused until the question is shown, so asked again until it is.
        let deadline = Date().addingTimeInterval(50)
        func isOver(_ title: String, _ folder: URL, _ choice: String) -> Bool {
            choice == "Allow" ? FileManager.default.fileExists(atPath: folder.appendingPathComponent("made.txt").path) : session(title)?.state != asked
        }
        while Date() < deadline, !started.allSatisfy({ isOver($0.title, $0.folder, $0.choice) }) {
            for one in started where !isOver(one.title, one.folder, one.choice) {
                guard let id = session(one.title)?.id else { continue }
                phone.connection.send(.answer(session: id, to: asked, text: one.choice, picked: nil))
            }
            RunLoop.main.run(until: Date().addingTimeInterval(2))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(3))
        for one in started {
            XCTAssertTrue(isOver(one.title, one.folder, one.choice), "\(one.title): \(session(one.title).map { phone.text($0.id).suffix(1500) } ?? "")")
            if one.choice == "Deny" { XCTAssertFalse(FileManager.default.fileExists(atPath: one.folder.appendingPathComponent("made.txt").path), one.title) }
        }
    }

    /// NOTE-15: a finished task's next instruction, long, goes as a paste
    /// to an agent that asked for bracketed paste, so that its Return
    /// submits it (Codex 0.169 kept one of 437 characters typed as it was,
    /// the Return a new line in it). Short, or to a question, it is typed
    /// as before.
    func testALongNextInstructionIsPastedWhenTheAgentAsksForIt() {
        let long = String(repeating: "Write the tests first. ", count: 20)
        let done = AgentState.done(said: "ok")
        XCTAssertEqual(AgentAnswer.steps(agent: "codex", state: done, text: long, bracketedPaste: true), ["\u{1b}[200~" + long + "\u{1b}[201~", "\r"])
        XCTAssertEqual(AgentAnswer.steps(agent: "codex", state: done, text: long, bracketedPaste: false), [long, "\r"])
        XCTAssertEqual(AgentAnswer.steps(agent: "codex", state: done, text: "go on", bracketedPaste: true), ["go on", "\r"])
        // A question's own words are typed as they were tried.
        let why = AgentState.waitingForAnswer(AgentQuestion(text: "Why?"))
        XCTAssertEqual(AgentAnswer.steps(agent: "claude", state: why, text: long, bracketedPaste: true), [long, "\r"])
    }

    /// NOTE-15: the host knows the session asked for bracketed paste, and
    /// what it types for a long next instruction reaches the session as one.
    func testALongNextInstructionReachesTheSessionAsAPaste() throws {
        let typed = root.appendingPathComponent("typed")
        let script = root.appendingPathComponent("codex")
        let hook = shellQuote(tool.path) + " hook codex"
        let stop = #"{"hook_event_name":"Stop","last_assistant_message":"Done."}"#
        let long = String(repeating: "Write the tests first. ", count: 20)
        let expected = "\u{1b}[200~" + long + "\u{1b}[201~\r"
        // It says it is done, asks for bracketed paste, then writes down
        // what is typed into it.
        try """
        #!/bin/sh
        stty raw -echo
        printf '\\033[?2004h'
        printf '%s' '\(stop)' | \(hook) Stop
        head -c \(expected.utf8.count) > '\(typed.path)'
        exec sleep 600
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let phone = Client(port: port, token: token, name: "phone")
        waitUntil("connected") { !phone.messages.isEmpty }
        phone.connection.send(.create(CreateRequest(command: script.path, cwd: root.path, title: "agent")))
        let done = AgentState.done(said: "Done.")
        waitUntil("done") { phone.sessions.first?.state == done }
        let agent = try XCTUnwrap(phone.sessions.first)
        phone.connection.send(.answer(session: agent.id, to: done, text: long, picked: nil))
        waitUntil("the instruction to be typed") { (try? Data(contentsOf: typed))?.count == expected.utf8.count }
        XCTAssertEqual(String(decoding: try Data(contentsOf: typed), as: UTF8.self), expected)
    }

    /// NOTE-14: what the host types for a choice reaches the agent's
    /// terminal as those keys.
    func testAChoiceIsTypedAsKeysIntoTheSession() throws {
        let typed = root.appendingPathComponent("typed")
        let script = root.appendingPathComponent("claude")
        let hook = shellQuote(tool.path) + " hook claude"
        let asks =
            #"{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which color?","options":[{"label":"Red"},{"label":"Green"},{"label":"Blue"}]}]}}"#
        // It asks, then writes down the next four bytes typed into it.
        try """
        #!/bin/sh
        stty raw -echo
        printf '%s' '\(asks)' | \(hook) PreToolUse
        head -c 4 > '\(typed.path)'
        exec sleep 600
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let phone = Client(port: port, token: token, name: "phone")
        waitUntil("connected") { !phone.messages.isEmpty }
        phone.connection.send(.create(CreateRequest(command: script.path, cwd: root.path, title: "agent")))
        let asked = AgentState.waitingForAnswer(AgentQuestion(text: "Which color?", choices: ["Red", "Green", "Blue"]))
        waitUntil("the question") { phone.sessions.first?.state == asked }
        let agent = try XCTUnwrap(phone.sessions.first)
        phone.connection.send(.answer(session: agent.id, to: asked, text: "Green", picked: nil))
        waitUntil("the keys to be typed") { (try? Data(contentsOf: typed))?.count == 4 }
        XCTAssertEqual(try Data(contentsOf: typed), Data("\u{1b}[B\r".utf8), "Down, then Return: the second choice")
    }

    /// NOTE-10 (#60): what an agent says, seen on one device, is told to
    /// the others, and to one that connects later, while the agent still
    /// says it.
    func testANoticeSeenOnOneDeviceIsToldToTheOthers() throws {
        let script = try standIn()
        let phone = Client(port: port, token: token, name: "phone")
        let mac = Client(port: port, token: token, name: "mac")
        waitUntil("connected") { !phone.messages.isEmpty && !mac.messages.isEmpty }
        func seen(_ client: Client) -> [AgentState] {
            client.messages.compactMap { if case .noticeSeen(_, let state) = $0 { return state } else { return nil } }
        }
        phone.connection.send(.create(CreateRequest(command: script.path, cwd: root.path, title: "agent")))
        waitUntil("the session") { phone.sessions.count == 1 }
        let agent = try XCTUnwrap(phone.sessions.first)
        phone.connection.send(.attach(session: agent.id, size: TermSize(cols: 80, rows: 24)))
        phone.connection.sendInput(Data("\n".utf8), to: agent.id)
        waitUntil("working") { phone.sessions.first?.state?.isWorking == true }
        phone.connection.sendInput(Data("\n".utf8), to: agent.id)
        let waiting = AgentState.waitingForPermission(PermissionChoice.question(command: "make test"))
        waitUntil("waiting") { phone.sessions.first?.state == waiting && mac.sessions.first?.state == waiting }

        // What it said before is seen by no one any more: not passed on.
        mac.connection.send(.noticeSeen(session: agent.id, state: .done(said: "earlier")))
        // The Mac's user opens the session: the phone hides its notice.
        mac.connection.send(.noticeSeen(session: agent.id, state: waiting))
        waitUntil("the phone to be told") { seen(phone) == [waiting] }
        XCTAssertEqual(seen(mac), [], "the device it was seen on is not told")
        // A device that was away is told when it connects.
        let tablet = Client(port: port, token: token, name: "tablet")
        waitUntil("the tablet to be told") { seen(tablet) == [waiting] }

        // Once the agent says something else, that is no longer what was seen.
        phone.connection.send(.answer(session: agent.id, to: waiting, text: "yes", picked: nil))
        waitUntil("the agent to go on") { phone.sessions.first?.state?.isWorking == true }
        let later = Client(port: port, token: token, name: "later")
        waitUntil("the later device connected") { later.sessions.count == 1 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(seen(later), [])
    }

    /// NOTE-3: the Mac is in use while its app is in front, or a key or the
    /// pointer was used in the last five minutes; every client is told.
    func testWhetherSomeoneIsAtTheMac() throws {
        let phone = Client(port: port, token: token, name: "phone")
        let mac = Client(port: port, token: token, name: "mac")
        func told(_ client: Client) -> Bool? { client.messages.compactMap { if case .macInUse(let on) = $0 { return on } else { return nil } }.last }
        waitUntil("told that it is in use") { told(phone) == true }

        holdLock.lock(); idle = 6 * 60; holdLock.unlock()
        waitUntil("told that no one is at it") { told(phone) == false }
        mac.connection.send(.appInFront(true))
        waitUntil("in use with its app in front") { told(phone) == true }
        mac.connection.send(.appInFront(false))
        waitUntil("not with its app behind") { told(phone) == false }
        holdLock.lock(); idle = 10; holdLock.unlock()
        waitUntil("in use once a key is pressed") { told(phone) == true }
        XCTAssertEqual(told(mac), true, "every client is told")
    }
}

/// AGENT-11: a state is known when the agent's hook saves it, through the
/// host's watch of the folder the hooks write in, not at its next refresh.
final class AgentStateWatchTests: XCTestCase {
    private final class Client {
        let connection: AgentTermConnection
        var messages: [ServerMessage] = []

        init(port: UInt16, token: String) {
            connection = AgentTermConnection(host: "127.0.0.1", port: port, credential: .token(token), clientName: "mac")
            connection.onMessage = { [weak self] in self?.messages.append($0) }
            connection.connect()
        }

        var sessions: [SessionInfo] { messages.compactMap { if case .sessions(let list) = $0 { return list } else { return nil } }.last ?? [] }
    }

    private var root: URL!
    private var server: HostServer!

    override func tearDown() {
        server?.stop()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 10, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)")
    }

    func testAStateIsKnownWhenItIsSavedNotAtTheNextRefresh() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agentterm-watch-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let token = "test-token-0123456789abcdef0123456789"
        var configuration = HostServer.Configuration(
            port: 0, token: token, listenOnTailscale: false, detectAgents: { [] }, usageDirectory: root.appendingPathComponent("usage"))
        configuration.home = root.path
        // No refresh within the test: only the watch can tell.
        configuration.refreshInterval = 600
        server = HostServer(configuration: configuration)
        let client = Client(port: try server.start(), token: token)
        waitUntil("connected") { !client.messages.isEmpty }

        // A stand-in for Claude Code: on each line, what its hook saves.
        let script = root.appendingPathComponent("claude")
        try """
        #!/bin/sh
        read line; printf '{"agent":"claude","event":"UserPromptSubmit","at":%s,"input":{}}' "$(date +%s)" > "$\(AppChannel.current.eventsVariable).new"; mv "$\(AppChannel.current.eventsVariable).new" "$\(AppChannel.current.eventsVariable)"
        read line; printf '{"agent":"claude","event":"Stop","at":%s,"input":{}}' "$(date +%s)" > "$\(AppChannel.current.eventsVariable).new"; mv "$\(AppChannel.current.eventsVariable).new" "$\(AppChannel.current.eventsVariable)"
        exec sleep 600
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        client.connection.send(.create(CreateRequest(command: script.path, cwd: root.path, title: "agent")))
        waitUntil("the session") { client.sessions.count == 1 }
        let agent = try XCTUnwrap(client.sessions.first)
        // Past the host's first refresh, three seconds after it started.
        RunLoop.main.run(until: Date().addingTimeInterval(3.5))

        client.connection.sendInput(Data("\n".utf8), to: agent.id)
        waitUntil("working, well before a refresh", timeout: 2) { client.sessions.first?.state?.isWorking == true }
        client.connection.sendInput(Data("\n".utf8), to: agent.id)
        waitUntil("done, well before a refresh", timeout: 2) { client.sessions.first?.state == .done(said: nil) }
    }
}

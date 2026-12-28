import AgentTermClient
import AgentTermProtocol
import XCTest

@testable import AgentTermHost

/// Whether each agent's session talks to the host (#129): its hooks heard
/// from or said missing; an agent typed by hand in a shell, found from the
/// program in front of the terminal. LINK-2 to LINK-4 in docs/TESTING.md.
final class AgentLinkTests: XCTestCase {
    private var root: URL!
    private var server: HostServer!
    private var client: AgentTermConnection!
    private var sessions: [SessionInfo] = []
    private var accounts: [AccountUsage] = []
    /// What the host first said of each agent's link. `sessions` is the
    /// list as it is by the time it is looked at, and a hook may have been
    /// heard by then: on CI's runner it had (LINK-2, 2026-11-17).
    private var firstLink: [SessionID: AgentLink] = [:]
    private let token = "test-token-0123456789abcdef0123456789"
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agentterm-link-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: root.appendingPathComponent("agents"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
        // A program named as an agent is, which only waits.
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("bin/claude").path, withDestinationPath: "/bin/sleep")
    }

    override func tearDown() {
        client?.close()
        server?.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// A stand-in agent, whose script is `body`.
    private func standIn(_ agent: String, _ body: String) throws {
        let file = root.appendingPathComponent("agents/\(agent)")
        try ("#!/bin/sh\n" + body + "\n").write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    private func start(grace: TimeInterval, accountUsage: ((String) -> AccountUsage?)? = nil) throws {
        let agents = root.appendingPathComponent("agents").path
        var configuration = HostServer.Configuration(
            port: 0, token: token, listenOnTailscale: false, detectAgents: { AgentDetector.detect(in: agents) }, home: root.path,
            usageDirectory: root.appendingPathComponent("usage"))
        configuration.agentsDirectory = agents
        configuration.foldersFile = root.appendingPathComponent("folders.json")
        configuration.linkGrace = grace
        configuration.foregroundInterval = 0.3
        configuration.fetchAccountUsage = accountUsage
        server = HostServer(configuration: configuration)
        let port = try server.start()
        client = AgentTermConnection(host: "127.0.0.1", port: port, credential: .token(token), clientName: "mac")
        client.onMessage = { [weak self] message in
            guard let self else { return }
            if case .accountUsage(let list) = message { self.accounts = list }
            guard case .sessions(let list) = message else { return }
            self.sessions = list
            for session in list where self.firstLink[session.id] == nil { self.firstLink[session.id] = session.link }
        }
        client.connect()
    }

    private func wait(_ what: @autoclosure () -> String, timeout: TimeInterval = 15, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what())")
    }

    /// The programs on the terminal the agent of `bin/claude` is on, each as
    /// its number, its state (with + in front), its terminal and its command.
    private func onAgentsTerminal() -> [String] {
        let listed = Subprocess.run("/bin/ps", ["-axo", "pid=,stat=,tty=,command="]).map { String(decoding: $0.output, as: UTF8.self) } ?? ""
        let lines = listed.split(separator: "\n").map(String.init)
        let agent = lines.first { $0.contains(root.appendingPathComponent("bin/claude").path) && !$0.contains(" ?? ") }
        guard let tty = agent?.split(separator: " ")[2] else { return [] }
        return lines.filter { $0.contains(" \(tty) ") }
    }

    /// An event as `agenttermd hook` saves it.
    private func event(_ agent: String, _ name: String) -> String {
        #"printf '{"agent":"\#(agent)","event":"\#(name)","at":%s,"input":{}}' "$(date +%s)" > "$\#(AppChannel.current.eventsVariable)""#
    }

    /// LINK-2: an agent's session hears its hooks.
    func testAnAgentsHooksAreHeard() throws {
        try standIn("claude", "\(event("claude", "SessionStart"))\nexec sleep 600")
        try start(grace: 30)
        client.send(.create(CreateRequest(command: "claude", cwd: root.path)))
        wait("the session") { sessions.count == 1 }
        // As the host first said it, before anything of the agent's ran.
        XCTAssertEqual(sessions.first.flatMap { firstLink[$0.id] }, AgentLink(), "known before it was heard")
        wait("its hooks heard") { sessions.first?.link == AgentLink(hooks: true) }
    }

    func testOnlySubmittedTextStartsTheHookCheck() {
        var input = FirstPromptInput()
        for keys in [
            "\r", "\u{1b}[A", "\r", "x", "\u{7f}", "\r", "discard", "\u{15}", "\r",
            "\u{1b}[20", "0~first line\r", "second line", "\u{1b}[201~",
        ] {
            XCTAssertFalse(input.submitted(Data(keys.utf8)))
        }
        XCTAssertTrue(input.submitted(Data("\r".utf8)))
    }

    func testAgentsWithDelayedHooksWaitForTheFirstEventAfterTheGracePeriod() throws {
        let agents = ["agy", "copilot", "codex", "claude"]
        let trigger = root.appendingPathComponent("first-turn")
        for agent in agents {
            let stop = event(agent, agent == "copilot" ? "agentStop" : "Stop")
            try standIn(agent, "while [ ! -f '\(trigger.path)' ]; do sleep 0.1; done\n\(stop)\nexec sleep 600")
        }
        try start(grace: 0.5)
        for agent in agents { client.send(.create(CreateRequest(command: agent, cwd: root.path))) }
        wait("the sessions") { sessions.count == agents.count }
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(sessions.allSatisfy { $0.link?.hooks == nil })
        for session in sessions {
            client.send(.attach(session: session.id, size: .default))
            client.connection(send: session.id, "hello")
        }
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(sessions.allSatisfy { $0.link?.hooks == nil }, "typing alone is not a submission")
        for session in sessions { client.connection(send: session.id, "\r") }
        wait("no hook response after submitting") { sessions.allSatisfy { $0.link?.hooks == false } }
        try Data().write(to: trigger)
        wait("the first event from each agent") { sessions.allSatisfy { $0.link?.hooks == true } }
    }

    /// LINK-3: what an agent's session has not heard from within the grace
    /// of its start is said missing.
    func testWhatIsNotHeardIsSaidMissing() throws {
        try standIn("claude", "exec sleep 600")
        try start(grace: 1)
        client.send(.create(CreateRequest(command: "claude", cwd: root.path)))
        wait("the session") { sessions.count == 1 }
        let id = try XCTUnwrap(sessions.first?.id)
        client.send(.attach(session: id, size: .default))
        client.connection(send: id, "hello\r")
        wait("said missing") { sessions.first?.link == AgentLink(hooks: false) }
    }

    /// LINK-4: an agent typed by hand in a shell is found from the program
    /// in front of its terminal, as named when typed; heard as one started
    /// from a button, its hooks before it was found too; gone, with what it
    /// had, when the shell is in front again.
    func testAnAgentTypedInAShellIsFoundAndGoes() throws {
        try start(grace: 2)
        client.send(.create(CreateRequest(cwd: root.path)))
        wait("the shell") { sessions.count == 1 }
        let shell = try XCTUnwrap(sessions.first)
        XCTAssertNil(shell.typedAgent)
        XCTAssertNil(shell.link)
        client.send(.attach(session: shell.id, size: .default))
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        // Its hook says before the program is looked at.
        client.connection(send: shell.id, "\(event("claude", "UserPromptSubmit")); '\(root.appendingPathComponent("bin/claude").path)' 600\r")
        wait("the agent typed in it") { sessions.first?.typedAgent == "claude" }
        wait("its hooks heard") { sessions.first?.link?.hooks == true }
        XCTAssertEqual(sessions.first?.state?.isWorking, true, "its state is not shown")
        // Told of before the program runs, as no real agent's is: a Control-C
        // typed while the shell still starts it is lost (#368).
        wait("the agent in front") { onAgentsTerminal().contains { $0.contains("bin/claude") && $0.split(separator: " ")[1].contains("+") } }
        // Ended: a shell again.
        client.connection(send: shell.id, "\u{03}")
        wait("the agent gone; on its terminal: \(onAgentsTerminal())") { sessions.first?.typedAgent == nil }
        XCTAssertNil(sessions.first?.link)
        XCTAssertNil(sessions.first?.state)
    }

    /// USAGE-14: what an agent's account has left is asked for when the agent
    /// is typed in a shell, and not for a shell alone.
    func testTheLimitsOfAnAgentTypedInAShellAreAskedFor() throws {
        try start(grace: 60, accountUsage: { AccountUsage(agent: $0, plan: "Max") })
        client.send(.create(CreateRequest(cwd: root.path)))
        wait("the shell") { sessions.count == 1 }
        let shell = try XCTUnwrap(sessions.first)
        client.send(.attach(session: shell.id, size: .default))
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(accounts.isEmpty, "asked for a shell")
        client.connection(send: shell.id, "'\(root.appendingPathComponent("bin/claude").path)' 600\r")
        wait("the agent typed in it") { sessions.first?.typedAgent == "claude" }
        wait("its account's limits", timeout: 3) { accounts.map(\.agent) == ["claude"] }
    }

    /// TABS-7: a shell says it runs a program while a command it was typed
    /// is in front, and not at its prompt; a session started with a command
    /// runs one from its start.
    func testAShellSaysWhileItRunsACommand() throws {
        try start(grace: 60)
        client.send(.create(CreateRequest(cwd: root.path)))
        wait("the shell") { sessions.count == 1 }
        let shell = try XCTUnwrap(sessions.first)
        client.send(.attach(session: shell.id, size: .default))
        wait("at its prompt") { sessions.first?.running == false }
        XCTAssertFalse(try XCTUnwrap(sessions.first).isBusy)
        client.connection(send: shell.id, "sleep 600\r")
        wait("running a command") { sessions.first?.running == true }
        XCTAssertTrue(try XCTUnwrap(sessions.first).isBusy)
        client.connection(send: shell.id, "\u{03}")
        wait("at its prompt again") { sessions.first?.running == false }

        client.send(.create(CreateRequest(command: "sleep 600", cwd: root.path, title: "build")))
        wait("the command's session") { sessions.contains { $0.title == "build" } }
        XCTAssertEqual(sessions.first { $0.title == "build" }?.running, true)
    }

    /// A program is named as it was started, not by its file: a link named
    /// as an agent is that agent, as Claude Code's command is a link to a
    /// file named for its version.
    func testAProgramIsNamedAsItWasStarted() throws {
        let process = Process()
        process.executableURL = root.appendingPathComponent("bin/claude")
        process.arguments = ["5"]
        process.environment = OwnEnvironment.withoutAgentTerms
        try process.run()
        defer { process.terminate() }
        wait("its name") { ProcessNames.command(of: process.processIdentifier) == "claude" }
        XCTAssertEqual(ProcessNames.parent(of: process.processIdentifier), getpid())
    }
}

private extension AgentTermConnection {
    /// Types into a session, as a person does.
    func connection(send session: SessionID, _ text: String) {
        sendInput(Data(text.utf8), to: session)
    }
}

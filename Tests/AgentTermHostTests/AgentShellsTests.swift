import AgentTermClient
import AgentTermProtocol
import XCTest

@testable import AgentTermHost

/// What an agent is started with, and the shells the user opens beside it.
final class AgentShellsTests: XCTestCase {
    private var root: URL!
    private var server: HostServer!
    private var client: AgentTermConnection!
    private var sessions: [SessionInfo] = []
    private var said: URL { root.appendingPathComponent("said") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agentterm-shells-\(UUID().uuidString)").standardizedFileURL
        let agents = root.appendingPathComponent("agents")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        // Stand-ins that write down how they were started.
        let channel = AppChannel.current
        for agent in ["claude", "codex"] {
            let file = agents.appendingPathComponent(agent)
            try "#!/bin/sh\nprintf '%s|%s|%s\\n' \"$*\" \"$\(channel.eventsVariable)\" \"$\(channel.usageVariable)\" >> '\(said.path)'\nexec sleep 600\n".write(
                to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let token = "test-token-0123456789abcdef0123456789"
        var configuration = HostServer.Configuration(
            port: 0, token: token, listenOnTailscale: false, detectAgents: { AgentDetector.detect(in: agents.path) }, usageDirectory: root.appendingPathComponent("usage"))
        configuration.agentsDirectory = agents.path
        configuration.foldersFile = root.appendingPathComponent("state/folders.json")
        server = HostServer(configuration: configuration)
        client = AgentTermConnection(host: "127.0.0.1", port: try server.start(), credential: .token(token), clientName: "mac")
        client.onMessage = { [weak self] in if case .sessions(let list) = $0 { self?.sessions = list } }
        client.connect()
    }

    override func tearDown() {
        client?.close()
        server?.stop()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func wait(_ what: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(15)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    /// Starts a session and gives its id once it is listed.
    private func start(_ request: CreateRequest) throws -> SessionID {
        let before = Set(sessions.map(\.id))
        client.send(.create(request))
        wait("the session") { sessions.contains { !before.contains($0.id) } }
        return try XCTUnwrap(sessions.first { !before.contains($0.id) }?.id)
    }

    /// AGENT-18 (#129): an agent is started with nothing of AgentTerm's on
    /// its command line; what its hooks and its status line need to reach
    /// the host is in the session's environment.
    func testAnAgentIsStartedWithNothingOfAgentTermsOnItsCommandLine() throws {
        _ = try start(CreateRequest(command: "claude", cwd: root.path))
        func lines() -> [String] { ((try? String(contentsOf: said, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        wait("what it was started with") { lines().count == 1 }
        let parts = try XCTUnwrap(lines().first).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(parts.count, 3, parts.joined(separator: "|"))
        XCTAssertEqual(parts.first, "", "something of AgentTerm's on its command line: \(parts[0])")
        let usage = root.appendingPathComponent("usage").path
        XCTAssertTrue(parts[1].hasPrefix(usage), "no file for its hooks: \(parts[1])")
        XCTAssertTrue(parts[2].hasPrefix(usage), "no file for its status line: \(parts[2])")
        // Its session waits to hear from its hooks.
        wait("its link") { sessions.first?.link != nil }
        XCTAssertEqual(sessions.first?.link, AgentLink())
    }

    /// SHELLS-1 (#145): ending an agent's session ends the shells opened
    /// beside it; another agent's shell, and the user's own, go on.
    func testEndingAnAgentEndsItsShells() throws {
        let first = try start(CreateRequest(command: "claude", cwd: root.path))
        let second = try start(CreateRequest(command: "codex", cwd: root.path))
        let its = try start(CreateRequest(cwd: root.path, openedBy: first))
        let other = try start(CreateRequest(cwd: root.path, openedBy: second))
        let mine = try start(CreateRequest(cwd: root.path))
        XCTAssertEqual(sessions.first { $0.id == its }?.openedBy, first)
        XCTAssertNil(sessions.first { $0.id == mine }?.openedBy)

        client.send(.kill(session: first))
        wait("the agent and its shell ended") { !sessions.contains { $0.id == first || $0.id == its } }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(Set(sessions.map(\.id)), [second, other, mine])
    }
}

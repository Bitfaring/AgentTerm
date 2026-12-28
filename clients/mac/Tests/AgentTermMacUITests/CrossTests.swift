import AgentTermClient
import AgentTermProtocol
import XCTest

/// The Mac app's half of the test that runs it together with the iPhone
/// app on one host. `scripts/test/test-both.sh` starts the host and both apps
/// and runs this in two parts, the iPhone app's own test in between: what
/// one app does, the other has to show.
final class CrossTests: XCTestCase {
    private var app: MacDriver!
    private let environment = ProcessInfo.processInfo.environment

    override func setUpWithError() throws {
        try XCTSkipUnless(environment["AGENTTERM_CROSS_PID"] != nil, "run through scripts/test/test-both.sh")
        let pid = try XCTUnwrap(environment["AGENTTERM_CROSS_PID"].flatMap { pid_t($0) })
        try XCTSkipUnless(MacDriver.isAllowed, "allow this terminal under System Settings > Privacy & Security > Accessibility")
        continueAfterFailure = false
        app = MacDriver(pid: pid)
        app.wait(for: .id("mac-switcher"), timeout: 20)
    }

    override func tearDown() {
        if let run = testRun, run.failureCount > 0, let folder = environment["AGENTTERM_SHOT_DIR"], let app {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            app.capture(to: URL(fileURLWithPath: folder).appendingPathComponent("mac-\(name.filter { $0.isLetter || $0.isNumber }).png"))
        }
    }

    private func wait(_ what: String, timeout: TimeInterval = 15, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        XCTAssertTrue(condition(), "timed out waiting for: \(what). On screen:\n\(app.screen())")
    }

    private func openSettings(_ pane: String) {
        app.menu([environment["AGENTTERM_CROSS_APP"] ?? "AgentTerm Dev", "Settings…"])
        app.press(.id("settings-\(pane.lowercased())"))
    }

    /// Before the iPhone app runs: what the Mac does, for the phone to find.
    func testPart1WhatTheMacDoesFirst() throws {
        // A session, for the phone to list and to type in.
        app.menu(["File", "New Shell"])
        app.wait(for: .id("session-1"), timeout: 15)
        // The Mac is kept awake, a setting the phone has to show as on.
        openSettings("General")
        app.press(.id("keep-awake"))
        wait("the switch to be on") { self.app.first(.id("keep-awake"))?.value == "1" }

        // An agent, and a shell shown below it, narrower than neither, for
        // the phone to find beside it in the list.
        app.press(.id("place-sessions"))
        app.press(.button("Claude Code"))
        app.wait(for: .id("session-2"), timeout: 15)
        let token = try String(contentsOfFile: try XCTUnwrap(environment["AGENTTERM_CROSS_TOKEN"]), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let client = AgentTermConnection(
            host: "127.0.0.1", port: try XCTUnwrap(environment["AGENTTERM_CROSS_PORT"].flatMap { UInt16($0) }), token: token, clientName: "Mac")
        defer { client.close() }
        var sessions: [SessionInfo] = []
        client.onMessage = { if case .sessions(let list) = $0 { sessions = list } }
        client.connect()
        wait("the agent") { sessions.contains { $0.agent == "claude" } }
        let agent = try XCTUnwrap(sessions.first { $0.agent == "claude" })
        client.send(.create(CreateRequest(cwd: agent.cwd, title: "wide-shell")))
        wait("the shell") { sessions.contains { $0.title == "wide-shell" } }
        let shell = try XCTUnwrap(sessions.first { $0.title == "wide-shell" })
        app.wait(for: .id("tab-\(shell.id)"), timeout: 15)
        app.perform(TabSplitWords.below, on: .id("tab-\(shell.id)"))
        app.wait(for: .id("terminal-\(shell.id)"), timeout: 15)
        // #108: lines written while the shell has the Mac's width, longer
        // than the phone's, for the phone to show all of.
        client.send(.attach(session: shell.id, size: shell.size))
        client.sendInput(Data("echo wide-line-$(printf 'x%.0s' $(seq 1 70))-end\n".utf8), to: shell.id)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
    }

    /// After the iPhone app ran: what it did, shown by the Mac.
    func testPart2WhatThePhoneDidShowsOnTheMac() throws {
        // AWAKE-2: the option the phone switched on is on here.
        openSettings("General")
        wait("the display option the phone switched on") { self.app.first(.button("Keep the display on too"))?.value == "1" }
        XCTAssertEqual(app.first(.id("keep-awake"))?.value, "1")

        // SES-6: the session the phone started is listed here too, in
        // Sessions: after the Mac's two shells and its agent.
        app.press(.id("place-sessions"))
        wait("the phone's own session beside the Mac's") { self.app.exists(.id("session-1")) && self.app.exists(.id("session-4")) }

        // Who is using a session is checked with the Mac app alone
        // (SessionTests): the iPhone app is closed when its test ends, and
        // the session is the Mac's again by the time this runs.
    }
}

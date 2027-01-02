import AgentTermProtocol
import ApplicationServices
import XCTest

/// Starting sessions from the Mac app, and what it shows of the Mac.
final class SessionTests: MacUITestCase {
    func testTheWindowShowsTheFolderTheAgentsAndTheMac() throws {
        // WIN-1: the folder of the host's list.
        app.wait(for: .text("project, folder"))
        // LAUNCH-1: a button for each agent in the header; one that is not
        // installed is there too, said to be not installed (#50).
        app.wait(for: .button("Claude Code"))
        XCTAssertTrue(app.exists(.button("Codex")))
        XCTAssertTrue(app.exists(.button("Shell")))
        XCTAssertTrue(app.exists(.button("Antigravity, not installed")), "an agent that is not installed has no button in the header")
        XCTAssertTrue(app.exists(.button("Copilot CLI, not installed")))
        XCTAssertFalse(app.exists(.button("Antigravity")))
    }

    /// LAUNCH-6 (#50): an agent that is not installed, pressed in the
    /// header, says how to install it: its maker's command; looked for
    /// again, it is still missing and says why that may be; Install in a
    /// New Shell opens a shell with the command typed in and not run.
    /// Nothing is ever run here: Return is not pressed, and the shell is ended.
    func testAnAgentThatIsNotInstalledSaysHowToInstallIt() throws {
        let phone = try device()
        app.press(.button("Antigravity, not installed"))
        app.wait(for: .text("Install Antigravity"))
        XCTAssertTrue(app.exists(.text("curl -fsSL https://antigravity.google/cli/install.sh | bash")), "the maker's command is not shown")
        XCTAssertTrue(app.exists(.id("install-docs")))
        app.press(.button("Look Again"))
        app.wait(for: .id("install-still-missing"), timeout: 20)
        shot("install-guide")
        XCTAssertEqual(phone.sessions, [], "a session was started before it was asked for")

        app.press(.button("Install in a New Shell"))
        // The sheet goes; the shell's tab has its name.
        app.waitGone(.button("Install in a New Shell"))
        wait("the shell to start") { phone.sessions.count == 1 }
        let shell = try XCTUnwrap(phone.sessions.first)
        XCTAssertNil(shell.agent)
        phone.send(.attach(session: shell.id, size: .default, have: nil, history: nil))
        wait("the command typed at its prompt") { phone.text(shell.id).contains("antigravity.google/cli/install.sh") }
        phone.send(.kill(session: shell.id))
        wait("the shell ended, the command not run") { phone.sessions.isEmpty }
    }

    /// TEST-1: the host and the app a test starts, and the login shells they
    /// start in turn, use the test's home folder, so no startup file of
    /// the person running the tests is read.
    func testTheShellsOfATestUseTheTestsHome() throws {
        let phone = try device()
        let seen = root.appendingPathComponent("seen-home")
        // Started by the app's host, through the login shell, as every session is.
        phone.send(.create(CreateRequest(command: "printf '%s' \"$HOME\" > '\(seen.path)'; sleep 600", cwd: project.path, title: "home")))
        wait("the session to write its home") { FileManager.default.fileExists(atPath: seen.path) }
        XCTAssertEqual(try String(contentsOf: seen, encoding: .utf8), home.path)
    }

    /// AGENT-9: what an agent says it is doing shows next to its session,
    /// in the folder list and on its tab, and its folder says it waits.
    func testTheStateOfAnAgentShowsWithItsSession() throws {
        let phone = try device()
        // A stand-in for Claude Code, under its name: it tells its hooks, as
        // Claude Code does, that it waits for permission to run a command.
        let folder = root.appendingPathComponent("stand-in")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("claude")
        let event = #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"make test"}}"#
        try "#!/bin/sh\nprintf '%s' '\(event)' | '\(hostExecutable.path)' hook claude PermissionRequest\nexec sleep 600\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        phone.send(.create(CreateRequest(command: script.path, cwd: project.path, title: "review")))
        wait("the host to know it waits") { phone.sessions.first?.state?.isWaiting == true }
        let id = try XCTUnwrap(phone.sessions.first?.id)

        app.wait(for: .containing("review, session, waiting for permission"), timeout: 15)
        app.wait(for: .containing("project, folder, a session waits"))
        app.press(.id("session-\(id)"))
        app.wait(for: .containing("review, waiting for permission"))
        shot("waiting")
    }

    /// WORK-7, on the Mac: what a working agent is at, and why its turn
    /// ended early, next to its session.
    func testWhatAnAgentIsAtShowsWithItsSession() throws {
        let phone = try device()
        let folder = root.appendingPathComponent("stand-in")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("claude")
        let hook = "| '\(hostExecutable.path)' hook claude"
        try """
        #!/bin/sh
        printf '{}' \(hook) UserPromptSubmit
        printf '{"agent_id":"a1","agent_type":"Explore"}' \(hook) SubagentStart
        printf '{"tool_name":"Bash","tool_input":{"command":"make test"}}' \(hook) PreToolUse
        read line
        printf '{"error":"authentication_failed","last_assistant_message":"Please run /login"}' \(hook) StopFailure
        exec sleep 600
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        phone.send(.create(CreateRequest(command: script.path, cwd: project.path, title: "review")))
        app.wait(for: .containing("review, session, running a command · 1 subagent"), timeout: 15)
        shot("at-work")
        phone.connection.sendInput(Data("\r".utf8), to: try XCTUnwrap(phone.sessions.first?.id))
        app.wait(for: .containing("review, session, stopped: sign-in needed"), timeout: 15)
        shot("stopped")
    }

    /// NOTE-4: an agent of a session that is not in front that comes to
    /// wait is told in a banner, which opens it.
    func testAnAgentThatWaitsInAnotherSessionIsToldInABanner() throws {
        let phone = try device()
        app.press(.button("Shell"))
        wait("the shell to start") { phone.sessions.count == 1 }
        let shell = try XCTUnwrap(phone.sessions.first?.id)
        // A stand-in for Claude Code that asks permission a moment after it starts.
        let folder = root.appendingPathComponent("stand-in")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("claude")
        let event = #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"make deploy"}}"#
        try "#!/bin/sh\nsleep 2\nprintf '%s' '\(event)' | '\(hostExecutable.path)' hook claude PermissionRequest\nexec sleep 600\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        phone.send(.create(CreateRequest(command: script.path, cwd: project.path, title: "deploy")))
        wait("the agent's session") { phone.sessions.count == 2 }
        let agent = try XCTUnwrap(phone.sessions.first { $0.id != shell }?.id)
        // The shell is the one in front, and the window on Settings: the
        // banner shows over every place, and Open goes to Sessions.
        app.press(.id("session-\(shell)"))
        app.press(.id("place-settings"))
        app.wait(for: .text("SETTINGS"))

        // Named after the conversation the stand-in folder's history gives it.
        app.wait(for: .containing("needs permission"), timeout: 15)
        app.wait(for: .containing("make deploy"))
        shot("notice")
        app.press(.button("Open"))
        app.waitGone(.containing("needs permission"))
        app.wait(for: .text("FOLDERS"))
        app.wait(for: .id("session-\(agent)"))
    }

    /// A shell in front and a stand-in agent in another session that comes
    /// to ask for permission, with the banner that says so on screen.
    private func aBannerForAnAgentBehindAShell(
        _ phone: Device, hook: String = "PermissionRequest",
        event: String = #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"make deploy"}}"#, says: String = "needs permission"
    ) throws -> (shell: SessionID, agent: SessionID) {
        app.press(.button("Shell"))
        wait("the shell to start") { phone.sessions.count == 1 }
        let shell = try XCTUnwrap(phone.sessions.first?.id)
        let folder = root.appendingPathComponent("stand-in")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("claude")
        try "#!/bin/sh\nsleep 2\nprintf '%s' '\(event)' | '\(hostExecutable.path)' hook claude \(hook)\nexec sleep 600\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        phone.send(.create(CreateRequest(command: script.path, cwd: project.path, title: "deploy")))
        wait("the agent's session") { phone.sessions.count == 2 }
        let agent = try XCTUnwrap(phone.sessions.first { $0.id != shell }?.id)
        app.press(.id("session-\(shell)"))
        app.wait(for: .containing(says), timeout: 15)
        return (shell, agent)
    }

    /// A stand-in for an agent, Claude Code unless said, under its name,
    /// that tells its hooks one event a moment after it starts.
    private func standInAgent(_ name: String, agent: String = "claude", hook: String, event: String) throws -> URL {
        try standInAgent(name, agent: agent, events: [(hook, event)])
    }

    /// A stand-in that tells its hooks the events of a turn, a second apart.
    private func standInAgent(_ name: String, agent: String, events: [(hook: String, event: String)]) throws -> URL {
        let folder = root.appendingPathComponent("stand-in-\(name)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent(agent)
        let told = events.map { "sleep 1\nprintf '%s' '\($0.event)' | '\(hostExecutable.path)' hook \(agent) \($0.hook)\n" }.joined()
        try "#!/bin/sh\n\(told)exec sleep 600\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    /// NOTE-13 (#62): a banner tells the end of what an agent said, and
    /// opens out to all of it.
    func testABannerOpensOutToAllOfWhatTheAgentSaid() throws {
        let phone = try device()
        let said = "The beginning of it all. " + String(repeating: "Then one more thing was done and checked. ", count: 30) + "And that is the end of it."
        _ = try aBannerForAnAgentBehindAShell(
            phone, hook: "Stop", event: #"{"hook_event_name":"Stop","last_assistant_message":"\#(said)"}"#, says: "is done")
        app.wait(for: .containing("And that is the end of it."))
        XCTAssertNil(app.first(.containing("The beginning of it all.")), "the end of it, until it is opened out")
        shot("short")
        app.press(.id("agent-notice-more"))
        app.wait(for: .containing("The beginning of it all."))
        shot("all")
        app.press(.id("agent-notice-more"))
        app.waitGone(.containing("The beginning of it all."))
    }

    /// NOTE-9 (#60): a banner hides by itself once its session is the one
    /// in front, however the user got there, and does not come back; the
    /// other devices are told that it was seen.
    func testABannerHidesWhenItsSessionIsOpenedFromTheList() throws {
        let phone = try device()
        let (shell, agent) = try aBannerForAnAgentBehindAShell(phone)
        try bringAppToFront()

        // Not the banner's Open: the session's own row.
        app.press(.id("session-\(agent)"))
        app.waitGone(.containing("needs permission"))
        shot("gone")
        wait("the phone to be told that it was seen") {
            phone.last { if case .noticeSeen(let session, _) = $0 { return session } else { return nil } } == agent
        }
        // Leaving the session does not bring it back: it was seen.
        app.press(.id("session-\(shell)"))
        Thread.sleep(forTimeInterval: 1)
        app.waitGone(.containing("needs permission"))
    }

    /// NOTE-11 (#60): a session chosen in a window that is behind another
    /// app's is not before the user's eyes: its banner stays until the app
    /// is used again.
    func testABannerStaysWhileTheAppIsBehindAnother() throws {
        let phone = try device()
        let (_, agent) = try aBannerForAnAgentBehindAShell(phone)
        // Finder in front, as when the user works in another app.
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate(options: [])
        let deadline = Date().addingTimeInterval(5)
        while appIsInFront && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        try XCTSkipIf(appIsInFront, "the app could not be put behind another: macOS did not let the tests bring Finder to the front")

        app.press(.id("session-\(agent)"))
        Thread.sleep(forTimeInterval: 1)
        app.wait(for: .containing("needs permission"))
        XCTAssertNil(phone.last { if case .noticeSeen(let session, _) = $0 { return session } else { return nil } }, "not seen yet")

        try bringAppToFront()
        app.waitGone(.containing("needs permission"))
    }

    /// How long a notice of a done agent floats, for the tests that are
    /// about that time (NOTE-20) or that read one for longer than it stays.
    override func beforeTheAppStarts() throws {
        if name.contains("GoesAfterItsTime") { appEnvironment[FloatingNotices.staysVariable] = "4" }
        if name.contains("OpensOutToAll") || name.contains("LeavesTheTerminalItsSize") || name.contains("AreStacked") {
            appEnvironment[FloatingNotices.staysVariable] = "120"
        }
    }

    /// A stand-in for Claude Code that tells its hooks it is done, so many
    /// seconds after it starts.
    private func standInDone(_ name: String, after seconds: Int, said: String) throws -> URL {
        let folder = root.appendingPathComponent("stand-in-\(name)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("claude")
        let event = #"{"hook_event_name":"Stop","last_assistant_message":"\#(said)"}"#
        try "#!/bin/sh\nsleep \(seconds)\nprintf '%s' '\(event)' | '\(hostExecutable.path)' hook claude Stop\nexec sleep 600\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    /// NOTE-18 (#225): an agent's notice floats over the terminal and takes
    /// no room from it: the session in front has the same rows, and its
    /// terminal the same place, before the notice shows, while it is on
    /// show and after it is dismissed. Before the change the notice was a
    /// banner above the terminal, which lost its height while it showed.
    func testAFloatingNoticeLeavesTheTerminalItsSize() throws {
        let phone = try device()
        let script = try standInDone("build", after: 10, said: "The build passes.")
        phone.send(.create(CreateRequest(command: script.path, cwd: project.path, title: "build")))
        wait("the agent's session") { phone.sessions.count == 1 }
        let agent = try XCTUnwrap(phone.sessions.first?.id)
        try bringAppToFront()
        app.press(.id("session-\(agent)"))
        app.wait(for: .id("terminal-\(agent)"))
        func rows() -> Int? { phone.sessions.first { $0.id == agent }?.size.rows }
        func place() -> CGRect? { app.frame(of: .id("terminal-\(agent)")) }
        // The size the Mac shows it at, once it has settled.
        var before = rows()
        wait("the terminal's size to settle", timeout: 8) {
            Thread.sleep(forTimeInterval: 1)
            defer { before = rows() }
            return before != nil && before == rows()
        }
        let rowsBefore = try XCTUnwrap(rows())
        let placeBefore = try XCTUnwrap(place())
        XCTAssertFalse(app.exists(.id("floating-notice-\(agent)")), "the agent was done before its terminal was measured")

        // Done: its notice shows, the session in front as any other (#180).
        app.wait(for: .id("floating-notice-\(agent)"), timeout: 20)
        app.wait(for: .containing("is done"))
        app.wait(for: .containing("The build passes."))
        // Long enough for a new size to reach the host, if there were one.
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(rows(), rowsBefore, "the terminal changed size when the notice showed")
        XCTAssertEqual(place(), placeBefore, "the terminal moved when the notice showed")
        // Over the terminal, at its top, in the centre of the middle.
        let card = try XCTUnwrap(app.frame(of: .id("floating-notice-\(agent)")))
        XCTAssertTrue(placeBefore.insetBy(dx: -20, dy: -20).contains(card), "the notice is not over the terminal: \(card) in \(placeBefore)")
        XCTAssertEqual(card.midX, placeBefore.midX, accuracy: 4, "the notice is not in the centre of the middle")
        XCTAssertLessThanOrEqual(card.width, 560)
        shot("floating-notice")

        app.press(.id("floating-notice-dismiss-\(agent)"))
        app.waitGone(.id("floating-notice-\(agent)"))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(rows(), rowsBefore, "the terminal changed size when the notice went")
        XCTAssertEqual(place(), placeBefore, "the terminal moved when the notice went")
    }

    /// NOTE-19 (#225): two agents done are two notices, each a card with
    /// its own buttons, the newest on top; one dismissed leaves the other.
    func testTheNoticesOfTwoAgentsAreStacked() throws {
        let phone = try device()
        app.press(.button("Shell"))
        wait("the shell to start") { phone.sessions.count == 1 }
        let shell = try XCTUnwrap(phone.sessions.first?.id)
        phone.send(.create(CreateRequest(command: try standInDone("tests", after: 3, said: "All tests pass.").path, cwd: project.path, title: "tests")))
        phone.send(.create(CreateRequest(command: try standInDone("docs", after: 7, said: "The docs are written.").path, cwd: project.path, title: "docs")))
        wait("the agents' sessions") { phone.sessions.count == 3 }
        let tests = try XCTUnwrap(phone.sessions.first { $0.title == "tests" }?.id)
        let docs = try XCTUnwrap(phone.sessions.first { $0.title == "docs" }?.id)
        try bringAppToFront()
        app.press(.id("session-\(shell)"))

        app.wait(for: .id("floating-notice-\(tests)"), timeout: 20)
        app.wait(for: .id("floating-notice-\(docs)"), timeout: 20)
        XCTAssertNotNil(app.first(.id("floating-notice-\(tests)")), "the first notice went when the second came")
        XCTAssertTrue(app.exists(.containing("All tests pass.")) && app.exists(.containing("The docs are written.")))
        for session in [tests, docs] {
            XCTAssertNotNil(app.first(.id("floating-notice-open-\(session)")), "a notice without its Open")
            XCTAssertNotNil(app.first(.id("floating-notice-dismiss-\(session)")), "a notice without its Dismiss")
        }
        // The newest on top: accessibility counts from the top of the screen.
        wait("the notices in their places") {
            guard let older = self.app.frame(of: .id("floating-notice-\(tests)")), let newer = self.app.frame(of: .id("floating-notice-\(docs)")) else { return false }
            return newer.maxY <= older.minY
        }
        shot("floating-notices-stacked")

        app.press(.id("floating-notice-dismiss-\(docs)"))
        app.waitGone(.id("floating-notice-\(docs)"))
        XCTAssertNotNil(app.first(.id("floating-notice-\(tests)")), "dismissing one notice took the other")
        // Open shows the other's session, and its notice goes.
        app.press(.id("floating-notice-open-\(tests)"))
        app.wait(for: .id("terminal-\(tests)"))
        app.waitGone(.id("floating-notice-\(tests)"))
    }

    /// NOTE-20 (#225): a notice of an agent that is done goes by itself
    /// after its time (10 seconds; 4 here, `AGENTTERM_NOTICE_SECONDS`), its
    /// session still unseen; one of an agent that waits is still there
    /// after that time.
    func testADoneNoticeGoesAfterItsTimeAndOneThatWaitsStays() throws {
        let phone = try device()
        app.press(.button("Shell"))
        wait("the shell to start") { phone.sessions.count == 1 }
        let shell = try XCTUnwrap(phone.sessions.first?.id)
        let asks = try standInAgent(
            "asks", hook: "PermissionRequest", event: #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"make deploy"}}"#)
        phone.send(.create(CreateRequest(command: asks.path, cwd: project.path, title: "deploy")))
        phone.send(.create(CreateRequest(command: try standInDone("tests", after: 3, said: "All tests pass.").path, cwd: project.path, title: "tests")))
        wait("the agents' sessions") { phone.sessions.count == 3 }
        let deploy = try XCTUnwrap(phone.sessions.first { $0.title == "deploy" }?.id)
        let tests = try XCTUnwrap(phone.sessions.first { $0.title == "tests" }?.id)
        try bringAppToFront()
        app.press(.id("session-\(shell)"))

        app.wait(for: .id("floating-notice-\(deploy)"), timeout: 20)
        app.wait(for: .id("floating-notice-\(tests)"), timeout: 20)
        let shown = Date()
        // NOTE-21: the done one counts down the seconds it has left; the one
        // that waits has no countdown, as it does not go by itself.
        let countdown = try XCTUnwrap(app.wait(for: .id("floating-notice-countdown-\(tests)")))
        XCTAssertTrue(countdown.text.contains("Closes in "), "the countdown does not say what it counts: \(countdown.summary)")
        XCTAssertNil(app.first(.id("floating-notice-countdown-\(deploy)")), "a notice that waits counts down")
        shot("notice-countdown")
        // Gone by itself, not before its time.
        app.waitGone(.id("floating-notice-\(tests)"), timeout: 15)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(shown), 2, "the notice went before its time")
        XCTAssertEqual(phone.sessions.first { $0.id == tests }?.unseen, true, "a notice that went by itself was seen")
        // The one that waits: still there after that time again.
        Thread.sleep(forTimeInterval: 6)
        XCTAssertNotNil(app.first(.id("floating-notice-\(deploy)")), "a notice of an agent that waits went by itself")
        XCTAssertTrue(app.exists(.containing("needs permission")))
    }

    func testStartingSessionsAndFindingThemAgainAfterReopeningTheApp() throws {
        let phone = try device()
        // SES-2: a shell from the launch buttons.
        app.press(.button("Shell"))
        wait("the shell to start") { phone.sessions.count == 1 }
        let shell = phone.sessions[0]
        XCTAssertEqual(shell.cwd, project.path, "the session did not start in the selected folder")
        // SES-3: an agent, named after it.
        app.press(.button("Claude Code"))
        wait("the agent to start") { phone.sessions.count == 2 }
        let agent = try XCTUnwrap(phone.sessions.first { $0.id != shell.id })
        XCTAssertEqual(agent.title, "Claude Code")
        // TAB-1: each is a tab.
        app.wait(for: .containing("Claude Code"))

        // SES-6: what the program writes reaches another device too.
        phone.send(.attach(session: agent.id, size: .default))
        wait("the agent's first words on the other device") { phone.text(agent.id).contains("stand-in claude started") }

        // SES-12: what is typed and not sent is still there after the app
        // was closed. Typed from the other device: the app only has to show it.
        phone.send(.attach(session: shell.id, size: .default))
        phone.connection.sendInput(Data("echo not-sent-yet".utf8), to: shell.id)
        wait("the typing echoed") { phone.text(shell.id).contains("not-sent-yet") }

        // SES-4: the sessions outlive the app.
        try relaunchApp()
        wait("both sessions after reopening") { self.app.all(.containing("Claude Code")).count >= 1 && phone.sessions.count == 2 }
        XCTAssertEqual(phone.sessions.map(\.id).sorted(), [shell.id, agent.id].sorted())
        // And what was typed is what a device that opens the session now is shown.
        let later = try device("later")
        later.send(.attach(session: shell.id, size: .default))
        wait("what was typed, replayed") { later.text(shell.id).contains("not-sent-yet") }
    }

    /// PERF-15: a session that is not looked at has only its last lines in
    /// the app; looked at, it has them all, asked of the host.
    func testASessionHasAllItsLinesOnceItIsLookedAt() throws {
        let phone = try device()
        func start(_ title: String, _ command: String) throws -> SessionID {
            phone.send(.create(CreateRequest(command: command, cwd: project.path, title: title)))
            wait(title) { phone.sessions.contains { $0.title == title } }
            return try XCTUnwrap(phone.sessions.first { $0.title == title }).id
        }
        let short = try start("short", "cat")
        let long = try start("long", "sh -c 'seq 1 2000; exec cat'")
        func linesAbove() -> Int { app.first(.id("terminal-view")).flatMap { $0.placeholder.split(separator: " ").first.flatMap { Int($0) } } ?? -1 }
        app.press(.id("session-\(short)"))
        app.wait("the short one shown") { linesAbove() == 0 }
        // What came while it was out of sight.
        wait("all of it written") { phone.text(long).contains("2000") }
        app.press(.id("session-\(long)"))
        app.wait("all of its lines") { linesAbove() > 1_900 }
        // Back and forth keeps them: nothing is asked for twice.
        app.press(.id("session-\(short)"))
        app.wait("the short one again") { linesAbove() == 0 }
        app.press(.id("session-\(long)"))
        app.wait("all of its lines at once", timeout: 1) { linesAbove() > 1_900 }
    }

    /// PERF-15: nobody presses the session the app opens with.
    func testTheSessionTheAppOpensWithHasAllItsLines() throws {
        let phone = try device()
        phone.send(.create(CreateRequest(command: "sh -c 'seq 1 2000; exec cat'", cwd: project.path, title: "long")))
        wait("all of it written") { phone.sessions.first.map { phone.text($0.id).contains("2000") } ?? false }
        try relaunchApp()
        app.wait("all of its lines", timeout: 20) {
            self.app.first(.id("terminal-view")).flatMap { $0.placeholder.split(separator: " ").first.flatMap { Int($0) } } ?? -1 > 1_900
        }
    }

    func testASessionAnotherDeviceIsUsingIsShownAtThatDevicesSize() throws {
        let phone = try device()
        app.press(.button("Shell"))
        wait("the shell") { phone.sessions.count == 1 }
        let id = phone.sessions[0].id
        // Only shown on the phone, the session keeps the Mac's size.
        phone.send(.attach(session: id, size: TermSize(cols: 40, rows: 20)))
        wait("the Mac's size, told to the phone") { (phone.size(of: id)?.cols ?? 0) > 40 }
        XCTAssertFalse(app.exists(.button("Use This Size")))
        // SIZE-4: used on the phone, it has the phone's size, and the Mac says so and offers to take it back.
        phone.send(.takeControl(session: id, size: TermSize(cols: 40, rows: 20)))
        wait("the phone's size") { phone.size(of: id) == TermSize(cols: 40, rows: 20) }
        app.wait(for: .button("Use This Size"), timeout: 15)
        // SIZE-10 (#120): named, as the device named itself.
        app.wait(for: .containing("In use on iPhone · 40×20"))
        app.press(.button("Use This Size"))
        app.waitGone(.button("Use This Size"), timeout: 15)
        wait("the Mac's size again") { (phone.size(of: id)?.cols ?? 0) > 40 }
    }

    /// SIZE-9: a session another device uses at a grid larger than its
    /// pane here, an iPad's, is shown whole, scaled down to fit: its last
    /// rows, where the prompt is, are not cut off under the pane.
    func testALargerDevicesSessionIsShownWhole() throws {
        let pad = try device("iPad")
        app.press(.button("Shell"))
        wait("the shell") { pad.sessions.count == 1 }
        let id = pad.sessions[0].id
        let large = TermSize(cols: 300, rows: 100)
        pad.send(.attach(session: id, size: large))
        pad.send(.takeControl(session: id, size: large))
        wait("the iPad's size") { pad.size(of: id) == large }
        app.wait(for: .button("Use This Size"), timeout: 15)
        app.wait(for: .containing("In use on iPad · 300×100"))
        // Something on the last row, to look at in the picture.
        pad.connection.sendInput(Data("clear; tput cup 99 0; printf LAST-ROW\n".utf8), to: id)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot("larger-device")
        XCTAssertEqual(app.first(.id("terminal-view"))?.help, "whole grid in sight")
        // Taken back, it fills the pane again.
        app.press(.button("Use This Size"))
        app.waitGone(.button("Use This Size"), timeout: 15)
        app.wait("the terminal whole at the window's size") { self.app.first(.id("terminal-view"))?.help == "whole grid in sight" }
    }

    /// SIZE-12 (#167): a session a phone uses at a grid narrower than the
    /// pane but taller, stays in the middle, as SIZE-5 has it, and none of
    /// it is cut off: its first row and its last are in sight.
    func testANarrowButTallDevicesSessionIsShownWhole() throws {
        let phone = try device("iPhone")
        app.press(.button("Shell"))
        wait("the shell") { phone.sessions.count == 1 }
        let id = phone.sessions[0].id
        let tall = TermSize(cols: 45, rows: 120)
        phone.send(.attach(session: id, size: tall))
        phone.send(.takeControl(session: id, size: tall))
        wait("the phone's size") { phone.size(of: id) == tall }
        app.wait(for: .button("Use This Size"), timeout: 15)
        phone.connection.sendInput(Data("clear; printf FIRST-ROW; tput cup 119 0; printf LAST-ROW\n".utf8), to: id)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot("narrow-tall-device")
        XCTAssertEqual(app.first(.id("terminal-view"))?.help, "whole grid in sight")
    }

    /// SIZE-13 (#167): a phone that uses a session at a grid that fits, then
    /// at one taller than the pane, as when it is turned or its keyboard
    /// goes: the new grid is laid out again, whole.
    func testADevicesGridThatGrowsIsLaidOutAgain() throws {
        let phone = try device("iPhone")
        app.press(.button("Shell"))
        wait("the shell") { phone.sessions.count == 1 }
        let id = phone.sessions[0].id
        let small = TermSize(cols: 45, rows: 20)
        phone.send(.attach(session: id, size: small))
        phone.send(.takeControl(session: id, size: small))
        wait("the phone's size") { phone.size(of: id) == small }
        app.wait(for: .button("Use This Size"), timeout: 15)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let tall = TermSize(cols: 45, rows: 120)
        phone.send(.resize(session: id, size: tall))
        wait("the phone's new size") { phone.size(of: id) == tall }
        phone.connection.sendInput(Data("clear; printf FIRST-ROW; tput cup 119 0; printf LAST-ROW\n".utf8), to: id)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot("grown-device")
        XCTAssertEqual(app.first(.id("terminal-view"))?.help, "whole grid in sight")
    }
}

/// LAUNCH-9 (#223): with the four agents installed, the buttons in the
/// middle of an empty folder are five, and keep their labels in the smallest
/// window.
final class LaunchButtonsTests: MacUITestCase {
    /// Stand-ins for the two agents the other tests leave not installed.
    /// They are only listed here, never started.
    override func beforeTheHostStarts() throws {
        for name in ["agy", "copilot"] {
            let file = root.appendingPathComponent("agents").appendingPathComponent(name)
            try "#!/bin/sh\nexit 0\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
    }

    private static let titles = ["Claude Code", "Codex", "Antigravity", "Copilot CLI", "Shell"]

    /// Where each button of the middle is: the one under the sentence, not
    /// the header's of the same name.
    private func middleButtons() -> [String: CGRect] {
        guard let sentence = app.frame(of: .containing("Start an agent in this folder.")) else { return [:] }
        var found: [String: CGRect] = [:]
        for title in Self.titles {
            found[title] = app.all(.button(title)).compactMap { MacDriver.frame($0.element) }.first { $0.minY >= sentence.maxY }
        }
        return found
    }

    /// The app's window at its smallest, 940 × 540, which is asked for by
    /// name: nothing here relies on the window refusing a smaller one.
    private func shrinkTheWindow() throws -> CGRect {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.pid), kAXMainWindowAttribute as CFString, &value)
        let window = try XCTUnwrap(value.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }, "the app has no main window")
        var wanted = CGSize(width: 940, height: 540)
        let size = try XCTUnwrap(AXValueCreate(.cgSize, &wanted))
        XCTAssertEqual(AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, size), .success, "the window was not resized")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        return try XCTUnwrap(MacDriver.frame(window))
    }

    /// LAUNCH-9 (#223): each of the five keeps its label whole on one
    /// line, with the window at its smallest: as
    /// wide as in a wide window, as tall as the shortest, inside the
    /// window and over no other. Before the fix they were squeezed into
    /// one row and their labels broke inside words ("Antigra/vity").
    func testTheLaunchButtonsOfAnEmptyFolderKeepTheirLabelsOnOneLine() throws {
        app.wait(for: .text("project, folder"), timeout: 15)
        app.press(.id("folder-\(project.path)"))
        app.wait(for: .containing("Start an agent in this folder."), timeout: 15)
        app.wait("the five buttons in the middle", timeout: 20) { self.middleButtons().count == Self.titles.count }
        // As the window opens, each as wide as its label asks.
        let wide = middleButtons()

        let window = try shrinkTheWindow()
        XCTAssertEqual(window.width, 940, accuracy: 1, "the window is not at its smallest width")
        XCTAssertEqual(window.height, 592, accuracy: 1, "the window is not at its smallest height, 540 below its header")
        app.wait("the five buttons still in the middle", timeout: 15) { self.middleButtons().count == Self.titles.count }
        let narrow = middleButtons()
        shot("launch-buttons")

        let oneLine = try XCTUnwrap(narrow.values.map(\.height).min())
        XCTAssertLessThan(oneLine, 44, "no button is one line tall")
        for title in Self.titles {
            let frame = try XCTUnwrap(narrow[title], "\(title) has no button in the middle")
            // A second line would add its height, about 16 points; a menu's button may differ from a plain one by a point or two.
            XCTAssertLessThan(frame.height, oneLine + 6, "\(title) takes more than one line: \(frame)")
            XCTAssertEqual(frame.width, wide[title]?.width ?? 0, accuracy: 0.5, "\(title) is squeezed, its label cut or broken: \(frame)")
            XCTAssertTrue(window.contains(frame), "\(title) is cut by the window \(window): \(frame)")
            for other in Self.titles where other != title {
                XCTAssertFalse(frame.intersects(narrow[other] ?? .null), "\(title) is over \(other)")
            }
        }
    }
}

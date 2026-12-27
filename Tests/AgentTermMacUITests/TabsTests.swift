import AgentTermProtocol
import XCTest

/// The strip of tabs, the bar of places and the window's panes.
final class TabsTests: MacUITestCase {
    func testTabsAreShownPinnedAndClosed() throws {
        let phone = try device()
        app.menu(["File", "New Shell"])
        app.menu(["File", "New Claude Code"])
        app.menu(["File", "New Codex"])
        wait("three sessions") { phone.sessions.count == 3 }
        // TAB-1: each agent is a tab, the shell is in the Shells tab (#127),
        // and picking a session from the sidebar shows it.
        let shell = try XCTUnwrap(phone.sessions.first { $0.title != "Claude Code" && $0.title != "Codex" })
        let claude = try XCTUnwrap(phone.sessions.first { $0.title == "Claude Code" })
        app.press(.id("session-\(shell.id)"))
        app.wait(for: .id("strip-shells"))
        app.wait(for: .id("item-\(shell.id)"))
        XCTAssertFalse(app.exists(.id("tab-\(shell.id)")), "the shell has a tab of its own")
        XCTAssertTrue(app.exists(.id("tab-\(claude.id)")), "the agent has no tab of its own")
        // TAB-2: the tab in front is pinned, and the host has it so.
        app.press(.id("session-\(claude.id)"))
        app.menu(["Tab", "Pin Tab"])
        wait("the host to know the pin") { phone.tabLayout?.pinned.contains(claude.layoutID) ?? false }
        // TAB-3: the arrangement is there again when the app is opened again.
        let arranged = phone.tabLayout
        try relaunchApp()
        wait("the same arrangement after reopening") { phone.tabLayout == arranged && self.app.exists(.id("session-\(claude.id)")) }

        // SES-10: ending the session in front asks first, then ends it everywhere.
        app.press(.id("session-\(claude.id)"))
        app.menu(["Tab", "End Session"])
        // Nothing ends before the answer.
        app.wait(for: .button("End Session"))
        XCTAssertTrue(phone.sessions.contains { $0.id == claude.id }, "the session ended without asking")
        app.press(.button("End Session"))
        wait("the session to end") { !phone.sessions.contains { $0.id == claude.id } }
        app.waitGone(.id("session-\(claude.id)"))
    }

    /// WIN-4: the bar of places shows Settings at the left and in the middle,
    /// over the terminal, which is there again after.
    func testTheBarOfPlaces() throws {
        let phone = try device()
        app.press(.button("Shell"))
        wait("the shell") { phone.sessions.count == 1 }
        app.wait(for: .id("session-\(phone.sessions[0].id)"))
        app.wait(for: .text("project, folder"))
        // Two places: what went with 0.16.0 has none.
        XCTAssertEqual(Set(app.nodes().map(\.identifier).filter { $0.hasPrefix("place-") }), ["place-sessions", "place-settings"])

        app.press(.id("place-settings"))
        app.wait(for: .text("SETTINGS"))
        XCTAssertFalse(app.exists(.text("project, folder")), "the folders are still listed")
        for pane in ["general", "shell", "hooks", "permissions", "privacy"] { app.wait(for: .id("settings-\(pane)")) }
        app.wait(for: .id("menu-bar"))
        shot("win-4-settings")
        app.press(.button("Privacy"))
        app.wait(for: .containing("Send crash reports"))

        // WIN-5: a session started from the header while Settings is shown
        // is shown in Sessions.
        // By its id: Settings has a pane of the same name.
        app.press(.id("launch-shell"))
        wait("the second shell") { phone.sessions.count == 2 }
        app.wait(for: .text("FOLDERS"))
        app.press(.id("place-settings"))
        app.wait(for: .text("SETTINGS"))
        app.press(.id("place-sessions"))
        app.wait(for: .text("project, folder"))
        app.wait(for: .id("session-\(phone.sessions[0].id)"))
        app.waitGone(.containing("Send crash reports"))
        shot("win-4-sessions")
    }

    /// SIZE-7: a session started on the Mac starts at the size its pane has,
    /// not one a little larger that it is made smaller to once it is shown:
    /// the first prompt is drawn for the width the terminal has.
    func testASessionStartsAtTheSizeOfItsPane() throws {
        let phone = try device()
        app.press(.button("Shell"))
        wait("the shell") { phone.sessions.count == 1 }
        let id = phone.sessions[0].id
        let started = try XCTUnwrap(
            phone.messages.lazy.compactMap { message -> TermSize? in
                guard case .sessions(let list) = message else { return nil }
                return list.first { $0.id == id }?.size
            }.first)
        // Shown, and laid out, the pane says the size it fits. The phone
        // only watches, and is told the size.
        phone.send(.attach(session: id, size: .default))
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let shown = try XCTUnwrap(phone.size(of: id))
        XCTAssertEqual(started, shown, "started at \(started.cols) × \(started.rows), shown at \(shown.cols) × \(shown.rows)")
    }

    func testTheFolderListHidesAndTheTextSize() throws {
        // WIN-3: the folder list hides and shows.
        app.wait(for: .text("project, folder"))
        app.press(.id("place-sessions"))
        app.waitGone(.text("project, folder"))
        // Which Mac the window is about stays in the header.
        XCTAssertTrue(app.exists(.id("mac-switcher")))
        app.press(.id("place-sessions"))
        app.wait(for: .text("project, folder"))

        // SIZE-5: larger text means fewer columns for the session.
        let phone = try device()
        app.press(.button("Shell"))
        wait("the shell") { phone.sessions.count == 1 }
        let id = phone.sessions[0].id
        // The phone only watches: the size stays the Mac's, and the phone is told what it is.
        phone.send(.attach(session: id, size: .default))
        wait("the session's size") { (phone.size(of: id)?.cols ?? 0) > 20 }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let before = try XCTUnwrap(phone.size(of: id))
        for _ in 0..<4 { app.menu(["View", "Bigger Text"]) }
        wait("fewer columns after the text grew", timeout: 15) { (phone.size(of: id)?.cols ?? before.cols) < before.cols }
        app.menu(["View", "Actual Size"])
        wait("the columns back", timeout: 15) { phone.size(of: id)?.cols == before.cols }
    }
}

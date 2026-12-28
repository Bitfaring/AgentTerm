import AgentTermProtocol
import XCTest

/// The tabs of a project and its pane (#69): PANE-9, PANE-11, PANE-12 and
/// TABS-3 in docs/TESTING.md.
///
/// What a pane does is asked of the pane itself, as VoiceOver would, more
/// than of the Tab menu: the menu's items are made again whenever the tabs
/// change, and an item found a moment before may be gone when it is pressed.
final class PaneUITests: MacUITestCase {
    /// Starts a shell from the File menu, in the pane the keyboard is in,
    /// and returns it once the host lists it and the strip shows its tab.
    @discardableResult
    private func newShell(_ phone: Device, count: Int) throws -> SessionInfo {
        app.menu(["File", "New Shell"])
        wait("shell \(count) to start") { phone.sessions.count == count }
        let shell = try XCTUnwrap(phone.sessions.max { $0.id < $1.id })
        app.wait(for: .id("tab-\(shell.id)"))
        return shell
    }

    /// The sessions a pane's strip has a tab for.
    private func tabs(inPane pane: String) -> Set<SessionID> {
        let nodes = app.nodes()
        guard let index = nodes.firstIndex(where: { $0.identifier == "pane-\(pane)" }) else { return [] }
        let depth = nodes[index].depth
        var found: Set<SessionID> = []
        for node in nodes[(index + 1)...] {
            if node.depth <= depth { break }
            if node.identifier.hasPrefix("tab-"), let id = SessionID(node.identifier.dropFirst(4)) { found.insert(id) }
        }
        return found
    }

    /// TABS-6 (#152): the list on the left marks the row the user picked:
    /// a folder itself, not the shell its pane shows; a shell, alone.
    func testTheListMarksTheRowPicked() throws {
        let phone = try device()
        let shell = try newShell(phone, count: 1)
        let folder = "folder-\(project.path)"
        app.wait("the shell picked") { self.app.isSelected(.id("session-\(shell.id)")) }
        app.press(.id(folder))
        app.wait("the folder picked") { self.app.isSelected(.id(folder)) }
        XCTAssertFalse(app.isSelected(.id("session-\(shell.id)")), "the shell is marked, not the folder")
        XCTAssertTrue(app.exists(.id("terminal-\(shell.id)")), "the folder's panes are not shown as they were left")
        app.press(.id("session-\(shell.id)"))
        app.wait("the shell picked again") { self.app.isSelected(.id("session-\(shell.id)")) }
        XCTAssertFalse(app.isSelected(.id(folder)))
        app.perform("Remove from List", on: .id(folder))
        app.waitGone(.id(folder))
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.path))
        XCTAssertTrue(phone.sessions.contains { $0.id == shell.id })
    }

    /// TABS-3: a shell's tab ends that shell alone, asked first while it runs
    /// a command; cancelled, it runs on. TABS-7: at its prompt, it ends at
    /// once, nothing asked.
    func testClosingAShellsTabEndsThatShellAlone() throws {
        let phone = try device()
        let first = try newShell(phone, count: 1)
        let second = try newShell(phone, count: 2)
        // The host takes keys only from a device that shows the session.
        phone.send(.attach(session: second.id, size: TermSize(cols: 80, rows: 24)))
        phone.connection.sendInput(Data("sleep 600\n".utf8), to: second.id)
        wait("the command running") { phone.sessions.first { $0.id == second.id }?.running == true }
        app.perform("End Session", on: .id("tab-\(second.id)"))
        app.wait(for: .text(CloseWords.endMessage))
        app.press(.button("Cancel"))
        XCTAssertEqual(phone.sessions.count, 2, "a shell ended though the question was cancelled")
        app.perform("End Session", on: .id("tab-\(second.id)"))
        app.press(.button(CloseWords.endButton))
        wait("the shell ended, the other not") { phone.sessions.map(\.id) == [first.id] }
        app.waitGone(.id("tab-\(second.id)"))

        wait("the first at its prompt") { phone.sessions.first?.running == false }
        app.perform("End Session", on: .id("tab-\(first.id)"))
        wait("the shell ended without a question") { phone.sessions.isEmpty }
        XCTAssertFalse(app.exists(.text(CloseWords.endMessage)), "it asked about an idle shell")
    }

    /// PANE-9: one strip for a project, with every one of its tabs: no way
    /// to give it a second one; its tabs are split under it (SPLIT-1).
    func testAProjectHasOneStrip() throws {
        let phone = try device()
        let first = try newShell(phone, count: 1)
        let second = try newShell(phone, count: 2)
        XCTAssertEqual(tabs(inPane: "pane-1"), [first.id, second.id])
        XCTAssertFalse(app.exists(.button("New Tab")), "the strip has a button that starts a tab")
        XCTAssertFalse(app.exists(.button("Pane")), "the strip has a button that splits")
        for action in ["Split Right", "Split Down", "Close Pane", "Show This Pane Alone"] {
            XCTAssertFalse(app.offers(action, on: .id("pane-pane-1")), action)
        }
        for action in ["Move to New Pane Right", "Move to New Pane Below"] {
            XCTAssertFalse(app.offers(action, on: .id("tab-\(first.id)")), action)
        }
        let menu = app.nodes(menus: true).map(\.title)
        for item in ["Split Right", "Split Down", "Go to Pane", "Close Pane", "Move Tab to New Pane Right"] {
            XCTAssertFalse(menu.contains(item), "the menu bar has \(item)")
        }
        shot("one-pane")
    }

    /// PANE-11: each project has panes of its own; picking its folder shows
    /// them, and none of another project's tabs.
    func testEachProjectHasItsOwnPanes() throws {
        let phone = try device()
        let other = root.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        phone.send(.addFolder(path: other.path))
        app.wait(for: .text("other, folder"))
        let mine = try newShell(phone, count: 1)

        app.press(.text("other, folder"))
        app.waitGone(.id("tab-\(mine.id)"))
        let theirs = try newShell(phone, count: 2)
        XCTAssertEqual(theirs.cwd, other.path)
        XCTAssertFalse(app.exists(.id("tab-\(mine.id)")), "another project's shell is shown")

        app.press(.text("project, folder"))
        app.wait(for: .id("tab-\(mine.id)"))
        XCTAssertFalse(app.exists(.id("tab-\(theirs.id)")))
        // Picking a session of the other project in the list shows its panes.
        app.press(.id("session-\(theirs.id)"))
        app.wait(for: .id("tab-\(theirs.id)"))
        XCTAssertFalse(app.exists(.id("tab-\(mine.id)")))
    }

    /// SIZE-14 (#167): the case as the owner saw it, a shell below an
    /// agent, its part lower than the grid, used by a phone at
    /// 45×35: the grid stays in the middle, and none of it is cut off.
    func testAShellBelowAnAgentADeviceUsesIsShownWhole() throws {
        let phone = try device("iPhone")
        app.press(.button("Claude Code"))
        wait("the agent") { phone.sessions.contains { $0.agent == "claude" } }
        let agent = try XCTUnwrap(phone.sessions.first { $0.agent == "claude" })
        let shell = try shellBelow(agent, on: phone)
        let grid = TermSize(cols: 45, rows: 35)
        phone.send(.attach(session: shell.id, size: grid))
        phone.send(.takeControl(session: shell.id, size: grid))
        wait("the phone's size") { phone.size(of: shell.id) == grid }
        app.wait(for: .containing("In use on iPhone · 45×35"), timeout: 15)
        phone.connection.sendInput(Data("clear; printf FIRST-ROW; tput cup 34 0; printf LAST-ROW\n".utf8), to: shell.id)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot("agent-shell-device")
        // The shell's own terminal, inside its part.
        let nodes = app.nodes()
        let part = try XCTUnwrap(nodes.firstIndex { $0.identifier == "terminal-\(shell.id)" }, "the shell is not shown")
        let terminal = try XCTUnwrap(
            nodes[(part + 1)...].prefix { $0.depth > nodes[part].depth }.first { $0.identifier == "terminal-view" }, "the shell's terminal")
        XCTAssertEqual(terminal.help, "whole grid in sight")
    }

    /// PANE-12: an agent and a shell are tabs at one level (the owner's
    /// decision, 2026-12-27), in the strip and in the list alike; no tab
    /// holds others. Shown together, each is its part's, and the shell ends
    /// with neither the part nor the agent.
    func testAnAgentAndAShellAreTabsAtOneLevel() throws {
        let phone = try device()
        app.press(.button("Claude Code"))
        wait("the agent") { phone.sessions.contains { $0.agent == "claude" } }
        let agent = try XCTUnwrap(phone.sessions.first { $0.agent == "claude" })
        let shell = try shellBelow(agent, on: phone)
        XCTAssertEqual(tabs(inPane: "pane-1"), [agent.id, shell.id])
        for id in ["strip-shells", "sidebar-shells", "group-row"] { XCTAssertFalse(app.exists(.id(id)), "\(id): tabs are still held in a group") }
        XCTAssertTrue(app.exists(.id("terminal-\(agent.id)")), "the agent is not shown with the shell")
        let rows = app.nodes().map(\.identifier).filter { $0.hasPrefix("session-") }
        XCTAssertEqual(rows, ["session-\(agent.id)", "session-\(shell.id)"])
        let inset = Set(rows.compactMap { app.frame(of: .id($0))?.minX })
        XCTAssertEqual(inset.count, 1, "a row of the list is set in under another")
        shot("one-level")

        // Below off: the shell runs on, its tab in the strip.
        app.press(.id("split-below"))
        app.waitGone(.id("terminal-\(shell.id)"))
        XCTAssertTrue(app.exists(.id("tab-\(shell.id)")), "a hidden shell left the strip")
        XCTAssertTrue(phone.sessions.contains { $0.id == shell.id }, "hiding the shell ended it")
        // The agent ended: the shell goes on.
        app.perform("End Session", on: .id("tab-\(agent.id)"))
        app.press(.button(CloseWords.endButton))
        wait("the agent ended alone") { phone.sessions.map(\.id) == [shell.id] }
        app.wait(for: .id("terminal-\(shell.id)"))
    }
}

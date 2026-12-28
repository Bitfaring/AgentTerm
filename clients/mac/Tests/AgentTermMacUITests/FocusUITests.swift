import AgentTermProtocol
import XCTest

/// Picking a shell or a session puts the keyboard in it: PANE-16 in
/// docs/TESTING.md.
///
/// A click of the mouse is not tried: the tests press through
/// accessibility, and the mouse's own events cannot be given to the app
/// without moving the pointer of the person at the Mac.
final class FocusUITests: MacUITestCase {
    /// SPLIT-1: a project's tabs split (the owner's
    /// request, 2026-11-21): one on the right, the first not shown yet;
    /// one below, a new shell when none is left; each with the keyboard as
    /// it comes; picking one in the strip puts the keyboard in its part; its
    /// menu's Show on the Right puts it there, the two changing places;
    /// turned off, its shell keeps running in the strip.
    func testTheTabsSplitInThree() throws {
        let phone = try device()
        let first = try newShell(phone, count: 1)
        let second = try newShell(phone, count: 2)
        app.press(.id("tab-\(first.id)"))
        app.waitForKeyboard(in: "terminal-\(first.id)", "the first shell")
        // The right: the shell not on show.
        app.press(.id("split-right"))
        app.wait(for: .id("terminal-\(second.id)"), timeout: 10)
        XCTAssertTrue(app.exists(.id("terminal-\(first.id)")), "the left's shell went")
        app.waitForKeyboard(in: "terminal-\(second.id)", "the shell on the right")
        // Below: none left, a new one, there.
        app.press(.id("split-below"))
        wait("a third shell") { phone.sessions.count == 3 }
        let third = try XCTUnwrap(phone.sessions.max { $0.id < $1.id })
        app.wait(for: .id("terminal-\(third.id)"), timeout: 15)
        app.waitForKeyboard(in: "terminal-\(third.id)", "the shell below")
        XCTAssertTrue(app.exists(.id("terminal-\(first.id)")) && app.exists(.id("terminal-\(second.id)")), "not all three shown")
        shot("shells-in-three")
        // Picked in the row: the keyboard goes to its part, nothing moves.
        app.press(.id("tab-\(first.id)"))
        app.waitForKeyboard(in: "terminal-\(first.id)", "the left again")
        XCTAssertTrue(app.exists(.id("terminal-\(second.id)")) && app.exists(.id("terminal-\(third.id)")))
        // From its menu: the left's shell on the right, the two changing places.
        app.perform("Show on the Right", on: .id("tab-\(first.id)"))
        app.waitForKeyboard(in: "terminal-\(first.id)", "the first, now on the right")
        wait("the first on the right of the second") {
            guard let left = self.app.frame(of: .id("terminal-\(second.id)")), let right = self.app.frame(of: .id("terminal-\(first.id)")) else { return false }
            return right.minX > left.maxX - 1
        }
        // The right off: its shell runs, in the row, not on show.
        app.press(.id("split-right"))
        app.waitGone(.id("terminal-\(first.id)"))
        XCTAssertTrue(app.exists(.id("tab-\(first.id)")), "the shell on the right left the strip")
        XCTAssertEqual(phone.sessions.count, 3, "turning the right off ended its shell")
    }

    /// SPLIT-2 (#188): the left's shell shown on the right, which was
    /// off, is there alone, with the keyboard, and the left shows the other
    /// shell. Before the fix it was in both parts, one of them blank, and
    /// the keyboard went back to the left.
    func testTheLeftsShellShownOnTheRightLeavesTheLeftAnother() throws {
        let phone = try device()
        let first = try newShell(phone, count: 1)
        let second = try newShell(phone, count: 2)
        app.press(.id("tab-\(first.id)"))
        app.waitForKeyboard(in: "terminal-\(first.id)", "the first shell")
        XCTAssertEqual(app.first(.id("split-right"))?.value, "hidden")
        app.perform(TabSplitWords.right, on: .id("tab-\(first.id)"))
        app.wait(for: .id("terminal-\(second.id)"), timeout: 10)
        app.waitForKeyboard(in: "terminal-\(first.id)", "the first, now on the right")
        XCTAssertEqual(app.all(.id("terminal-\(first.id)")).count, 1, "the first shell is in two parts")
        XCTAssertEqual(app.first(.id("split-right"))?.value, "shown")
        wait("the second on the left of the first") {
            guard let left = self.app.frame(of: .id("terminal-\(second.id)")), let right = self.app.frame(of: .id("terminal-\(first.id)")) else { return false }
            return right.minX > left.maxX - 1
        }
        shot("left-to-right")
        // Below's shell shown on a right that is off: there alone, and
        // below closes.
        app.press(.id("split-below"))
        wait("a third shell") { phone.sessions.count == 3 }
        let third = try XCTUnwrap(phone.sessions.max { $0.id < $1.id })
        app.wait(for: .id("terminal-\(third.id)"), timeout: 15)
        app.press(.id("split-right"))
        app.waitGone(.id("terminal-\(first.id)"))
        app.perform(TabSplitWords.right, on: .id("tab-\(third.id)"))
        app.waitForKeyboard(in: "terminal-\(third.id)", "the third, now on the right")
        XCTAssertEqual(app.all(.id("terminal-\(third.id)")).count, 1, "the third shell is in two parts")
        XCTAssertEqual(app.first(.id("split-right"))?.value, "shown")
        XCTAssertEqual(app.first(.id("split-below"))?.value, "hidden")
        wait("the second on the left of the third") {
            guard let left = self.app.frame(of: .id("terminal-\(second.id)")), let right = self.app.frame(of: .id("terminal-\(third.id)")) else { return false }
            return right.minX > left.maxX - 1
        }
        shot("below-to-right")
    }

    /// SPLIT-8 (#188): the keys that pick a tab (⌘ and its number, ⇧⌘],
    /// ⇧⌘[) move none between parts, nor do those that go to a part (⌥⌘←,
    /// ⌥⌘→). One shown in a
    /// part takes the keyboard there; one not shown takes the place of the
    /// shell in the part with the keyboard, which stays in the strip. No
    /// shell is ever in two parts.
    func testTheKeysThatPickATabMoveNoneBetweenParts() throws {
        let phone = try device()
        let shells = [try newShell(phone, count: 1), try newShell(phone, count: 2), try newShell(phone, count: 3)]
        app.press(.id("tab-\(shells[0].id)"))
        app.waitForKeyboard(in: "terminal-\(shells[0].id)", "the first shell")
        app.press(.id("split-right"))
        wait("a shell on the right") { shells.dropFirst().contains { self.app.exists(.id("terminal-\($0.id)")) } }
        let right = try XCTUnwrap(shells.dropFirst().first { app.exists(.id("terminal-\($0.id)")) })
        let free = try XCTUnwrap(shells.dropFirst().first { $0.id != right.id })
        app.waitForKeyboard(in: "terminal-\(right.id)", "the shell on the right")
        func assertEachOnce(_ when: String) {
            for shell in shells { XCTAssertLessThanOrEqual(app.all(.id("terminal-\(shell.id)")).count, 1, "shell \(shell.id) in two parts \(when)") }
        }
        // Every shell has the same name, so its tab's item is not found by it.
        func pickTab(_ number: Int) { app.press(.id("tab-\(shells[number - 1].id)")) }
        func number(_ shell: SessionInfo) -> Int { (shells.firstIndex { $0.id == shell.id } ?? 0) + 1 }
        // The left's shell, by its tab: the keyboard goes there.
        pickTab(number(shells[0]))
        app.waitForKeyboard(in: "terminal-\(shells[0].id)", "the left's shell, by its tab")
        XCTAssertTrue(app.exists(.id("terminal-\(right.id)")), "the right's shell went")
        assertEachOnce("after the left's was picked by its tab")
        // The right's, by its tab, from the left: the keyboard goes
        // there, and it stays on the right.
        pickTab(number(right))
        app.waitForKeyboard(in: "terminal-\(right.id)", "the right's shell, by its tab")
        XCTAssertTrue(app.exists(.id("terminal-\(shells[0].id)")), "the left's shell went")
        assertEachOnce("after the right's was picked by its tab")
        wait("the right's shell still on the right") {
            guard let left = self.app.frame(of: .id("terminal-\(shells[0].id)")), let shown = self.app.frame(of: .id("terminal-\(right.id)")) else { return false }
            return shown.minX > left.maxX - 1
        }
        // The one not shown, from the right: in the right's place, the
        // right's still in the strip, the left as it was.
        pickTab(number(free))
        app.waitForKeyboard(in: "terminal-\(free.id)", "the free shell, on the right")
        app.waitGone(.id("terminal-\(right.id)"))
        XCTAssertTrue(app.exists(.id("terminal-\(shells[0].id)")), "the left's shell went")
        XCTAssertTrue(app.exists(.id("tab-\(right.id)")), "the right's shell left the strip")
        assertEachOnce("after the free one was picked by its tab")
        // Next Tab goes the same way: from the free one, the next in the
        // strip and then back.
        let next = shells[number(free) % shells.count]
        app.menu(["Tab", "Next Tab"])
        app.waitForKeyboard(in: "terminal-\(next.id)", "the next in the strip")
        assertEachOnce("after Next Tab")
        app.menu(["View", "Keyboard to the Right"])
        app.wait("the keyboard on the right") { self.app.first(.id("tab-\(shells[0].id)"))?.value != "has the keyboard" }
        app.menu(["View", "Keyboard to the Left"])
        app.waitForKeyboard(in: "terminal-\(shells[0].id)", "the left's shell")
        assertEachOnce("after the keyboard went to each part")
        XCTAssertEqual(phone.sessions.count, 3, "a shell was started")
        shot("keys")
    }

    /// SPLIT-3 (#188): the one tab of the project, on the left, cannot
    /// be shown on the right, which would leave the left with none: the
    /// app says so at once, and nothing moves.
    func testTheLeftsOnlyShellStaysAndTheAppSaysWhy() throws {
        let phone = try device()
        let only = try newShell(phone, count: 1)
        app.waitForKeyboard(in: "terminal-\(only.id)", "the shell")
        app.perform(TabSplitWords.right, on: .id("tab-\(only.id)"))
        app.wait(for: .text(TabSplitWords.leftKeepsIt))
        shot("refused")
        app.press(.button("OK"))
        app.waitGone(.text(TabSplitWords.leftKeepsIt))
        XCTAssertEqual(app.all(.id("terminal-\(only.id)")).count, 1)
        XCTAssertEqual(app.first(.id("split-right"))?.value, "hidden")
        app.waitForKeyboard(in: "terminal-\(only.id)", "the shell, still on the left")
        XCTAssertEqual(phone.sessions.count, 1, "a shell was started")
    }

    @discardableResult
    private func newShell(_ phone: Device, count: Int) throws -> SessionInfo {
        app.menu(["File", "New Shell"])
        wait("shell \(count) to start") { phone.sessions.count == count }
        let shell = try XCTUnwrap(phone.sessions.max { $0.id < $1.id })
        app.wait(for: .id("tab-\(shell.id)"))
        return shell
    }

    /// PANE-16: picking a tab, or a session in the list at the left, gives
    /// its terminal the keyboard; so do Next and Previous Tab, which go
    /// round the project's tabs, one shown at a time.
    func testPickingGivesTheKeyboard() throws {
        let phone = try device()
        let first = try newShell(phone, count: 1)
        let second = try newShell(phone, count: 2)
        app.waitForKeyboard(in: "terminal-\(second.id)", "the new shell")

        app.press(.id("tab-\(first.id)"))
        app.waitForKeyboard(in: "terminal-\(first.id)", "the shell picked in the strip")
        app.press(.id("session-\(second.id)"))
        app.waitForKeyboard(in: "terminal-\(second.id)", "the session picked in the list")
        app.press(.id("session-\(first.id)"))
        app.waitForKeyboard(in: "terminal-\(first.id)", "the session picked in the list")
        XCTAssertEqual(app.selectedRows(), ["session-\(first.id)"])

        app.menu(["Tab", "Next Tab"])
        app.waitForKeyboard(in: "terminal-\(second.id)", "the next tab")
        XCTAssertFalse(app.exists(.id("terminal-\(first.id)")), "two shells of the user's are shown at once")
        app.menu(["Tab", "Next Tab"])
        app.waitForKeyboard(in: "terminal-\(first.id)", "round to the first")
        app.menu(["Tab", "Previous Tab"])
        app.waitForKeyboard(in: "terminal-\(second.id)", "the one before it")
    }
}

/// Parts waiting for new shells while the host's answers
/// are held back (`SlowProxy`), so that what comes in between is certain:
/// SPLIT-4 and SPLIT-5 in docs/TESTING.md (#189).
final class TabSplitWaitTests: MacUITestCase {
    private var proxy: SlowProxy!
    private var proxyPort: UInt16 = 0
    override var appPort: UInt16 { proxyPort }

    override func beforeTheAppStarts() throws {
        // As fast as the host: held only while a test says so.
        proxy = try SlowProxy(to: port, bytesPerSecond: 50_000_000)
        proxyPort = proxy.start()
    }

    override func tearDown() {
        // The app quit first: with the proxy gone under it, it started a
        // host of its own on the proxy's port, which its picture showed.
        super.tearDown()
        proxy?.stop()
    }

    @discardableResult
    private func newShell(_ phone: Device, count: Int) throws -> SessionInfo {
        app.menu(["File", "New Shell"])
        let shell = try started(phone, count: count)
        app.wait(for: .id("tab-\(shell.id)"))
        return shell
    }

    /// The host has a new shell, whether the app was told yet or not.
    private func started(_ phone: Device, count: Int) throws -> SessionInfo {
        wait("shell \(count) to start on the host") { phone.sessions.count == count }
        return try XCTUnwrap(phone.sessions.max { $0.id < $1.id })
    }

    /// What the test is about: while held, the app has not heard of the
    /// new shell. Once, a receive the proxy had asked for before it was
    /// held let the next answer through, and the app had the shell.
    private func assertNotHeardOf(_ shell: SessionInfo, file: StaticString = #filePath, line: UInt = #line) {
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertFalse(app.exists(.id("tab-\(shell.id)")), "the app heard of shell \(shell.id) while the host's answers were held", file: file, line: line)
    }

    /// SPLIT-4: the right and then below turned on before the first
    /// new shell is in the app: each shows a new shell of its own. Before
    /// the fix below took the right's wait, and the right stayed off.
    func testTheRightAndBelowEachGetANewShell() throws {
        let phone = try device()
        let first = try newShell(phone, count: 1)
        app.waitForKeyboard(in: "terminal-\(first.id)", "the shell")
        proxy.hold(true)
        app.press(.id("split-right"))
        let second = try started(phone, count: 2)
        assertNotHeardOf(second)
        app.press(.id("split-below"))
        let third = try started(phone, count: 3)
        assertNotHeardOf(third)
        proxy.hold(false)
        app.wait(for: .id("terminal-\(second.id)"), timeout: 15)
        app.wait(for: .id("terminal-\(third.id)"), timeout: 15)
        XCTAssertTrue(app.exists(.id("terminal-\(first.id)")), "the left's shell went")
        XCTAssertEqual(app.first(.id("split-right"))?.value, "shown")
        XCTAssertEqual(app.first(.id("split-below"))?.value, "shown")
        wait("the second on the right, the third below") {
            guard let left = self.app.frame(of: .id("terminal-\(first.id)")), let right = self.app.frame(of: .id("terminal-\(second.id)")),
                let below = self.app.frame(of: .id("terminal-\(third.id)"))
            else { return false }
            return right.minX > left.maxX - 1 && below.minY > left.maxY - 1 && below.minY > right.maxY - 1
        }
        shot("each-its-own")
    }

    /// SPLIT-5: while below waits for its new shell, a tab the project
    /// already had, picked in the strip, is not taken for it: it is shown
    /// where the keyboard is, and below gets the new one. Before the fix
    /// below took the shell picked.
    func testAWaitingPartTakesOnlyItsNewShell() throws {
        let phone = try device()
        let first = try newShell(phone, count: 1)
        let second = try newShell(phone, count: 2)
        app.press(.id("tab-\(first.id)"))
        app.waitForKeyboard(in: "terminal-\(first.id)", "the first shell")
        app.press(.id("split-right"))
        app.waitForKeyboard(in: "terminal-\(second.id)", "the shell on the right")
        proxy.hold(true)
        app.press(.id("split-below"))
        let third = try started(phone, count: 3)
        assertNotHeardOf(third)
        // The right off, then its shell picked in the strip: the left shows it.
        app.press(.id("split-right"))
        app.waitGone(.id("terminal-\(second.id)"))
        app.press(.id("tab-\(second.id)"))
        app.waitForKeyboard(in: "terminal-\(second.id)", "the second, picked")
        app.waitGone(.id("terminal-\(first.id)"))
        XCTAssertEqual(app.first(.id("split-below"))?.value, "hidden", "below took a tab the project had")
        proxy.hold(false)
        app.wait(for: .id("terminal-\(third.id)"), timeout: 15)
        XCTAssertEqual(app.first(.id("split-below"))?.value, "shown")
        XCTAssertEqual(app.all(.id("terminal-\(second.id)")).count, 1, "the second is in two parts")
        wait("the third below the second") {
            guard let top = self.app.frame(of: .id("terminal-\(second.id)")), let below = self.app.frame(of: .id("terminal-\(third.id)")) else { return false }
            return below.minY > top.maxY - 1
        }
        shot("below-its-own")
    }
}

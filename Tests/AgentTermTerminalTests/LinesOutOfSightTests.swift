import AgentTermProtocol
import XCTest

@testable import AgentTermTerminal

/// PERF-15: a terminal nobody looks at keeps its last lines only.
@MainActor
final class LinesOutOfSightTests: XCTestCase {
    private func controller(lines: Int) -> TerminalController {
        let controller = TerminalController(session: 1)
        controller.beginReplay(size: TermSize(cols: 80, rows: 60))
        write(lines, to: controller)
        return controller
    }

    private func write(_ lines: Int, to controller: TerminalController) {
        controller.feed(Data((1...lines).map { "line \($0)\r\n" }.joined().utf8))
    }

    /// The emulator lets go of whole pages of lines: no fewer than asked
    /// for are kept, and at most a page's or two more.
    private func assertKeeps(_ lines: Int, _ controller: TerminalController, _ message: String = "", line: UInt = #line) {
        let kept = controller.linesAbove ?? 0
        XCTAssertGreaterThanOrEqual(kept, lines, message, line: line)
        XCTAssertLessThan(kept, lines + 1_700, message, line: line)
    }

    func testOnlyTheLastLinesAreKeptUntilItIsLookedAt() {
        let controller = controller(lines: 3_000)
        XCTAssertGreaterThan(controller.linesAbove ?? 0, 2_900)
        controller.keepFewLines()
        assertKeeps(TerminalController.linesOutOfSight, controller)
        // What is written out of sight pushes the older lines out.
        write(20_000, to: controller)
        assertKeeps(TerminalController.linesOutOfSight, controller)

        XCTAssertTrue(controller.keepAllLines(), "the host is not asked for the lines that went")
        write(5_000, to: controller)
        XCTAssertGreaterThan(controller.linesAbove ?? 0, 5_400, "a terminal that is looked at keeps only a few lines")
        XCTAssertFalse(controller.keepAllLines(), "asked for again though it has them")
    }

    /// A terminal with more lines than the host keeps is left with them,
    /// also while a program has the other screen, on which it has none.
    func testItsOwnLinesAreCountedUnderTheOtherScreen() {
        let controller = controller(lines: 12_000)
        XCTAssertGreaterThan(controller.linesAbove ?? 0, 11_900)
        controller.feed(Data("one more\r\n\u{1b}[?1049h\u{1b}[2Jan agent".utf8))
        XCTAssertGreaterThan(controller.linesAbove ?? 0, 11_900)
        controller.feed(Data("\u{1b}[?1049l".utf8))
        XCTAssertGreaterThan(controller.linesAbove ?? 0, 11_900)
    }

    func testAShortSessionIsNotAskedForAgain() {
        let controller = controller(lines: 100)
        controller.keepFewLines()
        XCTAssertFalse(controller.keepAllLines(), "the host is asked for lines the terminal has")
    }

    func testHowFarItScrollsIsKeptForWhenItIsLookedAt() {
        let controller = controller(lines: 100)
        controller.keepFewLines()
        controller.setLooks(cursor: .block, blinks: true, scrollback: 1_000)
        write(20_000, to: controller)
        assertKeeps(TerminalController.linesOutOfSight, controller, "a setting gave it room out of sight")
        _ = controller.keepAllLines()
        write(20_000, to: controller)
        assertKeeps(1_000, controller)
    }
}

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
        // The emulator takes in what it is fed on its own time.
        var before: Int?
        for _ in 0..<50 where controller.linesAbove != before {
            before = controller.linesAbove
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
    }

    func testOnlyTheLastLinesAreKeptUntilItIsLookedAt() {
        let controller = controller(lines: 3_000)
        XCTAssertGreaterThan(controller.linesAbove ?? 0, 2_900)
        XCTAssertGreaterThanOrEqual(controller.linesEver, controller.linesAbove ?? 0)
        controller.keepFewLines()
        XCTAssertEqual(controller.linesAbove, TerminalController.linesOutOfSight)
        // What is written out of sight pushes the older lines out.
        write(2_000, to: controller)
        XCTAssertEqual(controller.linesAbove, TerminalController.linesOutOfSight)

        XCTAssertTrue(controller.keepAllLines(), "the host is not asked for the lines that went")
        write(2_000, to: controller)
        XCTAssertGreaterThan(controller.linesAbove ?? 0, 2_400, "a terminal that is looked at keeps only a few lines")
        XCTAssertFalse(controller.keepAllLines(), "asked for again though it has them")
    }

    /// Lines pushed out are counted still: such a terminal may have some
    /// that the host has not, and is left with them.
    func testLinesPushedOutAreCounted() {
        let controller = controller(lines: 100)
        controller.setLooks(cursor: .block, blinks: true, scrollback: 1_000)
        write(3_000, to: controller)
        XCTAssertEqual(controller.linesAbove, 1_000)
        XCTAssertGreaterThan(controller.linesEver, 2_900)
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
        write(3_000, to: controller)
        XCTAssertEqual(controller.linesAbove, TerminalController.linesOutOfSight, "a setting gave it room out of sight")
        _ = controller.keepAllLines()
        write(3_000, to: controller)
        XCTAssertEqual(controller.linesAbove, 1_000)
    }
}

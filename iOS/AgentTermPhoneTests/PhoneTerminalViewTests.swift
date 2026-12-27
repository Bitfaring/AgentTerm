import AgentTermProtocol
import AgentTermTerminal
import UIKit
import XCTest

/// The iPhone's terminal on its own, without the app around it.
@MainActor
final class PhoneTerminalViewTests: XCTestCase {
    private let size = CGSize(width: 380, height: 500)

    private func terminal(lines: Int) -> TerminalController {
        let controller = TerminalController(session: 1, fontSize: 13)
        lay(controller, size)
        controller.feed(Data((1...lines).map { "line \($0)" }.joined(separator: "\r\n").utf8))
        settle()
        return controller
    }

    /// As the container of the app lays it out: the size anew, where it is
    /// scrolled to kept.
    private func lay(_ controller: TerminalController, _ size: CGSize) {
        controller.view.bounds = CGRect(origin: controller.view.bounds.origin, size: size)
        controller.view.layoutIfNeeded()
        settle()
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }

    /// The last row is whole, and no more than a part of a row is empty under it.
    private func assertTheLastRowIsInSight(_ controller: TerminalController, _ when: String, line: UInt = #line) throws {
        let rows = try XCTUnwrap(controller.sizeThatFits).rows
        let row = controller.gridPixelSize.height / CGFloat(max(rows, 1))
        let cutOff = controller.view.contentSize.height - controller.view.bounds.maxY
        XCTAssertLessThanOrEqual(cutOff, 0.5, "\(when): cut off", line: line)
        XCTAssertGreaterThan(cutOff, -row, "\(when): room is left under it", line: line)
    }

    /// SIZE-15: the room changes by less than a row (the place to write grows
    /// by a line, a bar comes), so the rows stay as many as they were.
    func testTheLastRowStaysInSightWhenTheRoomChangesALittle() throws {
        let controller = terminal(lines: 200)
        try assertTheLastRowIsInSight(controller, "before anything changed")
        for less in stride(from: CGFloat(1), through: 40, by: 3) {
            lay(controller, CGSize(width: size.width, height: size.height - less))
            try assertTheLastRowIsInSight(controller, "\(less) points lower")
        }
        lay(controller, size)
        try assertTheLastRowIsInSight(controller, "as it was again")
    }

    /// SIZE-15: the session taken back from a Mac, whose grid was larger. The
    /// emulator has this phone's rows before the view has this phone's size.
    func testTheLastRowIsInSightOnceTheSessionIsTakenBack() throws {
        let controller = terminal(lines: 200)
        let own = try XCTUnwrap(controller.sizeThatFits)
        let mac = TermSize(cols: 120, rows: own.rows + 20)
        controller.hostResized(to: mac, driver: false)
        let grid = controller.gridPixelSize
        lay(controller, CGSize(width: grid.width + 0.5, height: grid.height + 0.5))
        try assertTheLastRowIsInSight(controller, "at the Mac's size")
        controller.hostResized(to: own, driver: true)
        lay(controller, size)
        try assertTheLastRowIsInSight(controller, "at its own again")
    }

    /// Whoever reads further up is not brought down by it.
    func testReadingFurtherUpIsLeftWhereItIs() {
        let controller = terminal(lines: 200)
        controller.view.scrollTo(row: 20)
        settle()
        XCTAssertTrue(controller.isScrolledUp)
        let place = controller.view.contentOffset.y
        lay(controller, CGSize(width: size.width, height: size.height - 5))
        XCTAssertTrue(controller.isScrolledUp)
        // A row less has the lines move by one.
        XCTAssertEqual(controller.view.contentOffset.y, place, accuracy: 20)
    }
}

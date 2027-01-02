import AgentTermProtocol
import AgentTermTerminal
import SwiftTerm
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

    /// PERF-25 (#376): a terminal no one shows any more leaves nothing
    /// behind. What the screen's own clock calls is held by that clock until
    /// the terminal is closed, so it is what tells.
    func testATerminalThatWasLeftIsClosed() throws {
        weak var clock: AnyObject?
        weak var view: UIView?
        try autoreleasepool {
            let controller = terminal(lines: 50)
            view = controller.view
            let driver = try XCTUnwrap(child("frameDriver", of: controller.view), "SwiftTerm has no frame driver under this name")
            clock = try XCTUnwrap(child("displayLinkTarget", of: driver), "its clock calls nothing under this name") as AnyObject
        }
        for _ in 0..<20 where clock != nil { settle() }
        XCTAssertNil(view, "the terminal itself is still held")
        XCTAssertNil(clock, "the clock of a terminal that is gone still runs")
    }

    /// A stored property, by its name, wherever in its class's ancestry.
    private func child(_ name: String, of object: Any) -> Any? {
        var mirror: Mirror? = Mirror(reflecting: object)
        while let level = mirror {
            if let found = level.children.first(where: { $0.label == name })?.value {
                let optional = Mirror(reflecting: found)
                return optional.displayStyle == .optional ? optional.children.first?.value : found
            }
            mirror = level.superclassMirror
        }
        return nil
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

    // MARK: FILE-5: what a finger is on

    /// Every line that can be seen, wherever it is scrolled to, half a line too.
    func testATouchIsOnTheLineUnderIt() throws {
        let controller = terminal(lines: 1)
        controller.feed(Data((2...400).map { "\r\nfile-\($0).md here" }.joined().utf8))
        // Out of a window the emulator says how long it is only when it is laid out.
        lay(controller, CGSize(width: size.width, height: size.height - 1))
        let view = controller.view
        let rows = try XCTUnwrap(controller.sizeThatFits).rows
        let height = controller.gridPixelSize.height / CGFloat(rows)
        for place in [view.contentSize.height - view.bounds.height, 0, height * 20, height * 50.5, height * 77.25] {
            view.contentOffset.y = place
            settle()
            for row in [1, rows / 2, rows - 2] {
                let index = Int(view.contentOffset.y / height) + row
                let point = CGPoint(x: 20, y: (CGFloat(index) + 0.5) * height)
                XCTAssertEqual(view.text(at: point), index == 0 ? nil : .file("file-\(index + 1).md"), "scrolled to \(place / height), row \(row)")
            }
        }
        // Right of the words there is nothing.
        XCTAssertNil(view.text(at: CGPoint(x: 300, y: height * 60.5)))
    }

    /// Lines the terminal no longer keeps do not move what is under a finger;
    /// wide characters do not either, and a program's own link is what it says.
    func testATouchAfterLinesWentAndOnLinks() throws {
        let controller = TerminalController(session: 1, fontSize: 13)
        controller.setLooks(cursor: .block, blinks: false, scrollback: 100)
        lay(controller, size)
        controller.feed(Data((1...1_000).map { "line \($0)\r\n" }.joined().utf8))
        controller.feed(Data("図図図 plan.md\r\n\u{1b}]8;;http://localhost:3000/a\u{1b}\\here\u{1b}]8;;\u{1b}\\ it is\r\nhttp://localhost:5173/".utf8))
        lay(controller, CGSize(width: size.width, height: size.height - 1))
        let rows = try XCTUnwrap(controller.sizeThatFits)
        let cell = CGSize(width: controller.gridPixelSize.width / CGFloat(rows.cols), height: controller.gridPixelSize.height / CGFloat(rows.rows))
        func touched(fromBottom row: Int, column: Int) -> TouchedText? {
            controller.view.text(at: CGPoint(x: (CGFloat(column) + 0.5) * cell.width, y: controller.view.contentSize.height - (CGFloat(row) + 0.5) * cell.height))
        }
        XCTAssertEqual(touched(fromBottom: 2, column: 9), .file("plan.md"))
        XCTAssertNil(touched(fromBottom: 2, column: 1))
        XCTAssertEqual(touched(fromBottom: 1, column: 2), .web(URL(string: "http://localhost:3000/a")!))
        XCTAssertNil(touched(fromBottom: 1, column: 8))
        XCTAssertEqual(touched(fromBottom: 0, column: 12), .web(URL(string: "http://localhost:5173/")!))
        XCTAssertNil(touched(fromBottom: 5, column: 3))
    }

    // MARK: SIZE-16: the terminal has the session's size, not one of its own

    /// A session with a full screen program that draws as Claude Code does:
    /// its last rows by their place, all of them only when its size changes.
    @MainActor
    private final class FullScreenSession {
        let controller = TerminalController(session: 1, fontSize: 13)
        let container = TerminalContainerView()
        private(set) var size = TermSize(cols: 80, rows: 24)
        /// What the phone reported, for the host to follow when the test says so.
        private(set) var reported: TermSize?

        init(room: CGSize) {
            controller.onResize = { [unowned self] in reported = $0 }
            controller.onClaim = { [unowned self] in reported = $0 }
            controller.beginReplay(size: size)
            write("\u{1b}[?1049h\u{1b}[?2004h")
            controller.endReplay()
            container.show(controller, foreignSize: nil)
            lay(room)
            follow()
        }

        func lay(_ room: CGSize) {
            container.frame = CGRect(origin: .zero, size: room)
            container.layoutIfNeeded()
        }

        /// The host gives the session the size the phone reported, and the program draws again.
        func follow() {
            settle()
            guard let reported, reported != size else { return }
            size = reported
            controller.hostResized(to: size, driver: true)
            container.layoutIfNeeded()
            write("\u{1b}[2J")
            let rule = String(repeating: "-", count: size.cols)
            for (row, text) in [(1, "first"), (size.rows - 4, rule), (size.rows - 3, "> prompt"), (size.rows - 2, rule)] { write(at: row, text) }
            writeLastRow("auto mode on")
            settle()
        }

        func writeLastRow(_ text: String) { write(at: size.rows, text) }
        func write(_ text: String) { controller.feed(Data(text.utf8)) }
        private func write(at row: Int, _ text: String) { write("\u{1b}[\(row);1H\(text)") }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.4)) }

        var rows: [String] {
            let data = controller.view.getBufferAsData(kind: .active, encoding: .utf8)
            return String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).prefix(size.rows)
                .map { $0.replacingOccurrences(of: "\0", with: " ").trimmingCharacters(in: .whitespaces) }
        }

        func assertWhole(lastRow: String, _ when: String, line: UInt = #line) {
            let rule = String(repeating: "-", count: size.cols)
            XCTAssertEqual(Array(rows.suffix(5)), [rule, "> prompt", rule, "", lastRow], when, line: line)
        }
    }

    /// A bar over the terminal ("Reconnecting…") that comes and goes: the
    /// session's size stays, so nothing draws the screen again. The rows the
    /// phone took off meanwhile were lost, and what the program wrote on its
    /// last row landed over the line under its prompt.
    func testABarThatComesAndGoesCostsNoRow() {
        let session = FullScreenSession(room: size)
        session.assertWhole(lastRow: "auto mode on", "as drawn")
        session.lay(CGSize(width: size.width, height: size.height - 38))
        session.writeLastRow("auto mode off")
        session.lay(size)
        session.settle()
        session.assertWhole(lastRow: "auto mode off", "the bar came and went")
        XCTAssertEqual(session.controller.sizeThatFits, session.size)
    }

    /// The room stays smaller: the phone says so, and its terminal takes the
    /// size once the session has it, with the modes the program set.
    func testTheTerminalTakesASizeOnceTheSessionHasIt() {
        let session = FullScreenSession(room: size)
        let before = session.size
        session.lay(CGSize(width: size.width, height: size.height - 200))
        session.writeLastRow("auto mode off")
        session.settle()
        session.assertWhole(lastRow: "auto mode off", "before the host followed")
        session.follow()
        XCTAssertLessThan(session.size.rows, before.rows)
        session.assertWhole(lastRow: "auto mode on", "after it did")
        XCTAssertTrue(session.controller.bracketedPasteMode, "a mode the program set was lost")
        XCTAssertEqual(session.controller.view.bounds.height, session.container.bounds.height, accuracy: 0.5)
        session.lay(size)
        session.follow()
        XCTAssertEqual(session.size, before)
        session.assertWhole(lastRow: "auto mode on", "at its first size again")
    }
}

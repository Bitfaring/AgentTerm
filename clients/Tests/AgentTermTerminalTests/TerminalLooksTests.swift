import XCTest

@testable import AgentTermTerminal

/// SHELL-5: how the terminals look, which each device keeps for itself.
@MainActor
final class TerminalLooksTests: XCTestCase {
    private static let keys = ["terminalFontSize", "terminalFontName", "terminalCursor", "cursorBlinks", "scrollbackLines"]

    /// Nothing set before the test, and what was there put back after it.
    override func setUp() async throws {
        let kept = UserDefaults.standard
        for key in Self.keys {
            let before = kept.object(forKey: key)
            kept.removeObject(forKey: key)
            addTeardownBlock { UserDefaults.standard.set(before, forKey: key) }
        }
        addTeardownBlock { TerminalStyle.fontName = nil }
    }

    func testTheSizeStaysWithinItsEnds() {
        let looks = TerminalLooks()
        XCTAssertEqual(looks.fontSize, TerminalLooks.defaultFontSize)
        looks.changeFontSize(by: 100)
        XCTAssertEqual(looks.fontSize, TerminalLooks.fontSizes.upperBound)
        looks.changeFontSize(by: -100)
        XCTAssertEqual(looks.fontSize, TerminalLooks.fontSizes.lowerBound)
        looks.changeFontSize(by: nil)
        XCTAssertEqual(looks.fontSize, TerminalLooks.defaultFontSize)
    }

    func testWhatIsPickedIsKept() throws {
        let font = try XCTUnwrap(TerminalLooks.monospacedFonts.first { $0.shown == "Menlo" }, "Menlo comes with the system")
        let looks = TerminalLooks()
        looks.setFont(font.name)
        looks.changeFontSize(by: 2)
        looks.set(cursor: .bar, blinks: false, scrollback: 5_000)
        let again = TerminalLooks()
        XCTAssertEqual(again.fontName, font.name)
        XCTAssertEqual(TerminalStyle.font(size: 13).fontName, font.name)
        XCTAssertEqual(again.fontSize, TerminalLooks.defaultFontSize + 2)
        XCTAssertEqual(again.cursor, .bar)
        XCTAssertFalse(again.cursorBlinks)
        XCTAssertEqual(again.scrollbackLines, 5_000)
    }
}

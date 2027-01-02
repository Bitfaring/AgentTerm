import XCTest

extension XCUIApplication {
    /// Opens a pairing link as one from elsewhere is opened, and says yes to
    /// the question the app asks before pairing from it (#279, PAIR-10).
    func openPairingLink(_ url: URL) {
        open(url)
        let pair = alerts.buttons["Pair"].firstMatch
        XCTAssertTrue(pair.waitForExistence(timeout: 10), "a pairing link was not asked about before pairing")
        pair.tap()
    }

    /// Settings, then one of its parts; back to the list with
    /// `leaveSettings`.
    func openSettings(_ part: String) {
        tab("Settings").tap()
        let row = buttons["settings-\(part)"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Settings does not list \(part)")
        row.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "Settings > \(part) did not open")
    }

    func leaveSettings() {
        navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(buttons["settings-notifications"].firstMatch.waitForExistence(timeout: 5), "the way back is not to the list of Settings")
    }

    /// Starts a session: with the button a list with nothing in it has,
    /// else from the New Session sheet, on `computer` and in the folder
    /// shown there as `folder` when they are given.
    /// - Parameter name: "Start Shell", "Start Claude Code".
    func startSession(_ name: String, on computer: String? = nil, in folder: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let new = buttons["new-session"].firstMatch
        XCTAssertTrue(new.waitForExistence(timeout: 15), "no button for a new session", file: file, line: line)
        if computer == nil, folder == nil, buttons[name].firstMatch.exists { return buttons[name].firstMatch.tap() }
        new.tap()
        let start = buttons["new-start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 10), "the New Session sheet did not open", file: file, line: line)
        if let computer { buttons.matching(identifier: "new-computer").matching(NSPredicate(format: "label == %@", computer)).firstMatch.tap() }
        if let folder { staticTexts.matching(identifier: "folder-name").matching(NSPredicate(format: "label == %@", folder)).firstMatch.tap() }
        let tile = buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'new-' AND label == %@", String(name.dropFirst("Start ".count)))).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 15), "the sheet has no tile for \(name)", file: file, line: line)
        tile.tap()
        XCTAssertEqual(start.label, name, file: file, line: line)
        start.tap()
        XCTAssertTrue(start.waitForNonExistence(timeout: 15), "the sheet stayed: nothing was started", file: file, line: line)
    }

    /// The row a computer's sessions are listed under.
    func computerRow(_ name: String) -> XCUIElement {
        descendants(matching: .any).matching(identifier: "computer-row").matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    /// Scrolls down to what is lower in a list: a row is not made until it
    /// is near the screen.
    func scrollDown(to element: XCUIElement, swipes: Int = 8) {
        for _ in 0..<swipes where !(element.exists && element.isHittable) { swipeUp() }
    }

    /// A tab of the app: in the tab bar at the bottom on the iPhone; on the
    /// iPad (#88), in the bar that floats at the top, whose items are
    /// buttons and no tab bar's.
    func tab(_ name: String) -> XCUIElement {
        if UIDevice.current.userInterfaceIdiom == .pad {
            return buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        }
        return tabBars.buttons[name]
    }
}

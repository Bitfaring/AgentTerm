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
        XCTAssertTrue(buttons["settings-general"].firstMatch.waitForExistence(timeout: 5), "the way back is not to the list of Settings")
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

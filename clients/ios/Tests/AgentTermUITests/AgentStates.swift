import XCTest

extension FlowTests {
    /// WORK-7: what a working agent is at, over its terminal and in the list,
    /// and why its turn ended early.
    func readWhatAnAgentIsAt(_ app: XCUIApplication, compose: XCUIElement) {
        app.startSession("Start Claude Code")
        XCTAssertTrue(compose.waitForExistence(timeout: 10), "the Claude Code session did not open")
        let title = app.descendants(matching: .any)["session-title"].firstMatch
        func says(_ words: String, timeout: TimeInterval = 10) {
            let said = expectation(for: NSPredicate(format: "label CONTAINS %@", words), evaluatedWith: title)
            XCTAssertEqual(XCTWaiter().wait(for: [said], timeout: timeout), .completed, "the title says \(title.label), not \(words)")
        }
        func goOn() {
            compose.tap()
            compose.typeText("go on")
            app.buttons["Send"].tap()
        }
        /// The list, with that on the agent's row, and back.
        func listSays(_ words: String, picture: String) {
            app.navigationBars.buttons.firstMatch.tap()
            let row = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'state-' AND label == %@", words)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "no row says \(words)")
            capture(picture)
            row.tap()
            XCTAssertTrue(compose.waitForExistence(timeout: 10))
        }
        says("Running a command")
        capture("51-at-work")
        listSays("running a command · 2 subagents", picture: "52-at-work-in-the-list")
        compose.tap()
        // With the keyboard up what is left is said too, whole.
        says("Week 62% left")
        capture("53-at-work-with-the-keyboard")
        goOn()
        says("Compacting")
        capture("54-compacting")
        goOn()
        // Beside what is left there is room for one word on a narrow iPhone.
        says("Stopped")
        says("Week 62% left")
        app.buttons["hide-keyboard"].tap()
        says("Stopped: limit reached")
        listSays("stopped: limit reached", picture: "55-stopped-in-the-list")
    }
}

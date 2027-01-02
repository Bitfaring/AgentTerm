import XCTest

extension FlowTests {
    /// What the stand-in shows (scripts/test/demo-agent.py), each on four rows.
    private enum Shown: Int { case markdown, picture, missing, web }

    /// IOS-39 to IOS-41: files read and a page opened by touching them in a
    /// terminal, and pictures sent.
    func filesAndPages(_ app: XCUIApplication, compose: XCUIElement, webPort: String) {
        app.startSession("Start Claude Code")
        XCTAssertTrue(compose.waitForExistence(timeout: 10), "the Claude Code session did not open")
        sleep(2)
        capture("60-paths")
        readFiles(app)
        openPages(app, webPort: webPort)
        sendPictures(app, compose: compose)
        keepPicturesFromAShell(app, compose: compose)
    }

    private func touch(_ shown: Shown, in app: XCUIApplication) {
        let terminal = app.descendants(matching: .any)["terminal"].firstMatch
        let rowsHeight = 60.0
        terminal.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 60, dy: rowsHeight * (Double(shown.rawValue) + 0.5))).tap()
    }

    private func says(_ element: XCUIElement, _ words: String, timeout: TimeInterval = 10, line: UInt = #line) {
        let said = expectation(for: NSPredicate(format: "label CONTAINS %@", words), evaluatedWith: element)
        XCTAssertEqual(XCTWaiter().wait(for: [said], timeout: timeout), .completed, "it does not say \(words)", line: line)
    }

    /// IOS-40.
    private func readFiles(_ app: XCUIApplication) {
        touch(.markdown, in: app)
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.staticTexts["Parser plan"].waitForExistence(timeout: 15), "the file did not open")
        says(app.descendants(matching: .any)["file-title"].firstMatch, "plan.md")
        XCTAssertTrue(page.images["The chart"].waitForExistence(timeout: 10), "the picture beside the file is not in its page")
        capture("61-markdown")
        page.links["the other file"].tap()
        XCTAssertTrue(app.webViews.staticTexts["The other file"].waitForExistence(timeout: 10), "the link to another file did not open it")
        capture("62-followed")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(page.staticTexts["Parser plan"].waitForExistence(timeout: 10), "the way back is not to the file")
        app.buttons["file-done"].tap()

        touch(.picture, in: app)
        says(app.descendants(matching: .any)["file-title"].firstMatch, "chart.png")
        XCTAssertTrue(app.webViews.images.firstMatch.waitForExistence(timeout: 10), "the picture did not open")
        sleep(1)
        capture("63-picture")
        app.buttons["file-done"].tap()

        touch(.missing, in: app)
        XCTAssertTrue(app.staticTexts["file-problem"].waitForExistence(timeout: 10), "a file that is not there is not said")
        capture("64-missing")
        app.buttons["file-done"].tap()
    }

    /// IOS-41.
    private func openPages(_ app: XCUIApplication, webPort: String) {
        touch(.web, in: app)
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.staticTexts["Socket open"].waitForExistence(timeout: 20), "the page, or its WebSocket, did not open")
        let title = app.descendants(matching: .any)["page-title"].firstMatch
        says(title, "Demo shop")
        says(title, "localhost:\(webPort)")
        // The simulator shares the Mac's ports: another one is the phone's own.
        XCTAssertFalse(page.staticTexts["Asked at \(webPort)"].exists, "the page was asked of the Mac, not through the connection")
        capture("65-web-page")
        page.links["Second page"].tap()
        XCTAssertTrue(page.staticTexts["The second page"].waitForExistence(timeout: 10))
        app.buttons["page-back"].tap()
        XCTAssertTrue(page.buttons["Save"].waitForExistence(timeout: 10))
        page.buttons["Save"].tap()
        XCTAssertTrue(app.alerts.staticTexts["Saved"].waitForExistence(timeout: 10), "the page's alert is not shown")
        app.alerts.buttons["OK"].tap()
        // iOS takes the port away behind another app.
        XCUIDevice.shared.press(.home)
        sleep(3)
        app.activate()
        app.buttons["page-reload"].tap()
        XCTAssertTrue(page.staticTexts["Socket open"].waitForExistence(timeout: 20), "the page does not go on after the app was away")
        let isPro = !app.staticTexts["page-tries"].exists
        app.buttons["page-done"].tap()
        guard !isPro else { return XCTFail("no free pages are counted") }
        // The rest of the five, and then Pro is offered.
        for left in [3, 2, 1, 0] {
            touch(.web, in: app)
            let words = left == 0 ? "That was your last free page." : "\(left) free page\(left == 1 ? "" : "s") left."
            XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 20), "not said: \(words)")
            if left == 3 { capture("66-tries") }
            app.buttons["page-done"].tap()
            XCTAssertTrue(app.buttons["page-done"].waitForNonExistence(timeout: 10))
        }
        touch(.web, in: app)
        XCTAssertTrue(app.staticTexts["Your computer's web pages"].waitForExistence(timeout: 10), "Pro is not offered after the last free page")
        XCTAssertFalse(app.buttons["page-done"].exists)
        capture("67-pro")
        app.buttons["pro-close"].firstMatch.tap()
    }

    private func pick(_ count: Int, in app: XCUIApplication, pictures: Bool = false) {
        app.buttons["compose-add"].tap()
        let library = app.buttons["Photo Library"]
        XCTAssertTrue(library.waitForExistence(timeout: 5), "the + has no Photo Library")
        if pictures { capture("68-add-menu") }
        library.tap()
        let photos = app.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info' AND label BEGINSWITH 'Photo'"))
        XCTAssertTrue(photos.element(boundBy: count - 1).waitForExistence(timeout: 20), "the photos did not open")
        for index in 0..<count { photos.element(boundBy: index).tap() }
        if pictures { capture("69-photos") }
        app.buttons["Add"].firstMatch.tap()
    }

    /// IOS-39b: an agent typed in a shell ends with a picture waiting: what
    /// was written does not go to the shell.
    private func keepPicturesFromAShell(_ app: XCUIApplication, compose: XCUIElement) {
        app.buttons["hide-keyboard"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        app.startSession("Start Shell")
        XCTAssertTrue(compose.waitForExistence(timeout: 10))
        app.buttons["compose-add"].tap()
        XCTAssertTrue(app.buttons["Paste"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Photo Library"].exists, "a shell is offered pictures")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        compose.tap()
        // Known by its name alone, until it ends.
        compose.typeText("(exec -a claude sleep 600)")
        app.buttons["Send"].tap()
        XCTAssertTrue(app.staticTexts["session-title"].firstMatch.waitForExistence(timeout: 10))
        sleep(4)
        pick(1, in: app)
        XCTAssertTrue(app.images["compose-picture-0"].waitForExistence(timeout: 20), "an agent typed in a shell takes no picture")
        app.buttons["key-Control C"].tap()
        sleep(4)
        compose.tap()
        compose.typeText("touch ran-by-the-shell")
        app.buttons["Send"].tap()
        XCTAssertTrue(app.staticTexts["pictures-problem"].waitForExistence(timeout: 20), "it is not said that no agent is there")
        XCTAssertTrue(app.images["compose-picture-0"].exists)
        XCTAssertEqual(compose.value as? String, "touch ran-by-the-shell")
        capture("73-no-agent")
    }

    /// IOS-39: three picked, one taken out, two sent with a message.
    private func sendPictures(_ app: XCUIApplication, compose: XCUIElement) {
        pick(3, in: app, pictures: true)
        let third = app.images["compose-picture-2"]
        XCTAssertTrue(third.waitForExistence(timeout: 20), "the pictures are not over the field")
        capture("70-pictures")
        app.buttons["compose-picture-remove-2"].tap()
        XCTAssertTrue(third.waitForNonExistence(timeout: 5), "the picture is still there")
        // Another field is on screen with the phone on its side.
        XCUIDevice.shared.orientation = .landscapeLeft
        // An iPad keeps the bar over the terminal.
        let losesItsBar = UIDevice.current.userInterfaceIdiom == .phone
        if losesItsBar { XCTAssertTrue(app.buttons["terminal-back"].waitForExistence(timeout: 10)) }
        XCTAssertTrue(app.images["compose-picture-1"].waitForExistence(timeout: 5), "the pictures went as the phone was turned")
        capture("70b-on-its-side")
        XCUIDevice.shared.orientation = .portrait
        if losesItsBar { XCTAssertTrue(app.buttons["terminal-back"].waitForNonExistence(timeout: 10)) }
        compose.tap()
        compose.typeText("What is in this picture?")
        capture("71-with-words")
        app.buttons["Send"].tap()
        XCTAssertTrue(app.images["compose-picture-0"].waitForNonExistence(timeout: 30), "the pictures were not sent")
        XCTAssertFalse(app.staticTexts["compose-held"].exists)
        sleep(2)
        capture("72-sent")
    }
}

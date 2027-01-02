import XCTest

/// The iPhone app's half of the test that runs it together with the Mac
/// app on one host. `scripts/test/test-both.sh` starts the host and both apps:
/// the Mac app has already done its part when this runs, and looks at what
/// this did afterwards.
final class CrossTests: XCTestCase {
    private let environment = ProcessInfo.processInfo.environment

    private func capture(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = environment["AGENTTERM_SHOT_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent("phone-\(name).png"))
        }
    }

    func testWithTheMacApp() throws {
        // Only with the Mac app running beside it: on its own, as part of
        // the iPhone app's test, there is nothing of the Mac's to find.
        try XCTSkipUnless(environment["AGENTTERM_WITH_MAC"] != nil, "run this test through scripts/test/test-both.sh")
        let link = try XCTUnwrap(environment["AGENTTERM_PAIR_URL"])
        let app = XCUIApplication()
        app.launchEnvironment["AGENTTERM_PRO"] = "1"
        app.launch()
        passNotificationAsk(app)
        let enterLink = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Enter a pairing link'")).firstMatch
        XCTAssertTrue(enterLink.waitForExistence(timeout: 10))
        app.openPairingLink(try XCTUnwrap(URL(string: link)))
        allowNotifications()

        // SES-6, NAME-3: the session the Mac app started is listed, under the same name.
        let macSession = app.staticTexts["zsh"].firstMatch
        XCTAssertTrue(macSession.waitForExistence(timeout: 20), "the session started on the Mac is not listed")
        capture("1-sessions")

        // A session of the phone's own, for the Mac to list.
        app.startSession(environment["AGENTTERM_LAUNCH"] ?? "Start Shell")
        let compose = app.descendants(matching: .any)["compose"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 15))
        let phones = try size(saidIn: "phone", app: app, compose: compose)
        app.navigationBars.buttons.firstMatch.tap()

        // SES-6: the Mac's session opens here and takes what is typed.
        // First in the list: the phone's own has the same name.
        XCTAssertTrue(macSession.waitForExistence(timeout: 10))
        macSession.tap()
        XCTAssertTrue(compose.waitForExistence(timeout: 15))
        compose.tap()
        compose.typeText("echo typed-on-the-phone")
        app.buttons["Send"].tap()
        sleep(2)
        capture("5-in-the-macs-session")
        app.navigationBars.buttons.firstMatch.tap()

        try wideShell(app, compose: compose, phones: phones)
    }

    /// The columns of the shell on screen, as it says them itself: written
    /// down, since neither the list nor the terminal says them.
    private func size(saidIn name: String, app: XCUIApplication, compose: XCUIElement) throws -> Int {
        let file = try XCTUnwrap(environment["AGENTTERM_CROSS_SIZES"]) + "/" + name
        // The terminal takes the phone's size a moment after it opens.
        sleep(2)
        compose.tap()
        compose.typeText("stty size > '\(file)'")
        app.buttons["Send"].tap()
        let isSaid = NSPredicate { _, _ in (try? String(contentsOfFile: file, encoding: .utf8))?.isEmpty == false }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: isSaid, object: nil)], timeout: 10), .completed, "the shell did not say its size")
        return try columns(in: name)
    }

    private func columns(in name: String) throws -> Int {
        let said = try String(contentsOfFile: try XCTUnwrap(environment["AGENTTERM_CROSS_SIZES"]) + "/" + name, encoding: .utf8)
        return try XCTUnwrap(said.split(whereSeparator: \.isWhitespace).last.flatMap { Int($0) }, said)
    }

    /// The Mac's wide shell, a session like any other, opened here at the
    /// phone's size.
    private func wideShell(_ app: XCUIApplication, compose: XCUIElement, phones: Int) throws {
        // #108: the shell, opened here, takes the phone's size, not
        // the Mac's part's, so that none of its characters are cut
        // off.
        let shellRow = app.buttons.matching(NSPredicate(format: "label CONTAINS 'wide-shell'")).firstMatch
        XCTAssertTrue(shellRow.waitForExistence(timeout: 10), "the shell has no row")
        shellRow.tap()
        XCTAssertTrue(app.descendants(matching: .any)["terminal"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.segmentedControls["agent-parts"].exists, "the screen still holds an agent and its shells")
        sleep(1)
        capture("6a-wide-shell")
        // The phone's width is that of the shell it opened, whatever text
        // size the app has: not a number of columns, which held only at the
        // size an earlier run of test-ios.sh left behind (#208).
        let wide = try size(saidIn: "wide", app: app, compose: compose)
        let macs = try columns(in: "mac")
        XCTAssertTrue(wide < macs && wide == phones, "the shell is \(wide) wide after the phone showed it, the Mac's \(macs), the phone's own \(phones)")
    }
}

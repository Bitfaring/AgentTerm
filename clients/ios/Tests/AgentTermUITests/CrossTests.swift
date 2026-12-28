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

        // AWAKE-2: switched on on the Mac, it is on here; an option switched on here is for the Mac to show.
        app.openSettings("general")
        XCTAssertTrue(app.switches["start-at-login"].waitForExistence(timeout: 10))
        let keepAwake = app.switches["keep-awake"]
        app.scrollDown(to: keepAwake)
        XCTAssertTrue(keepAwake.exists)
        XCTAssertEqual(keepAwake.value as? String, "1", "Keep Mac Awake was switched on on the Mac and is off here")
        let display = app.switches["Keep the display on too"]
        app.scrollDown(to: display)
        XCTAssertTrue(display.exists)
        (display.switches.firstMatch.exists ? display.switches.firstMatch : display).tap()
        capture("2-settings")
        app.tab("Sessions").tap()

        // A session of the phone's own, for the Mac to list.
        let start = app.buttons[environment["AGENTTERM_LAUNCH"] ?? "Start Shell"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        let compose = app.descendants(matching: .any)["compose"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 15))
        app.navigationBars.buttons.firstMatch.tap()

        // SES-6: the Mac's session opens here and takes what is typed.
        XCTAssertTrue(macSession.waitForExistence(timeout: 10))
        macSession.tap()
        XCTAssertTrue(compose.waitForExistence(timeout: 15))
        compose.tap()
        compose.typeText("echo typed-on-the-phone")
        app.buttons["Send"].tap()
        sleep(2)
        capture("5-in-the-macs-session")
        app.navigationBars.buttons.firstMatch.tap()

        try wideShell(app)
    }

    /// The Mac's wide shell, a session like any other, opened here at the
    /// phone's size.
    private func wideShell(_ app: XCUIApplication) throws {
        // #108: the shell, opened here, takes the phone's size, not
        // the Mac's part's, so that none of its characters are cut
        // off. Its row says its size.
        func size(_ row: XCUIElement) -> (cols: Int, rows: Int)? {
            guard let range = row.label.range(of: #"\d+×\d+"#, options: .regularExpression) else { return nil }
            let parts = row.label[range].split(separator: "×").compactMap { Int($0) }
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
        let shellRow = app.buttons.matching(NSPredicate(format: "label CONTAINS 'wide-shell'")).firstMatch
        XCTAssertTrue(shellRow.waitForExistence(timeout: 10), "the shell has no row")
        let macs = try XCTUnwrap(size(shellRow), shellRow.label)
        shellRow.tap()
        XCTAssertTrue(app.descendants(matching: .any)["terminal"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.segmentedControls["agent-parts"].exists, "the screen still holds an agent and its shells")
        sleep(3)
        capture("6a-wide-shell")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(shellRow.waitForExistence(timeout: 10))
        sleep(2)
        let phones = try XCTUnwrap(size(shellRow), shellRow.label)
        // The phone's width is that of the shells it opened, whatever text
        // size the app has: not a number of columns, which held only at the
        // size an earlier run of test-ios.sh left behind (#208).
        let shells = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'zsh'")).allElementsBoundByIndex
        let phoneWidths = Set(shells.compactMap { size($0)?.cols })
        XCTAssertFalse(phoneWidths.isEmpty, "no shell the phone opened is listed with its size")
        XCTAssertTrue(
            phones.cols < macs.cols && phoneWidths.contains(phones.cols),
            "the shell is \(phones.cols) × \(phones.rows) after the phone showed it, the Mac's \(macs.cols) × \(macs.rows), the phone's shells \(phoneWidths.sorted()) wide")
    }
}

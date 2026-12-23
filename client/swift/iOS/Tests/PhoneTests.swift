import XCTest

/// The app as a user has it, with a real host: scripts/test-ios.sh starts both. The tests go on from
/// one another, in the order of their names: a code pairs once.
@MainActor
final class PhoneTests: XCTestCase {
    private static let patience: TimeInterval = 20
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipIf(link == nil, "scripts/test-ios.sh starts what this needs")
    }

    private var link: String? { ProcessInfo.processInfo.environment["PAIRING_LINK"] }
    private var terminal: XCUIElement { app.descendants(matching: .any)["session"].firstMatch }

    private func seen(_ element: XCUIElement, _ line: UInt = #line) {
        XCTAssert(element.waitForExistence(timeout: Self.patience), "\(element) is not there", line: line)
    }

    private func tap(_ element: XCUIElement, _ line: UInt = #line) {
        seen(element, line)
        element.tap()
    }

    /// In the list: its name, what it does and its folder.
    private func session(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH '/project'", title + ", ")).firstMatch
    }

    /// On the terminal's screen.
    private func written(_ text: String, _ line: UInt = #line) {
        let has = NSPredicate { [terminal] _, _ in (terminal.value as? String)?.contains(text) == true }
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: has, object: nil)], timeout: Self.patience)
        XCTAssert(result == .completed, "“\(text)” is not in: \(terminal.value ?? "")", line: line)
    }

    private func picture(_ name: String) {
        guard let shots = ProcessInfo.processInfo.environment["SHOTS"], !shots.isEmpty else { return }
        let file = URL(fileURLWithPath: shots).appendingPathComponent("\(name).png")
        XCTAssertNoThrow(try XCUIScreen.main.screenshot().pngRepresentation.write(to: file))
    }

    func test1ALinkPairsOnceTheUserAgrees() throws {
        app.launch()
        seen(app.staticTexts["Pair a computer"].firstMatch)
        picture("1-computers")
        app.open(try XCTUnwrap(URL(string: XCTUnwrap(link))))
        let question = app.alerts.firstMatch
        seen(question)
        picture("2-pair")
        // Nothing is done before that.
        XCTAssertFalse(app.staticTexts["Sessions"].exists)
        question.buttons["Pair"].tap()
        // A simulator that is new takes a minute to say whether it was asked before.
        XCTAssert(app.buttons["Not now"].waitForExistence(timeout: 120))
        app.buttons["Not now"].tap()
        seen(app.staticTexts["Connected"])
        picture("3-computer")
    }

    func test2AFolderIsChosenAndATerminalTypedIn() {
        app.launch()
        // The last computer is connected to by itself.
        tap(app.buttons["Terminal"])
        tap(app.buttons["project"])
        seen(app.buttons["src"])
        picture("4-folders")
        tap(app.buttons["Open this folder"])
        seen(terminal)
        terminal.tap()
        seen(app.keyboards.firstMatch)
        app.typeText("echo $((40 + 2)) việt; pwd\n")
        written("42 việt")
        written("/project")
        picture("5-terminal")
        // Control counts for one key.
        app.typeText("sleep 100\n")
        app.buttons["ctrl"].tap()
        app.typeText("c")
        app.typeText("echo still $((1 + 1))here\n")
        written("still 2here")
        tap(app.buttons["Hide keyboard"].firstMatch)
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: Self.patience))
    }

    func test2BVietnameseIsTypedWithTelex() {
        app.launch()
        tap(session("zsh"))
        seen(terminal)
        terminal.tap()
        seen(app.keyboards.firstMatch)
        app.typeText("clear\n")
        app.typeText("echo ")
        let next = app.buttons["Next keyboard"]
        tap(next)
        // iOS explains itself the first time.
        if app.buttons["Continue"].waitForExistence(timeout: 2) { app.buttons["Continue"].tap() }
        for letter in "vieejt" { app.keys[String(letter)].tap() }
        app.keys["space"].tap()
        for letter in "nam" { app.keys[String(letter)].tap() }
        picture("5b-telex")
        app.keyboards.buttons["Return"].tap()
        tap(next)
        // As it was typed, and as it was heard.
        written("echo việt nam\nviệt nam")
    }

    func test3TheTerminalIsScrolledAndSelected() {
        app.launch()
        tap(session("zsh"))
        seen(terminal)
        terminal.tap()
        seen(app.keyboards.firstMatch)
        app.typeText("clear; seq 500\n")
        written("500")
        tap(app.buttons["Hide keyboard"].firstMatch)
        terminal.swipeDown(velocity: .fast)
        let isBack = NSPredicate { [terminal] _, _ in (terminal.value as? String)?.contains("500") == false }
        wait(for: [XCTNSPredicateExpectation(predicate: isBack, object: nil)], timeout: Self.patience)
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.5)).press(forDuration: 1)
        seen(app.menuItems["Copy"].firstMatch.exists ? app.menuItems["Copy"].firstMatch : app.buttons["Copy"].firstMatch)
        picture("6-selected")
        terminal.tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        seen(terminal)
        terminal.tap()
        seen(app.keyboards.firstMatch)
        picture("7-on-its-side")
        XCUIDevice.shared.orientation = .portrait
    }

    func test4AnAgentIsAnsweredFromTheList() {
        app.launch()
        tap(app.buttons["Claude Code"])
        seen(terminal)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let allow = app.buttons["Allow"]
        seen(allow)
        seen(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'rm -r build'")).firstMatch)
        picture("8-question")
        allow.tap()
        tap(session("Claude Code"))
        written("heard: allow")
        picture("9-agent")
    }

    func test5ViewsArePages() {
        app.launch()
        seen(app.staticTexts["Connected"])
        // Those of the session on screen.
        tap(session("zsh"))
        seen(terminal)
        tap(app.buttons["More"])
        tap(app.buttons["Files"])
        seen(app.navigationBars["Files"])
        tap(app.buttons["notes.txt"])
        seen(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'the first line'")).firstMatch)
        picture("10-a-file")
        // The file, the files, the terminal.
        for _ in 0..<3 { app.navigationBars.buttons.element(boundBy: 0).tap() }
        seen(app.staticTexts["Connected"])
        tap(app.buttons["Settings"])
        seen(app.staticTexts["Size"])
        picture("11-options")
        tap(app.buttons["Done"])
        // Back once more leaves the computer.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        seen(app.staticTexts["Pair a computer"].firstMatch)
        picture("12-paired")
    }

    /// By a notification, with the app out of sight.
    func test6AnAgentIsAnsweredFromTheHomeScreen() {
        app.launch()
        tap(app.buttons["Settings"])
        let notices = app.switches["Notifications"].switches.firstMatch
        tap(notices)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        tap(springboard.buttons["Allow"])
        picture("13-settings")
        tap(app.buttons["Done"])
        tap(app.buttons["Claude Code"])
        seen(terminal)
        // It has asked by then; on screen it is asked there.
        sleep(3)
        XCUIDevice.shared.press(.home)
        let notification = springboard.descendants(matching: .any)["NotificationShortLookView"].firstMatch
        seen(notification)
        picture("14-notification")
        if UIDevice.current.userInterfaceIdiom == .pad {
            let middle = notification.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            middle.press(forDuration: 0.1, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 300)))
        } else {
            notification.press(forDuration: 1.5)
        }
        tap(springboard.buttons["Allow"])
        app.activate()
        written("heard: allow")
    }
}

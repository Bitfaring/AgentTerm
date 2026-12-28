import XCTest

/// The watch's app (WATCH-4), against the iPhone's in the simulator it is
/// paired with, which `WATCH=only scripts/test/test-ios.sh` paired with a
/// throwaway host. The script takes one thing away before each test.
final class WatchTests: XCTestCase {
    private let environment = ProcessInfo.processInfo.environment

    override func setUpWithError() throws {
        try XCTSkipIf(environment["AGENTTERM_WATCH_PORT"] == nil, "run by WATCH=only scripts/test/test-ios.sh")
        continueAfterFailure = false
    }

    private func launched() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["AGENTTERM_WATCH_PORT"] = environment["AGENTTERM_WATCH_PORT"]
        app.launch()
        return app
    }

    /// The agent that asks is there, takes a choice, then is done and takes
    /// an instruction.
    func testAnswer() {
        let app = launched()
        let agent = row(app, "asks a question")
        XCTAssertTrue(agent.waitForExistence(timeout: 30), "the agent that asks is not on the watch: \(app.debugDescription)")
        capture("watch-1-agents")

        agent.tap()
        XCTAssertTrue(app.staticTexts["Which parser should the tests cover first?"].waitForExistence(timeout: 10), "the question is not shown: \(app.debugDescription)")
        capture("watch-2-question")
        let choice = app.buttons["The JSON parser"]
        reach(choice, in: app)
        capture("watch-3-choices")
        choice.tap()

        // Taken: back at the list. Come back to, it says the agent is done.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "As of")).firstMatch.waitForExistence(timeout: 30), "the list did not come back: \(app.debugDescription)")
        sleep(2)
        XCUIDevice.shared.press(.home)
        app.activate()
        let done = row(app, "done")
        XCTAssertTrue(done.waitForExistence(timeout: 30), "the agent is not done after its answer: \(app.debugDescription)")
        capture("watch-4-answered")
        done.tap()
        XCTAssertTrue(app.buttons["Next Instruction"].waitForExistence(timeout: 10), "an agent that is done takes no instruction: \(app.debugDescription)")
        capture("watch-5-done")
    }

    /// It is said that the Mac is out of reach; what was known stays.
    func testMacGone() {
        let app = launched()
        said("Mac could not be reached", in: app)
        XCTAssertTrue(row(app, "done").exists, "the agents it knew are gone")
        capture("watch-6-mac-gone")
    }

    /// Without Pro it is said, and the agents go.
    func testNoPro() {
        let app = launched()
        said("Pro", in: app)
        XCTAssertFalse(row(app, "done").exists, "the agents are shown without Pro")
        capture("watch-7-no-pro")
    }

    /// The iPhone does not answer: it is said, rather than waited for.
    func testPhoneGone() {
        let app = launched()
        said("iPhone could not be reached", in: app)
        capture("watch-8-phone-gone")
    }

    /// The App Store's pictures (`ONLY=duo scripts/test/screenshots.sh`): the demo
    /// project's agents, and the one that asks for permission.
    func testThePictures() throws {
        try XCTSkipIf(environment["AGENTTERM_SCREENSHOTS"] == nil, "run by scripts/test/screenshots.sh")
        let app = launched()
        let codex = row(app, "needs permission")
        XCTAssertTrue(codex.waitForExistence(timeout: 30), "the demo's agents are not on the watch: \(app.debugDescription)")
        sleep(1)
        capture("01-agents")
        codex.tap()
        XCTAssertTrue(app.buttons["Allow"].waitForExistence(timeout: 10), "no permission to give: \(app.debugDescription)")
        sleep(1)
        capture("02-permission")
        app.navigationBars.buttons.firstMatch.tap()
        let done = row(app, "is done")
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        reach(done, in: app)
        done.tap()
        XCTAssertTrue(app.buttons["Next Instruction"].waitForExistence(timeout: 10))
        sleep(1)
        capture("03-done")
    }

    private func said(_ words: String, in app: XCUIApplication) {
        let problem = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        XCTAssertTrue(problem.waitForExistence(timeout: 60), "it does not say \"\(words)\": \(app.debugDescription)")
    }

    private func row(_ app: XCUIApplication, _ words: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    private func reach(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.isHittable, "\(element) cannot be reached: \(app.debugDescription)")
    }

    private func capture(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let directory = environment["AGENTTERM_SHOT_DIR"] else { return }
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
}

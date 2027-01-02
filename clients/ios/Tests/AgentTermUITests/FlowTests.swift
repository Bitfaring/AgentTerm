import StoreKitTest
import Vision
import XCTest

/// Walks through the app against a real host: pair, start a session, type in
/// it, go back. Run it with scripts/test/test-ios.sh, which starts the host and
/// passes its pairing link in.
final class FlowTests: XCTestCase {
    let environment = ProcessInfo.processInfo.environment

    override func setUp() {
        super.setUp()
        IdleWaits.begin()
    }

    /// Saves a screenshot next to the test results when a folder was given.
    func capture(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = environment["AGENTTERM_SHOT_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
    }

    /// The main screens with the phone on its side, from a session's terminal.
    /// PERF-6: how smoothly a terminal of 5,000 lines scrolls, as the time
    /// frames were late while it coasted after a fast swipe.
    /// Opens an element's menu with a long press and picks an entry of it,
    /// without the minute the test would wait before and after each of the
    /// two while the menu is open (#65, `IdleWaits`). The entry is waited
    /// for by itself; what picking it is for is the caller's to check.
    /// - Parameter open: Looked at while the menu is open, before the pick.
    /// - Parameter hold: How long the finger stays on the entry; a tap without it.
    func pick(
        _ entry: String, fromMenuOf element: XCUIElement, in app: XCUIApplication, hold: TimeInterval? = nil, open: () -> Void = {}, file: StaticString = #filePath,
        line: UInt = #line
    ) {
        IdleWaits.skipped {
            element.press(forDuration: 1.2)
            let item = app.buttons[entry].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 10), "the menu has no “\(entry)”", file: file, line: line)
            open()
            if let hold { item.press(forDuration: hold) } else { item.tap() }
        }
    }

    /// IOS-18 (#280): with the Mac gone, Send keeps the message and says
    /// why, and a key of the key bar is dropped and said once, not kept to
    /// be sent later. Before the fix the field emptied, and the keys went
    /// nowhere without a word.
    private func typeWhileTheMacGoes(_ app: XCUIApplication, compose: XCUIElement, mark: String) {
        compose.tap()
        // The script stops the host once this file is there.
        compose.typeText("touch '\(mark)'")
        app.buttons["Send"].tap()
        let lost = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Reconnecting")).firstMatch
        XCTAssertTrue(lost.waitForExistence(timeout: 20), "the phone does not say the Mac went")
        compose.tap()
        compose.typeText("echo kept")
        app.buttons["Send"].tap()
        let held = app.staticTexts["compose-held"]
        XCTAssertTrue(held.waitForExistence(timeout: 5), "Send with the Mac gone said nothing")
        XCTAssertTrue(held.label.contains("is not connected"), held.label)
        XCTAssertEqual(compose.value as? String, "echo kept", "Send with the Mac gone threw the message away")
        capture("send-not-connected")
        if app.buttons["hide-keyboard"].firstMatch.exists { app.buttons["hide-keyboard"].firstMatch.tap() }
        app.buttons["key-Escape"].tap()
        let dropped = app.alerts.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "keys typed in its terminals are dropped")).firstMatch
        XCTAssertTrue(dropped.waitForExistence(timeout: 5), "a key typed with the Mac gone was dropped without a word")
        capture("keys-not-connected")
        app.alerts.buttons["OK"].tap()
        // Said once, not for every key.
        app.buttons["key-Tab"].tap()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2), "the dropped keys were said again")
        XCTAssertEqual(compose.value as? String, "echo kept")
    }

    private func measureScrolling(_ app: XCUIApplication, compose: XCUIElement) {
        compose.tap()
        compose.typeText("seq 1 5000")
        app.buttons["Send"].tap()
        if app.buttons["hide-keyboard"].firstMatch.waitForExistence(timeout: 3) { app.buttons["hide-keyboard"].firstMatch.tap() }
        sleep(4)
        let terminal = app.descendants(matching: .any)["terminal"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        let options = XCTMeasureOptions()
        options.invocationOptions = [.manuallyStop]
        options.iterationCount = 5
        // On a simulator only the length of the coast comes from the scroll
        // metric; the processor time the app spends drawing it says how
        // costly each frame is, which is what drawing on the GPU changes.
        measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric, XCTCPUMetric(application: app)], options: options) {
            terminal.swipeDown(velocity: .fast)
            stopMeasuring()
            terminal.swipeUp(velocity: .fast)
            terminal.swipeUp(velocity: .fast)
        }
    }

    /// HIST-6: a long session opened again comes with the screen and 500
    /// lines above it; scrolled to their top, a strip says earlier lines
    /// load, and they come, a page at a time.
    /// PERF-13 (#83): how often a touch on an entry of a listed folder's
    /// menu is lost. "Move Down" is chosen again and again, as the main
    /// test chooses it once, and each time the order is looked at. Printed
    /// as `MEASURE`, with a picture of each loss; nothing fails on it.
    private func measureMenuTouches(_ app: XCUIApplication) {
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["new-session"].tap()
        addHomeToTheFolders(app)
        countMenuTouches(app)
    }

    /// In the New Session sheet: a second listed folder, so the first can
    /// move down.
    private func addHomeToTheFolders(_ app: XCUIApplication) {
        app.buttons["another-folder"].tap()
        let add = app.buttons["Add to Folders"]
        XCTAssertTrue(add.waitForExistence(timeout: 10), "the folder being looked at cannot be added to the list")
        // It opens where it was left.
        app.buttons["Home folder"].tap()
        XCTAssertTrue(app.buttons["Use Home"].waitForExistence(timeout: 10), "no way to the home folder")
        add.tap()
        XCTAssertTrue(app.buttons["In Your Folders"].waitForExistence(timeout: 10), "the folder was not added to the list")
        app.buttons["folder-use"].tap()
        XCTAssertTrue(app.buttons["new-start"].waitForExistence(timeout: 10), "picking a folder did not return to the sheet")
    }

    /// Chooses "Move Down" in the first listed folder's menu, again and
    /// again, and says each time whether the folder moved.
    private func countMenuTouches(_ app: XCUIApplication) {
        let names = app.staticTexts.matching(identifier: "folder-name")
        func order() -> [String] { (0..<names.count).map { names.element(boundBy: $0).label } }
        let rounds = Int(ProcessInfo.processInfo.environment["AGENTTERM_MENU_ROUNDS"] ?? "") ?? 20
        var lost = 0
        for round in 1...rounds {
            var expected = order()
            guard expected.count >= 2 else { return XCTFail("two listed folders are needed: \(expected)") }
            expected.swapAt(0, 1)
            let started = Date()
            // MENU_HOLD: the finger kept on the entry that long, for the
            // list to be drawn again meanwhile.
            pick("Move Down", fromMenuOf: names.element(boundBy: 0), in: app, hold: TimeInterval(ProcessInfo.processInfo.environment["AGENTTERM_MENU_HOLD"] ?? ""))
            let moved = IdleWaits.skipped { () -> Bool in
                let deadline = Date().addingTimeInterval(8)
                while Date() < deadline {
                    if order() == expected { return true }
                    usleep(300_000)
                }
                return false
            }
            if !moved {
                lost += 1
                capture("menu-lost-\(round)")
                // Away from the menu, which closes it.
                IdleWaits.skipped { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).tap() }
                sleep(2)
            }
            print(String(format: "MEASURE menu, round %d: %@ (%.1f s)", round, moved ? "moved" : "LOST", Date().timeIntervalSince(started)))
        }
        print("MEASURE menu, lost \(lost) of \(rounds)")
    }

    /// #83, #99: how often a touch on an entry of the terminal's menu is
    /// lost, with the keyboard up or down (`AGENTTERM_MENU_KEYBOARD=down`).
    /// Printed as `MEASURE`, with the time of each touch to set beside the
    /// app's own log of touches; nothing fails on it.
    private func countTerminalMenuTouches(_ app: XCUIApplication, compose: XCUIElement) {
        let rounds = Int(environment["AGENTTERM_MENU_ROUNDS"] ?? "") ?? 20
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm:ss.SSS"
        if environment["AGENTTERM_MENU_KEYBOARD"] == "down" {
            if app.buttons["hide-keyboard"].firstMatch.exists { app.buttons["hide-keyboard"].firstMatch.tap() }
        } else if !app.keyboards.firstMatch.exists {
            compose.tap()
        }
        sleep(1)
        print("MEASURE menu, keyboard up: \(app.keyboards.firstMatch.exists)")
        var lost = 0
        for round in 1...rounds {
            let name = round % 2 == 1 ? "Larger Text" : "Smaller Text"
            // What the whole test does right before it opens this menu.
            if environment["AGENTTERM_MENU_KEYBOARD"] == "busy" {
                compose.typeText("stty size")
                app.buttons["Send"].tap()
                sleep(2)
                app.buttons["key-Up"].tap()
                app.buttons["Send"].tap()
                sleep(1)
            }
            app.buttons["session-menu"].tap()
            let entry = app.buttons[name]
            guard entry.waitForExistence(timeout: 10) else {
                print("MEASURE menu, round \(round): the menu did not open")
                continue
            }
            let place = entry.frame
            let touched = clock.string(from: Date())
            entry.tap()
            let taken = entry.waitForNonExistence(timeout: 5)
            if !taken {
                lost += 1
                capture("terminal-menu-lost-\(round)")
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
                sleep(2)
            }
            print(
                String(
                    format: "MEASURE menu, round %d: %@ at %@, entry at (%.0f, %.0f) %@", round, taken ? "taken" : "LOST", touched, place.midX, place.midY,
                    clock.string(from: Date())))
        }
        print("MEASURE menu, lost \(lost) of \(rounds)")
    }

    /// PERF-9 (#65): how long each step waits for the app to be idle
    /// around a session's menu. XCUITest waits for that before every step,
    /// up to a minute; a step that takes about that long found the app
    /// busy all the while. Printed as `MEASURE`, and nothing fails on it.
    private func measureIdle(_ app: XCUIApplication, compose: XCUIElement) {
        // Two agents' sessions in the list: an agent's menu has Pin, a
        // shell's only End Session (#127).
        app.navigationBars.buttons.firstMatch.tap()
        for _ in 0..<2 {
            app.startSession("Start Claude Code")
            XCTAssertTrue(compose.waitForExistence(timeout: 10))
            app.navigationBars.buttons.firstMatch.tap()
        }
        // The rows' names: the buttons that start one say "Claude".
        let rows = app.staticTexts.matching(identifier: "Claude Code")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(rows.count, 2)

        func timed(_ what: String, _ step: () -> Void) {
            let started = Date()
            step()
            print(String(format: "MEASURE idle, %@: %.1f s", what, Date().timeIntervalSince(started)))
        }
        timed("a tap with no menu about (the tab bar)") { app.tab("Sessions").tap() }
        timed("the press that opens a row's menu") { rows.element(boundBy: 0).press(forDuration: 1.2) }
        timed("finding an entry of the open menu") { XCTAssertTrue(app.buttons["Pin"].waitForExistence(timeout: 90)) }
        timed("touching the entry") { app.buttons["Pin"].tap() }
        timed("the first look at the list afterwards") { XCTAssertEqual(rows.count, 2) }

        // The same without waiting for the app to be idle while its menu is open.
        print("MEASURE idle, the waits that can be skipped: \(IdleWaits.isAvailable ? IdleWaits.found.joined(separator: ", ") : "none found")")
        IdleWaits.skipped {
            timed("not waiting: the press that opens the menu") { rows.element(boundBy: 0).press(forDuration: 1.2) }
            timed("not waiting: finding its entry") { XCTAssertTrue(app.buttons["Unpin"].waitForExistence(timeout: 90)) }
            timed("not waiting: touching it") { app.buttons["Unpin"].tap() }
        }
        timed("a look at the list after it") { XCTAssertEqual(rows.count, 2) }
        XCTAssertFalse(app.buttons["Unpin"].exists, "the menu is still open")
    }

    private func pagedHistory(_ app: XCUIApplication, compose: XCUIElement) {
        compose.tap()
        compose.typeText("seq 1 3000")
        app.buttons["Send"].tap()
        if app.buttons["hide-keyboard"].firstMatch.waitForExistence(timeout: 3) { app.buttons["hide-keyboard"].firstMatch.tap() }
        sleep(3)
        // Opened again by an app that has none of it: now with only the
        // lines near the screen. (Started here, it came whole, and going
        // back and in again keeps what the terminal has.)
        app.terminate()
        app.launch()
        passNotificationAsk(app)
        let row = app.staticTexts["zsh"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let terminal = app.descendants(matching: .any)["terminal"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        sleep(2)
        let loaded = app.descendants(matching: .any)["history-loaded"].firstMatch
        func asked() -> Int { Int(loaded.value as? String ?? "") ?? 0 }
        var seen: [Int] = []
        for _ in 0..<120 where seen.count < 2 {
            if seen.isEmpty {
                // The first page with the finger still moving as it comes.
                let top = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
                top.press(forDuration: 0.05, thenDragTo: terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)), withVelocity: 120, thenHoldForDuration: 0)
            } else {
                terminal.swipeDown(velocity: .fast)
            }
            sleep(1)
            let now = asked()
            if now > (seen.last ?? 500) {
                seen.append(now)
                capture("17-history-page-\(seen.count)")
                // `seq` wrote each line's own number: with so many lines
                // above the screen, the first in view was this one.
                let wasInView = 3_000 - (now - 1_000) - 40
                let first = firstNumberInSight(in: terminal)
                XCTAssertEqual(Double(first), Double(wasInView), accuracy: 60, "the line in view did not stay there as page \(seen.count) came")
            }
        }
        XCTAssertEqual(seen, [1_500, 2_500], "scrolling up did not load earlier lines a page at a time")
    }

    /// Read off the picture: the terminal says its lines nowhere else. The
    /// smallest, as they count up.
    private func firstNumberInSight(in terminal: XCUIElement) -> Int {
        guard let picture = terminal.screenshot().image.cgImage else { return 0 }
        let request = VNRecognizeTextRequest()
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: picture).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first.flatMap { Int($0.string) } }.filter { $0 > 1_000 }.min() ?? 0
    }

    private func landscape(_ app: XCUIApplication, compose: XCUIElement) {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        sleep(2)
        // On its side the phone has no height to spare: the navigation bar
        // is gone, and back, the keys, the message field and the menu
        // share one row under the terminal.
        XCTAssertTrue(app.buttons["terminal-back"].waitForExistence(timeout: 5), "no way back from a terminal on its side")
        XCTAssertFalse(app.navigationBars.firstMatch.exists, "the navigation bar takes height from a terminal on its side")
        XCTAssertTrue(app.buttons["key-Escape"].exists)
        XCTAssertTrue(app.buttons["session-menu"].exists)
        capture("L1-terminal")
        compose.tap()
        compose.typeText("echo sideways")
        sleep(4)
        capture("L2-terminal-keyboard")
        // With the keyboard up there is still a terminal to look at, and a
        // button that puts the keyboard away again.
        if app.keyboards.firstMatch.exists {
            let terminal = app.descendants(matching: .any)["terminal"].firstMatch
            if terminal.exists { XCTAssertGreaterThan(terminal.frame.height, 60, "the keyboard leaves no terminal on a phone on its side") }
            let hide = app.buttons["hide-keyboard"].firstMatch
            XCTAssertTrue(hide.waitForExistence(timeout: 3), "no button to hide the keyboard")
            hide.tap()
            sleep(1)
            XCTAssertFalse(app.keyboards.firstMatch.exists, "the keyboard stayed up")
            XCTAssertEqual(compose.value as? String, "echo sideways", "hiding the keyboard lost what was written")
        }
        capture("L3-terminal-keyboard-hidden")
        app.buttons["terminal-back"].firstMatch.tap()
        sleep(1)
        capture("L4-sessions")
        app.tab("Settings").tap()
        sleep(1)
        capture("L5-settings")
    }

    /// NOTIFY-2 (#195): Not Now on the first screen turns the app's
    /// notifications off: iOS is not asked when the phone pairs, and the
    /// switch in Settings is off; iOS is asked once it is turned on again.
    /// The script installs the app afresh for it, so that iOS was not asked.
    /// A notice that comes after pairing does not ask iOS either: the
    /// stand-in Claude Code says it is done (`NOTNOW=only` has it do so), and
    /// the host says to show it at once (`noticeAlert`, nothing waits since
    /// #234).
    private func notNow(_ app: XCUIApplication, link: String, launchButton: String) throws {
        app.buttons["notifications-not-now"].tap()
        XCTAssertTrue(app.buttons["notifications-not-now"].waitForNonExistence(timeout: 10), "the screen stays")
        app.launchEnvironment.removeValue(forKey: "AGENTTERM_ASK_NOTIFICATIONS")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.openPairingLink(try XCTUnwrap(URL(string: link)))
        XCTAssertTrue(app.buttons[launchButton].firstMatch.waitForExistence(timeout: 15), "not connected to the host")
        let asked = springboard.alerts.firstMatch
        XCTAssertFalse(asked.waitForExistence(timeout: 5), "iOS asked whether the app may notify after Not Now: \(asked.label)")
        // A notice after Not Now: no question of iOS when it comes.
        app.startSession("Start Claude Code")
        XCTAssertTrue(app.descendants(matching: .any)["compose"].firstMatch.waitForExistence(timeout: 10), "the Claude Code session did not open")
        app.navigationBars.buttons.firstMatch.tap()
        let done = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'state-' AND label == %@", "done")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 20), "the agent's session is not said done")
        XCTAssertFalse(asked.waitForExistence(timeout: 10), "iOS asked whether the app may notify when a notice came after Not Now: \(asked.label)")
        capture("NN-0-notice-after-not-now")
        app.openSettings("notifications")
        let notify = app.switches["notify-agents"].firstMatch
        for _ in 0..<5 where !(notify.exists && notify.isHittable) { app.swipeUp() }
        XCTAssertTrue(notify.waitForExistence(timeout: 5), "Settings has no switch for the app's notifications")
        XCTAssertEqual(notify.value as? String, "0", "Not Now left the app's notifications on")
        // NOTIFY-4 (#211): the switch under it says off too, not only dimmed
        // (principle 3). That it shows what it was set to once they are on
        // again is DependentSwitchTests': this build has no push, by which
        // it stays off (NOTIFY-5, #212).
        let pushAlso = app.switches["push-also"].firstMatch
        XCTAssertTrue(pushAlso.waitForExistence(timeout: 5), "Settings has no switch for notifications while the app is closed")
        XCTAssertEqual(pushAlso.value as? String, "0", "Notify me when the app is closed shows on while the app's notifications are off")
        capture("NN-1-notifications-off")
        (notify.switches.firstMatch.exists ? notify.switches.firstMatch : notify).tap()
        XCTAssertTrue(springboard.alerts.buttons["Allow"].firstMatch.waitForExistence(timeout: 10), "iOS was not asked once they were turned on")
        allowNotifications(timeout: 1)
        XCTAssertEqual(notify.value as? String, "1")
        XCTAssertEqual(pushAlso.value as? String, "0", "Notify me when the app is closed shows on in a build with no push")
        let noPush = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "This build has no push")).firstMatch
        // Under the switches, below the screen's edge where a banner is on show: not made until it is scrolled to.
        for _ in 0..<4 where !noPush.exists { app.swipeUp() }
        XCTAssertTrue(noPush.waitForExistence(timeout: 5), "Settings does not say why Notify me when the app is closed is off")
        readTheAnswer(app)
    }

    /// SPEECH-7: the speaker reads the answer of the agent that is done, and
    /// stops; that it does so by itself is off until it is wanted.
    private func readTheAnswer(_ app: XCUIApplication) {
        app.leaveSettings()
        app.openSettings("read-aloud")
        let automatic = app.switches["read-aloud"].firstMatch
        XCTAssertTrue(automatic.waitForExistence(timeout: 5), "Settings has no Read Answers Aloud")
        XCTAssertEqual(automatic.value as? String, "0", "answers are read aloud though nobody asked for it")
        capture("NN-2-speech-settings")
        app.tab("Sessions").tap()
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'state-' AND label == %@", "done")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the agent's session is not in the list")
        row.tap()
        let read = app.buttons["read-answer"].firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 10), "no speaker over the terminal")
        XCTAssertEqual(read.label, "Read Answer Aloud")
        read.tap()
        expectation(for: NSPredicate(format: "label == 'Stop Reading'"), evaluatedWith: read)
        waitForExpectations(timeout: 10)
        capture("NN-3-reading")
        read.tap()
        expectation(for: NSPredicate(format: "label == 'Read Answer Aloud'"), evaluatedWith: read)
        waitForExpectations(timeout: 10)
    }

    /// PERF-25: every screen opened and closed again, a session started and
    /// ended and the Mac switched each round. The script looks at what the
    /// app holds after the first rounds and after the last, when a file with
    /// that name is there, and says so with another.
    private func openAndCloseEverything(_ app: XCUIApplication, launchButton: String, marks: String) {
        let compose = app.descendants(matching: .any)["compose"].firstMatch
        let start = app.buttons[launchButton].firstMatch
        func tap(_ element: XCUIElement, _ what: String) {
            XCTAssertTrue(element.waitForExistence(timeout: 15), what)
            element.tap()
        }
        func back() { app.navigationBars.buttons.element(boundBy: 0).tap() }
        func look(_ name: String) {
            // What the last round let go of late: the animations.
            sleep(3)
            FileManager.default.createFile(atPath: "\(marks)/\(name)", contents: nil)
            let isDone = NSPredicate { _, _ in FileManager.default.fileExists(atPath: "\(marks)/\(name).done") }
            XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: isDone, object: nil)], timeout: 90), .completed, "no one looked at the app")
        }
        func round() {
            app.startSession(launchButton)
            XCTAssertTrue(compose.waitForExistence(timeout: 15), "no terminal")
            compose.tap()
            compose.typeText("seq 1 200")
            app.buttons["Send"].tap()
            // Left and come back to, then ended.
            back()
            tap(app.staticTexts["zsh"].firstMatch, "the session is not listed")
            XCTAssertTrue(compose.waitForExistence(timeout: 15), "no terminal")
            IdleWaits.skipped {
                tap(app.buttons["session-menu"], "no menu of the session")
                tap(app.buttons["End Session"], "no End Session in the menu")
            }
            tap(app.buttons["End Session"].firstMatch, "ending the session did not ask")
            XCTAssertTrue(start.waitForExistence(timeout: 15), "ending the session did not return to the list")

            tap(app.buttons["new-session"].firstMatch, "no button for a new session")
            tap(app.buttons["another-folder"].firstMatch, "no way to another folder")
            XCTAssertTrue(app.buttons["folder-use"].waitForExistence(timeout: 10), "the folders did not open")
            tap(app.navigationBars["Home"].buttons["Cancel"].firstMatch, "the folders have no Cancel")
            XCTAssertTrue(app.buttons["folder-use"].waitForNonExistence(timeout: 10))
            tap(app.buttons["Cancel"].firstMatch, "the New Session sheet has no Cancel")

            for part in ["terminal", "privacy"] {
                app.openSettings(part)
                app.leaveSettings()
            }
            tap(app.buttons["settings-computer"].firstMatch, "Settings lists no computer")
            XCTAssertTrue(app.buttons["forget-computer"].waitForExistence(timeout: 10), "the computer did not open")
            app.leaveSettings()
            app.tab("Sessions").tap()

            // One computer's list, and all of them again.
            let second = app.buttons.matching(identifier: "filter-computer").matching(NSPredicate(format: "label == 'Second Mac'")).firstMatch
            tap(second, "no way to one computer's sessions")
            tap(app.buttons["filter-all"], "no way back to all computers")
        }
        let rounds = Int(environment["AGENTTERM_LEAK_ROUNDS"] ?? "") ?? 5
        for _ in 0..<2 { round() }
        look("first")
        for _ in 0..<rounds { round() }
        look("last")
    }

    func testPairStartSessionAndType() throws {
        let link = try XCTUnwrap(environment["AGENTTERM_PAIR_URL"], "run this test through scripts/test/test-ios.sh")
        let launchButton = environment["AGENTTERM_LAUNCH"] ?? "Start Shell"
        let app = XCUIApplication()
        // #83: the app writes down the touches it receives.
        if let log = environment["AGENTTERM_TOUCH_LOG"] { app.launchEnvironment["AGENTTERM_TOUCH_LOG"] = log }
        // NOTIFY-1 (#180): the first screen asks only whether the app may
        // notify, whatever iOS was told before on this simulator.
        app.launchEnvironment["AGENTTERM_ASK_NOTIFICATIONS"] = "1"
        // Everything but the test that buys Pro has it from the start.
        app.launchEnvironment["AGENTTERM_SILENT_SPEECH"] = "1"
        app.launchEnvironment["AGENTTERM_PRO"] = environment["AGENTTERM_ONLY_PRO"] == nil && environment["AGENTTERM_ONLY_FILES"] == nil ? "1" : "0"
        app.launch()
        XCTAssertTrue(app.otherElements["notifications-ask"].firstMatch.waitForExistence(timeout: 10) || app.buttons["notifications-allow"].waitForExistence(timeout: 1))
        XCTAssertTrue(app.staticTexts["Know When an Agent Needs You"].exists)
        XCTAssertTrue(app.buttons["notifications-not-now"].exists)
        capture("0-notifications")
        if environment["AGENTTERM_ONLY_NOT_NOW"] != nil { return try notNow(app, link: link, launchButton: launchButton) }
        passNotificationAsk(app)
        XCTAssertTrue(app.buttons["notifications-allow"].waitForNonExistence(timeout: 10), "the screen stays")
        // Opening a link launches the app again with this environment: from
        // here it is the answer kept by the app that says not to ask again.
        app.launchEnvironment.removeValue(forKey: "AGENTTERM_ASK_NOTIFICATIONS")

        // Pair by opening the link, as tapping an agentterm:// link would: the
        // simulator has no camera to scan with.
        let enterLink = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Enter a pairing link'")).firstMatch
        XCTAssertTrue(enterLink.waitForExistence(timeout: 10))
        // PAIR-13: the first screen says what is needed, and helps get it:
        // the Mac app's link to send or copy, and Tailscale.
        XCTAssertTrue(app.descendants(matching: .any)["pair-needs"].firstMatch.exists, "the pair screen does not say what is needed")
        XCTAssertTrue(app.descendants(matching: .any)["send-mac-link"].firstMatch.exists, "no way to send the Mac app's link")
        XCTAssertTrue(app.buttons["get-tailscale"].exists, "no way to get Tailscale")
        let copy = app.buttons["copy-mac-link"]
        XCTAssertTrue(copy.exists, "no way to copy the Mac app's link")
        capture("1-pair")
        copy.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Copied'")).firstMatch.waitForExistence(timeout: 5), "copying the link says nothing")
        app.openPairingLink(try XCTUnwrap(URL(string: link)))
        allowNotifications()

        // Connected: the Mac's folders and launch buttons show up.
        let start = app.buttons[launchButton].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 15), "not connected to the host")
        // HOST-8: the host on the Mac died before this one, and the phone
        // is told so in words rather than shown an empty list.
        if environment["AGENTTERM_EXPECT_HOST_DIED"] != nil {
            let card = app.descendants(matching: .any)["failure-card"].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 10), "the phone did not say that the Mac's host had stopped")
            XCTAssertTrue(card.label.contains("The host on First Mac stopped unexpectedly"), card.label)
            XCTAssertTrue(card.label.contains("was started again"), card.label)
            XCTAssertTrue(card.label.contains("Its 2 sessions ended: build, tests"), card.label)
            capture("2a-host-died")
            // Seen once, it goes.
            app.buttons["failure-dismiss"].firstMatch.tap()
            XCTAssertTrue(card.waitForNonExistence(timeout: 10), "the report stayed after it was dismissed")
        }
        // The second computer is paired now, while its link is fresh: a link
        // lives five minutes, and its part of the test comes later. Both are
        // on screen from then on (HOME-1).
        if environment["AGENTTERM_ONLY_PRO"] != nil { return try buyPro(app) }
        if let second = environment["AGENTTERM_SECOND_PAIR_URL"] {
            app.openPairingLink(try XCTUnwrap(URL(string: second)))
            XCTAssertTrue(app.buttons["Second Mac"].waitForExistence(timeout: 15), "the second computer did not pair")
            XCTAssertTrue(app.buttons["First Mac"].exists, "the first computer is gone from the list")
            XCTAssertTrue(start.waitForExistence(timeout: 15), "nothing can be started with two computers")
        }
        capture("2-sessions")
        // IPAD-2 (#88): on the iPad's screen the list keeps a column's width.
        if UIDevice.current.userInterfaceIdiom == .pad {
            let another = app.buttons["start-folder"].firstMatch
            XCTAssertTrue(another.waitForExistence(timeout: 10))
            XCTAssertLessThanOrEqual(another.frame.width, 760, "the list is as wide as the screen")
        }
        if let marks = environment["AGENTTERM_LEAK_MARKS"] { return openAndCloseEverything(app, launchButton: launchButton, marks: marks) }
        // Nothing runs yet: what can be started is on the screen itself.
        XCTAssertTrue(app.staticTexts["Nothing is running"].exists, "an empty list does not say so")
        app.startSession(launchButton)

        // The terminal opens with the key bar and the compose field.
        let compose = app.descendants(matching: .any)["compose"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["key-Escape"].exists)
        XCTAssertTrue(app.buttons["key-Shift Tab"].exists)
        // IOS-31: the microphone, where iOS can listen on the device alone.
        if #available(iOS 26.0, *) { XCTAssertTrue(app.buttons["compose-dictate"].exists, "no microphone beside the message field") }
        sleep(2)
        capture("3-terminal")

        // A run that only looks at the app on its side.
        if environment["AGENTTERM_ONLY_LANDSCAPE"] != nil {
            landscape(app, compose: compose)
            return
        }
        if let gone = environment["AGENTTERM_GONE_MARK"], environment["AGENTTERM_ONLY_OFFLINE"] != nil {
            typeWhileTheMacGoes(app, compose: compose, mark: gone)
            return
        }
        if environment["AGENTTERM_ONLY_SCROLL"] != nil {
            measureScrolling(app, compose: compose)
            return
        }
        if environment["AGENTTERM_ONLY_HISTORY"] != nil {
            pagedHistory(app, compose: compose)
            return
        }
        if environment["AGENTTERM_ONLY_IDLE"] != nil {
            measureIdle(app, compose: compose)
            return
        }
        if environment["AGENTTERM_ONLY_MENU"] != nil {
            measureMenuTouches(app)
            return
        }
        if environment["AGENTTERM_ONLY_TERMINAL_MENU"] != nil {
            countTerminalMenuTouches(app, compose: compose)
            return
        }
        if environment["AGENTTERM_ONLY_NOTE"] != nil {
            app.navigationBars.buttons.firstMatch.tap()
            readANote(app, compose: compose)
            return
        }
        if environment["AGENTTERM_ONLY_ASK"] != nil {
            app.navigationBars.buttons.firstMatch.tap()
            answerWhileWritingAPrompt(app, compose: compose)
            return
        }
        if environment["AGENTTERM_ONLY_QUESTIONS"] != nil {
            app.navigationBars.buttons.firstMatch.tap()
            return answerSeveralQuestions(app)
        }
        if environment["AGENTTERM_ONLY_ALLOW"] != nil {
            app.navigationBars.buttons.firstMatch.tap()
            return allowFromTheList(app, compose: compose)
        }
        if environment["AGENTTERM_ONLY_ARRANGE"] != nil {
            app.navigationBars.buttons.firstMatch.tap()
            return arrangeThree(app, compose: compose)
        }
        if environment["AGENTTERM_ONLY_PROMPTS"] != nil {
            app.navigationBars.buttons.firstMatch.tap()
            return promptsAndKeys(app, compose: compose)
        }
        if environment["AGENTTERM_ONLY_STATES"] != nil {
            app.navigationBars.buttons.firstMatch.tap()
            return readWhatAnAgentIsAt(app, compose: compose)
        }
        if let port = environment["AGENTTERM_ONLY_FILES"] {
            app.navigationBars.buttons.firstMatch.tap()
            return filesAndPages(app, compose: compose, webPort: port)
        }
        if environment["AGENTTERM_ONLY_LOCK"] != nil {
            app.navigationBars.buttons.firstMatch.tap()
            return lockTheApp(app, compose: compose)
        }
        if environment["AGENTTERM_ONLY_SIRI"] != nil {
            app.navigationBars.buttons.firstMatch.tap()
            return try askSiri(app)
        }
        if environment["AGENTTERM_ONLY_WATCH"] != nil {
            app.navigationBars.buttons.firstMatch.tap()
            return leaveAnAgentThatAsks(app)
        }
        if environment["AGENTTERM_ONLY_BADLINK"] != nil {
            app.navigationBars.buttons.firstMatch.tap()
            try pairWithACodeThatIsRefused(app, launchButton: launchButton)
            return
        }
        if environment["AGENTTERM_ONLY_WIDGET"] != nil {
            app.navigationBars.buttons.firstMatch.tap()
            leaveAnAgentThatAsks(app)
            addTheWidgets()
            return touchASessionInTheWidget(app)
        }
        if environment["AGENTTERM_ONLY_BADSTATE"] != nil {
            // HOST-16 (#273): the host started on a settings file it could
            // not read, and the phone's banner says so.
            app.navigationBars.buttons.firstMatch.tap()
            let card = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "could not read its settings")).firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 15), "the phone does not say the host could not read its settings")
            capture("unreadable-state")
            // REMOTE-36 (#274): the stand-in Tailscale address it cannot
            // listen on, said in a banner of its own.
            let listener = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "could not listen on its Tailscale address")).firstMatch
            XCTAssertTrue(listener.waitForExistence(timeout: 15), "the phone does not say the host cannot listen on its Tailscale address")
            capture("listener-failed")
            // IOS-24 (#328): the banners take room of their own: the list
            // starts under the last of them, not under the screen's top.
            let cards = app.descendants(matching: .any).matching(identifier: "failure-card").allElementsBoundByIndex
            let bottom = cards.map(\.frame.maxY).max() ?? 0
            let list = app.scrollViews.firstMatch
            XCTAssertTrue(list.exists, "no list")
            XCTAssertGreaterThanOrEqual(list.frame.minY, bottom, "the list starts at \(list.frame.minY), under the banners, which go down to \(bottom)")
            return
        }
        if environment["AGENTTERM_ONLY_NARROW"] != nil {
            app.navigationBars.buttons.firstMatch.tap()
            narrowTheWindow(app)
            return
        }

        // Text written in the compose field, Vietnamese included, is sent as typed.
        // When the Mac takes the session, the phone shows the Mac's larger
        // terminal scaled down, and can take the session back. Only checked
        // when the test is told that something will play the Mac.
        if environment["AGENTTERM_EXPECT_MAC_TAKEOVER"] != nil {
            let fit = app.buttons["Use This Size"]
            XCTAssertTrue(fit.waitForExistence(timeout: 30), "the Mac did not take the session")
            // SIZE-10 (#120): the Mac is named, by its own name.
            let named = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "In use on ")).firstMatch
            XCTAssertTrue(named.waitForExistence(timeout: 5), "the banner does not say who uses the session")
            XCTAssertFalse(named.label.hasPrefix("In use on another device"), named.label)
            sleep(1)
            capture("3b-mac-in-control")
            // The Mac's terminal can be scrolled back and forth here while
            // it is shown scaled down, and stays in one piece.
            let terminal = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            terminal.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
            sleep(1)
            capture("3b1-scrolled-back")
            terminal.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
            sleep(1)
            capture("3b2-scrolled-back-more")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
            sleep(1)
            capture("3b3-scrolled-forward")
            fit.tap()
            let gone = NSPredicate(format: "exists == false")
            wait(for: [expectation(for: gone, evaluatedWith: fit)], timeout: 10)
            sleep(1)
            capture("3c-taken-back")
            // A run that only looks at this part stops here.
            if environment["AGENTTERM_ONLY_MAC_TAKEOVER"] != nil { return }
        }

        compose.tap()
        compose.typeText("echo Xin chào tiếng Việt: ờ ữ ẩ đ")
        capture("4-composing")
        app.buttons["Send"].tap()
        sleep(1)

        compose.typeText("stty size")
        app.buttons["Send"].tap()
        sleep(2)
        print("AGENTTERM keyboard visible: \(app.keyboards.firstMatch.exists)")
        capture("5-sent")

        // Keys from the key bar reach the program: Up recalls the last
        // command, and Send with nothing written is Return.
        app.buttons["key-Up"].tap()
        app.buttons["Send"].tap()
        sleep(1)
        capture("6-key-bar")

        // The whole grid is on screen, also after the text size changes: a
        // marker written on the last row has to sit right above the key
        // bar. Full screen programs keep their status line there.
        // On the iPad, with the keyboard up, an entry of this menu touched
        // was taken by nothing, and the menu stayed open; with it down it
        // was taken (#88, 2026-11-15). Why is #83's to find: the keyboard
        // goes first here meanwhile, and #83 stays open.
        if UIDevice.current.userInterfaceIdiom == .pad, app.buttons["hide-keyboard"].firstMatch.exists {
            app.buttons["hide-keyboard"].firstMatch.tap()
            sleep(1)
        }
        for _ in 0..<3 {
            app.buttons["session-menu"].tap()
            app.buttons["Larger Text"].tap()
        }
        sleep(1)
        // A short command, so the compose field stays one line tall and the
        // terminal keeps its height while the command runs.
        compose.tap()
        compose.typeText("clear; tput cup 99 0; printf LAST-$(tput lines)")
        app.buttons["Send"].tap()
        sleep(2)
        capture("6b-bottom-row")

        // What is written and not sent is kept for the session: it is there
        // again when the terminal is opened the next time.
        compose.tap()
        compose.typeText("not sent yet")
        // The keyboard covers half of the terminal; a button at the end of
        // the key bar puts it away, and what was written stays.
        if app.keyboards.firstMatch.exists {
            XCTAssertTrue(app.buttons["hide-keyboard"].firstMatch.waitForExistence(timeout: 3), "no button to hide the keyboard")
            // All of what is drawn takes the finger, to its edge.
            let hide = app.buttons["hide-keyboard"].firstMatch
            XCTAssertGreaterThanOrEqual(hide.frame.width, 44, "less of the button takes a finger than is drawn")
            XCTAssertGreaterThanOrEqual(hide.frame.height, 36, "less of the button takes a finger than is drawn")
            hide.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.12)).tap()
            sleep(1)
            XCTAssertFalse(app.keyboards.firstMatch.exists, "the keyboard stayed up")
            XCTAssertEqual(compose.value as? String, "not sent yet")
        }
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["zsh"].firstMatch.waitForExistence(timeout: 5))
        app.staticTexts["zsh"].firstMatch.tap()
        XCTAssertTrue(compose.waitForExistence(timeout: 10))
        XCTAssertEqual(compose.value as? String, "not sent yet", "what was written and not sent was lost")
        // Also when the app was closed in between.
        app.terminate()
        app.launch()
        passNotificationAsk(app)
        XCTAssertTrue(app.staticTexts["zsh"].firstMatch.waitForExistence(timeout: 15))
        app.staticTexts["zsh"].firstMatch.tap()
        XCTAssertTrue(compose.waitForExistence(timeout: 10))
        XCTAssertEqual(compose.value as? String, "not sent yet", "what was written and not sent was lost when the app was closed")
        // Sent, it is no longer kept.
        app.buttons["Send"].tap()
        sleep(1)
        XCTAssertNotEqual(compose.value as? String, "not sent yet")

        // Back in the list the session is there to return to.
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.computerRow("First Mac").waitForExistence(timeout: 5))
        let session = app.staticTexts["zsh"].firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 5))
        // SES-25: ending it from its row's menu asks first.
        pick("End Session…", fromMenuOf: session, in: app)
        let confirm = app.buttons["End Session"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "ending the session from its row did not ask first")
        // Put away without answering: Cancel where the question has one,
        // a tap beside it where it has none.
        let cancel = app.buttons["Cancel"].firstMatch
        // In the half of the screen the question is not in: it points at the
        // folder it is of, which on an iPad can be at the very top.
        let beside = confirm.frame.midY < app.frame.midY ? 0.8 : 0.12
        if cancel.exists { cancel.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: beside)).tap() }
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: confirm)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(session.waitForExistence(timeout: 5), "the session ended though it was not confirmed")
        if environment["AGENTTERM_TEST_PROJECT"] != nil {
            // IOS-7: the Settings tab lists the phone's parts, then the
            // computers; nothing of a computer's own settings.
            app.tab("Settings").tap()
            var parts = ["notifications", "terminal", "dictation", "read-aloud", "privacy"]
            if #unavailable(iOS 26.0) { parts.removeAll { $0 == "dictation" } }
            let rows = parts.map { app.buttons["settings-\($0)"].firstMatch }
            for (part, row) in zip(parts, rows) { XCTAssertTrue(row.waitForExistence(timeout: 5), "Settings does not list \(part)") }
            XCTAssertEqual(rows.map(\.frame.minY), rows.map(\.frame.minY).sorted(), "Settings is not in its order")
            XCTAssertEqual(app.buttons.matching(identifier: "settings-computer").count, 2, "Settings does not list both computers")
            XCTAssertFalse(app.buttons["pro-get"].exists, "Pro is still in Settings")
            capture("7-settings-tab")

            app.openSettings("notifications")
            XCTAssertTrue(app.switches["notify-agents"].firstMatch.waitForExistence(timeout: 5), "Notifications does not say what is told")
            // IPAD-3 (#88): what the app says names the device it runs on.
            let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
            let said = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "While you work from this \(device)")).firstMatch
            app.scrollDown(to: said)
            XCTAssertTrue(said.exists, "Settings does not say this \(device)")
            capture("7-settings-notifications")
            app.leaveSettings()

            app.openSettings("terminal")
            // SHELL-5: how the terminals look on this device.
            for id in ["terminal-font", "terminal-font-size", "terminal-cursor", "terminal-cursor-blinks", "terminal-scrollback"] {
                let setting = app.descendants(matching: .any)[id].firstMatch
                app.scrollDown(to: setting)
                XCTAssertTrue(setting.exists, "the Terminal screen has no \(id)")
            }
            capture("7-settings-terminal")
            app.leaveSettings()
            // IOS-32: the language dictation listens for is picked here.
            if #available(iOS 26.0, *) {
                app.openSettings("dictation")
                let language = app.buttons["dictation-language"].firstMatch
                XCTAssertTrue(language.waitForExistence(timeout: 5))
                func picked() -> String { language.value as? String ?? "" }
                XCTAssertTrue(picked().contains("Automatic"), "dictation does not follow the device: \(picked())")
                capture("7-settings-dictation")
                language.tap()
                let vietnamese = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Vietnamese'")).firstMatch
                app.scrollDown(to: vietnamese, swipes: 12)
                vietnamese.tap()
                XCTAssertTrue(language.waitForExistence(timeout: 5))
                XCTAssertTrue(picked().contains("Vietnamese"), "the language picked is not shown: \(picked())")
                app.leaveSettings()
            }
            app.openSettings("read-aloud")
            XCTAssertTrue(app.buttons["speaking-voice"].firstMatch.waitForExistence(timeout: 5), "Read Aloud has no voice to pick")
            capture("7-settings-read-aloud")
            // SPEECH-12: picking a voice makes no sound, only the button does.
            app.buttons["speaking-voice"].firstMatch.tap()
            let sample = app.buttons["voice-sample"].firstMatch
            XCTAssertTrue(sample.waitForExistence(timeout: 5), "the voices have no Play Sample")
            app.buttons["Automatic"].firstMatch.tap()
            XCTAssertFalse(app.buttons["Stop Reading"].firstMatch.waitForExistence(timeout: 1), "picking a voice reads by itself")
            XCTAssertEqual(sample.label, "Play Sample")
            capture("7-settings-voice")
            app.navigationBars.buttons.firstMatch.tap()
            app.leaveSettings()
            // HOME-7: a computer: how it is reached and what it has.
            app.buttons.matching(identifier: "settings-computer").matching(NSPredicate(format: "label BEGINSWITH 'First Mac'")).firstMatch.tap()
            XCTAssertTrue(app.buttons["forget-computer"].waitForExistence(timeout: 10), "the computer did not open")
            let agents = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Claude Code'")).firstMatch
            XCTAssertTrue(agents.waitForExistence(timeout: 20), "the computer's agents are not said")
            XCTAssertFalse(app.switches.firstMatch.exists, "a computer's own settings are still changed here")
            capture("7-computer")
            app.leaveSettings()
            // Two places, as the Mac's bar has: what went with 0.16.0 has none.
            for gone in ["History", "Schedules"] { XCTAssertFalse(app.tab(gone).exists, "\(gone) is still a tab") }
            app.tab("Sessions").tap()
        }
        capture("7-session-listed")

        if environment["AGENTTERM_TEST_PROJECT"] != nil {
            // Any folder on the computer can be picked to start in.
            app.buttons["new-session"].tap()
            capture("7d-new-session")
            app.buttons["another-folder"].tap()
            XCTAssertTrue(app.buttons["Projects"].waitForExistence(timeout: 10), "the home folder is not listed")
            capture("7e-browse-home")
            app.buttons["Projects"].tap()
            XCTAssertTrue(app.buttons["demo"].waitForExistence(timeout: 10))
            app.buttons["demo"].tap()
            let use = app.buttons["Use demo"]
            XCTAssertTrue(use.waitForExistence(timeout: 10))
            capture("7f-browse-demo")
            use.tap()
            let begin = app.buttons["new-start"]
            XCTAssertTrue(begin.waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["demo"].waitForExistence(timeout: 5), "the picked folder is not in the sheet")
            app.buttons["new-shell"].tap()
            begin.tap()
            XCTAssertTrue(compose.waitForExistence(timeout: 10), "no terminal opened for the picked folder")
            compose.tap()
            compose.typeText("pwd")
            app.buttons["Send"].tap()
            sleep(2)
            capture("7g-started-in-picked-folder")
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(app.staticTexts["demo"].waitForExistence(timeout: 5), "the session's folder is not listed")
        }

        if environment["AGENTTERM_TEST_PROJECT"] != nil {
            app.startSession("Start Claude Code")
            XCTAssertTrue(compose.waitForExistence(timeout: 15), "no terminal opened for the agent")
            // LINK-7 (#129): the mark of whether its hooks are heard, at the
            // end of its usage band. The stand-in runs them as one
            // `agenttermd setup` set up does (scripts/test/demo-agent.py): heard.
            let mark = app.buttons["agent-link"].firstMatch
            XCTAssertTrue(mark.waitForExistence(timeout: 10), "no mark of the agent's hooks")
            let connected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Hooks connected"), object: mark)
            XCTAssertEqual(XCTWaiter().wait(for: [connected], timeout: 15), .completed, mark.label)
            app.buttons["session-menu"].tap()
            app.buttons["End Session"].tap()
            app.buttons["End Session"].firstMatch.tap()
            XCTAssertTrue(app.buttons["new-session"].waitForExistence(timeout: 10), "ending the session did not return to the list")
        }

        guard environment["AGENTTERM_SECOND_PAIR_URL"] != nil else { return }
        twoComputers(app, compose: compose)

        // TABS-1: the shells are listed at one level with everything else:
        // three in the project now, and one in another folder.
        guard environment["AGENTTERM_TEST_PROJECT"] != nil else { return }
        for _ in 0..<2 {
            app.startSession(launchButton, on: "First Mac", in: "project")
            XCTAssertTrue(compose.waitForExistence(timeout: 10))
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(app.computerRow("First Mac").waitForExistence(timeout: 10))
        }
        let rows = app.staticTexts.matching(identifier: "zsh")
        XCTAssertEqual(rows.count, 4)
        XCTAssertFalse(app.descendants(matching: .any)["heading-Shells"].exists, "the shells are still under a heading of their own")
        XCTAssertFalse(app.buttons["session-group"].exists, "a group of sessions is still listed")
        capture("11-shells")

        arrangeTheSessions(app)
        if arrangeTheFolders(app) { return }
        readANote(app, compose: compose)
    }

    /// HOME-1 to HOME-4 and HOME-6: the sessions of two computers in one
    /// list, one computer's alone, and one that goes out of reach while the
    /// other stays. Starts in the list, and ends there.
    private func twoComputers(_ app: XCUIApplication, compose: XCUIElement) {
        // HOME-1: one started on the second computer stands under its name,
        // with the first one's still listed.
        app.startSession("Start Shell", on: "Second Mac")
        XCTAssertTrue(compose.waitForExistence(timeout: 15), "no terminal opened on the second computer")
        compose.tap()
        compose.typeText("echo on-the-second")
        app.buttons["Send"].tap()
        sleep(1)
        capture("8-on-the-second")
        app.navigationBars.buttons.firstMatch.tap()
        let first = app.computerRow("First Mac")
        let second = app.computerRow("Second Mac")
        XCTAssertTrue(first.waitForExistence(timeout: 10), "the first computer is not listed")
        app.scrollDown(to: second)
        XCTAssertTrue(second.exists, "the second computer is not listed")
        XCTAssertLessThan(first.frame.minY, second.frame.minY, "the computers are not in the order they were paired")
        let shells = app.staticTexts.matching(identifier: "zsh")
        XCTAssertEqual(shells.count, 3, "the sessions of both computers are not in one list")
        // The second one's host says it is of an older release: said under
        // its name alone.
        let versionCard = app.descendants(matching: .any)["version-card"].firstMatch
        XCTAssertTrue(versionCard.waitForExistence(timeout: 5), "a computer of another version is not pointed out")
        XCTAssertTrue(versionCard.label.contains("AgentTerm on Second Mac is from an older release"), versionCard.label)
        XCTAssertGreaterThan(versionCard.frame.minY, second.frame.minY, "the warning is not under the computer it is of")
        capture("8a-two-computers")

        // HOME-2: one computer's alone.
        app.swipeDown()
        let chips = app.buttons.matching(identifier: "filter-computer")
        chips.matching(NSPredicate(format: "label == 'First Mac'")).firstMatch.tap()
        XCTAssertTrue(second.waitForNonExistence(timeout: 5), "the other computer is still listed")
        XCTAssertEqual(shells.count, 2)
        capture("8b-one-computer")
        app.buttons["filter-all"].tap()
        XCTAssertEqual(shells.count, 3)

        // HOME-4: the second out of reach (the script stops its host once
        // the file is there): said under its name, with what to do, and the
        // first one's sessions stay.
        guard let gone = environment["AGENTTERM_SECOND_GONE_MARK"] else { return XCTFail("run this test through scripts/test/test-ios.sh") }
        FileManager.default.createFile(atPath: gone, contents: nil)
        let again = app.buttons["try-again"].firstMatch
        for _ in 0..<4 where !again.waitForExistence(timeout: 5) { app.swipeUp() }
        XCTAssertTrue(again.exists, "nothing says the second computer is out of reach")
        XCTAssertTrue(second.label.contains("Not reachable"), second.label)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Last seen at'")).firstMatch.exists, "when it was last reached is not said")
        XCTAssertEqual(shells.count, 2, "the sessions of a computer out of reach are listed as if they could be opened")
        XCTAssertFalse(app.alerts.firstMatch.exists, "a computer out of reach interrupts with an alert")
        capture("9-second-out-of-reach")
        // Nothing can be started there.
        app.buttons["new-session"].tap()
        let choice = app.buttons.matching(identifier: "new-computer").matching(NSPredicate(format: "label == 'Second Mac'")).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        XCTAssertFalse(choice.isEnabled, "a session can be started on a computer out of reach")
        capture("9a-new-session-out-of-reach")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
        app.swipeDown()
    }

    /// HOME-3: a computer's sessions put in another order, from a row's menu
    /// and by dragging one onto another. Told apart by their folders.
    private func arrangeTheSessions(_ app: XCUIApplication) {
        let folders = app.staticTexts.matching(identifier: "session-folder")
        func order() -> [String] { (0..<folders.count).map { folders.element(boundBy: $0).label } }
        func orderBecomes(_ wanted: [String]) -> Bool {
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline { if order() == wanted { return true }; usleep(300_000) }
            return false
        }
        XCTAssertTrue(orderBecomes(["project", "demo", "project", "project"]), "\(order())")
        pick("Move Down", fromMenuOf: folders.element(boundBy: 1), in: app)
        XCTAssertTrue(orderBecomes(["project", "project", "demo", "project"]), "Move Down did not move the session: \(order())")
        // Upwards: the row's menu opens below it, and a finger that goes
        // down picks from that. Slowly: the rows are near each other.
        folders.element(boundBy: 2).press(forDuration: 0.7, thenDragTo: folders.element(boundBy: 0), withVelocity: 80, thenHoldForDuration: 0.6)
        XCTAssertTrue(orderBecomes(["demo", "project", "project", "project"]), "dragging a session onto another did not move it: \(order())")
        capture("12-sessions-arranged")
    }

    /// The same alone: three sessions, the second in a folder of its own.
    private func arrangeThree(_ app: XCUIApplication, compose: XCUIElement) {
        app.buttons["new-session"].tap()
        app.buttons["another-folder"].tap()
        XCTAssertTrue(app.buttons["Projects"].waitForExistence(timeout: 10), "the home folder is not listed")
        app.buttons["Projects"].tap()
        app.buttons["demo"].tap()
        app.buttons["Use demo"].tap()
        app.buttons["new-shell"].tap()
        app.buttons["new-start"].tap()
        XCTAssertTrue(compose.waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()
        for _ in 0..<2 {
            app.startSession("Start Shell", on: "First Mac", in: "project")
            XCTAssertTrue(compose.waitForExistence(timeout: 10))
            app.navigationBars.buttons.firstMatch.tap()
        }
        arrangeTheSessions(app)
        // It is the phone's own, which the computer is not told: kept here.
        app.terminate()
        app.launch()
        passNotificationAsk(app)
        let folders = app.staticTexts.matching(identifier: "session-folder")
        XCTAssertTrue(folders.element(boundBy: 3).waitForExistence(timeout: 20), "the sessions are not listed after a start")
        XCTAssertEqual((0..<4).map { folders.element(boundBy: $0).label }, ["demo", "project", "project", "project"], "the order was not kept")
    }

    /// The listed folders, in the New Session sheet, put in another order
    /// from a folder's menu. True when only the touches were to be counted.
    private func arrangeTheFolders(_ app: XCUIApplication) -> Bool {
        app.buttons["new-session"].tap()
        XCTAssertTrue(app.buttons["another-folder"].waitForExistence(timeout: 10))
        addHomeToTheFolders(app)
        let names = app.staticTexts.matching(identifier: "folder-name")
        func order() -> [String] { (0..<names.count).map { names.element(boundBy: $0).label } }
        func orderBecomes(_ wanted: [String]) -> Bool {
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline { if order() == wanted { return true }; usleep(300_000) }
            return false
        }
        XCTAssertTrue(orderBecomes(["project", "home"]), "\(order())")
        // PERF-13: here, after everything before it, the menu's entry
        // chosen again and again.
        if environment["AGENTTERM_MENU_AFTER"] != nil {
            countMenuTouches(app)
            return true
        }
        // IOS-10 (#83): the finger kept on the entry 4 seconds, for the list
        // to be drawn again meanwhile. The menu was made anew under it, and
        // the entry not chosen.
        pick("Move Down", fromMenuOf: names.element(boundBy: 0), in: app, hold: 4) { capture("15-folder-menu") }
        XCTAssertTrue(orderBecomes(["home", "project"]), "Move Down, held, did not move the folder: \(order())")
        capture("16-folders-reordered")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["new-start"].waitForNonExistence(timeout: 5))
        return false
    }

    /// HOME-5: a stand-in Claude Code asks to run a command, and is allowed
    /// it and then refused it from the list, without its session opened. What
    /// it was told is what it wrote down, which scripts/test/test-ios.sh checks.
    private func allowFromTheList(_ app: XCUIApplication, compose: XCUIElement) {
        app.startSession("Start Claude Code")
        XCTAssertTrue(compose.waitForExistence(timeout: 10), "the Claude Code session did not open")
        app.navigationBars.buttons.firstMatch.tap()
        let heading = app.descendants(matching: .any)["needs-you"].firstMatch
        func button(_ name: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "waiting-\(name)-")).firstMatch }
        XCTAssertTrue(heading.waitForExistence(timeout: 40), "an agent that asks is not listed above the others")
        let command = "swift test --filter ParserTests"
        let rowWithIt = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", command)).firstMatch
        XCTAssertTrue(app.staticTexts[command].exists || rowWithIt.exists, "the command is not shown")
        XCTAssertLessThan(heading.frame.minY, app.computerRow("First Mac").frame.minY)
        XCTAssertTrue(button("deny").exists)
        capture("25-needs-you")
        button("allow").tap()
        XCTAssertTrue(heading.waitForNonExistence(timeout: 10), "allowed, the agent is still listed as waiting")
        let done = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'state-' AND label == 'done'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 10), "the agent that was allowed is not said done")
        capture("26-allowed")
        XCTAssertTrue(heading.waitForExistence(timeout: 30), "the second question is not listed")
        button("deny").tap()
        XCTAssertTrue(heading.waitForNonExistence(timeout: 10), "refused, the agent is still listed as waiting")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        sleep(1)
    }

    /// WIDGET-3: both widgets are in the home screen's gallery, and one put
    /// on the home screen says what the paired Mac's agents do.
    private func addTheWidgets() {
        XCUIDevice.shared.press(.home)
        for name in ["Agents", "Usage Limits"] {
            HomeScreenWidgets.add(name) { self.capture("widget-gallery-\(name)") }
        }
        XCTAssertTrue(HomeScreenWidgets.naming("First Mac").waitForExistence(timeout: 15), "the widget does not name the Mac")
        capture("widgets")
    }

    /// WIDGET-6 (#362): a session touched in the wide widget opens, though
    /// iOS had ended the app: it knows no session until the computer says
    /// them.
    private func touchASessionInTheWidget(_ app: XCUIApplication) {
        HomeScreenWidgets.add("Agents", isWide: true)
        XCTAssertEqual(app.state, .notRunning, "the app runs: this is not the case to test")
        // A row of the wide one, which is wider than the whole small one.
        let rows = HomeScreenWidgets.springboard.descendants(matching: .any).matching(NSPredicate(format: "label ENDSWITH ', asks'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 15), "no widget lists the session that asks")
        guard let row = rows.allElementsBoundByIndex.first(where: { $0.frame.width > 200 }) else {
            return XCTFail("the wide widget has no session to touch: \(HomeScreenWidgets.springboard.debugDescription)")
        }
        capture("widget-wide")
        row.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "touching the widget did not open the app")
        XCTAssertTrue(app.descendants(matching: .any)["compose"].firstMatch.waitForExistence(timeout: 20), "the session touched in the widget did not open")
        capture("widget-opened")
    }

    /// PAIR-12 (#279): a pairing link whose code the host refuses, opened
    /// while a Mac is on screen, pairs nothing and forgets nothing: it is
    /// said, and the Mac on screen stays, connected.
    private func pairWithACodeThatIsRefused(_ app: XCUIApplication, launchButton: String) throws {
        let link = try XCTUnwrap(ProcessInfo.processInfo.environment["AGENTTERM_PAIR_URL"].flatMap { URLComponents(string: $0) })
        var refused = link
        refused.queryItems = link.queryItems?.map { $0.name == "code" ? URLQueryItem(name: "code", value: "000000") : $0.name == "name" ? URLQueryItem(name: "name", value: "Stale Mac") : $0 }
        app.openPairingLink(try XCTUnwrap(refused.url))
        let said = app.alerts.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "pairing code has expired or was already used")).firstMatch
        XCTAssertTrue(said.waitForExistence(timeout: 15), "the refused code was not said")
        capture("pairing-refused")
        app.alerts.buttons["OK"].tap()
        // The first computer is still there and connected, its session still
        // listed; the refused one is not kept.
        XCTAssertTrue(app.staticTexts["zsh"].firstMatch.waitForExistence(timeout: 10), "the paired computer's session is gone")
        let first = app.computerRow("First Mac")
        XCTAssertTrue(first.exists, "the paired computer is gone")
        XCTAssertFalse(first.label.contains("Connecting") || first.label.contains("Not reachable"), "the paired computer's connection was dropped: \(first.label)")
        XCTAssertFalse(app.staticTexts["Stale Mac"].exists, "the refused computer was kept")
        app.startSession(launchButton)
        XCTAssertTrue(app.descendants(matching: .any)["compose"].firstMatch.waitForExistence(timeout: 15), "nothing can be started on the paired computer")
    }

    /// IPAD-2 (#88): the iPad's window narrowed by the handle at its bottom
    /// right corner, the list is laid out as on the iPhone, as wide as the
    /// window less its margins. Starts in the sessions list.
    private func narrowTheWindow(_ app: XCUIApplication) {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        // In the screen's points: the app's own frame moves with its window.
        let screen = XCUIApplication(bundleIdentifier: "com.apple.springboard").coordinate(withNormalizedOffset: .zero)
        let screenWidth = XCUIScreen.main.screenshot().image.size.width
        /// The handle at the window's bottom right corner, dragged across to `x`.
        func dragCorner(to x: CGFloat) {
            let window = app.windows.firstMatch.frame
            screen.withOffset(CGVector(dx: window.maxX - 4, dy: window.maxY - 4))
                .press(forDuration: 0.8, thenDragTo: screen.withOffset(CGVector(dx: x, dy: window.maxY - 4)))
            sleep(3)
        }
        // A window left narrow by a run before this one is made whole first.
        if app.windows.firstMatch.frame.width < screenWidth - 40 { dragCorner(to: screenWidth - 2) }
        let another = app.computerRow("First Mac")
        XCTAssertTrue(another.waitForExistence(timeout: 10))
        let window = app.windows.firstMatch.frame
        let wide = another.frame.width
        capture("N0-full")
        dragCorner(to: window.minX + 420)
        capture("N1-narrowed")
        let narrowed = app.windows.firstMatch.frame
        print("MEASURE narrow: window \(window.width) -> \(narrowed.width), list \(wide) -> \(another.frame.width)")
        XCTAssertLessThan(narrowed.width, window.width - 200, "the window was not narrowed")
        XCTAssertGreaterThan(another.frame.width, narrowed.width - 60, "narrowed, the list does not fill the window as on the iPhone")
        // Whole again, for the runs after this one.
        dragCorner(to: screenWidth - 2)
        print("MEASURE narrow: window back to \(app.windows.firstMatch.frame.width)")
    }

    /// IOS-12 (#232): a prompt is being written when the agent asks
    /// something. Send in the prompt does not send it, and says why; the
    /// question is answered from its own place, the prompt kept the while;
    /// once the agent no longer asks, the prompt is sent. Where each went
    /// is what the stand-in received, which scripts/test/test-ios.sh checks.
    /// Before the fix the prompt went in as the answer.
    /// PRO-2: a second computer pairs, a third brings up the offer, with the
    /// store's prices; a purchase turns Pro on, and the third pairs. PRO-5: the plan is
    /// changed from the same button.
    private func buyPro(_ app: XCUIApplication) throws {
        let second = try XCTUnwrap(environment["AGENTTERM_SECOND_PAIR_URL"].flatMap(URL.init(string:)))
        app.openPairingLink(second)
        XCTAssertTrue(app.buttons["Second Mac"].waitForExistence(timeout: 15), "a second computer did not pair without Pro")
        // PRO-4: the button over the sessions.
        let header = app.buttons["pro-header"]
        XCTAssertTrue(header.waitForExistence(timeout: 10), "no way to Pro over the sessions")
        XCTAssertLessThan(header.frame.maxX, app.buttons["new-session"].frame.midX)
        capture("pro-header")
        // The app knows this store once it is started again, as the link does.
        let store = try SKTestSession(configurationFileNamed: "Pro")
        store.resetToDefaultState()
        store.clearTransactions()
        store.disableDialogs = true
        let third = try XCTUnwrap(environment["AGENTTERM_THIRD_PAIR_URL"].flatMap(URL.init(string:)))
        app.openPairingLink(third)
        let buy = app.buttons["pro-buy"]
        XCTAssertTrue(buy.waitForExistence(timeout: 20), "a third computer did not bring up the offer of Pro, or it has no prices")
        XCTAssertTrue(buy.label.contains("29.99"), buy.label)
        capture("pro-offer")
        app.buttons["pro-close"].tap()
        XCTAssertTrue(buy.waitForNonExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Third Mac"].exists, "a third computer paired without Pro")
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        header.tap()
        XCTAssertTrue(buy.waitForExistence(timeout: 20), "the button over the sessions did not bring up the offer")
        app.buttons["pro-lifetime"].tap()
        XCTAssertTrue(buy.label.contains("59.99 once"), buy.label)
        app.buttons["pro-yearly"].tap()
        buy.tap()
        XCTAssertTrue(buy.waitForNonExistence(timeout: 20), "the offer stayed after the purchase")
        app.openPairingLink(third)
        XCTAssertTrue(app.buttons["Third Mac"].waitForExistence(timeout: 15), "the third computer did not pair with Pro")
        XCTAssertTrue(app.buttons["Second Mac"].exists && app.buttons["First Mac"].exists, "the others are gone")
        changePlan(app, header: header, buy: buy)
        forgetTheThird(app)
    }

    /// HOME-8: no web page was opened since the app started, so nothing of
    /// WebKit ran before what its pages kept is deleted: the app ended there.
    private func forgetTheThird(_ app: XCUIApplication) {
        app.tab("Settings").tap()
        let row = app.buttons.matching(identifier: "settings-computer").matching(NSPredicate(format: "label BEGINSWITH 'Third Mac'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Settings does not list the third computer")
        row.tap()
        let forget = app.buttons["forget-computer"]
        XCTAssertTrue(forget.waitForExistence(timeout: 10), "the computer did not open")
        app.scrollDown(to: forget)
        forget.tap()
        let confirm = app.buttons["Forget"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "nothing asks before a computer is forgotten")
        confirm.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 10), "the computer is still listed")
        XCTAssertFalse(app.wait(for: .notRunning, timeout: 5), "the app ended as a computer was forgotten")
        app.tab("Sessions").tap()
        XCTAssertTrue(app.buttons["Second Mac"].waitForExistence(timeout: 10) && app.buttons["First Mac"].exists, "the others are gone")
        XCTAssertFalse(app.buttons["Third Mac"].exists, "the computer is still over the sessions")
        capture("pro-third-forgotten")
    }

    /// PRO-5: bought as yearly, changed to monthly, then to Lifetime.
    private func changePlan(_ app: XCUIApplication, header: XCUIElement, buy: XCUIElement) {
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the button of Pro is gone once Pro is bought")
        header.tap()
        let status = app.descendants(matching: .any)["pro-status"].firstMatch
        func says(_ words: String, _ why: String) {
            let said = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", words), object: status)
            XCTAssertEqual(XCTWaiter().wait(for: [said], timeout: 20), .completed, "\(why): \(status.exists ? status.label : "no plan is said")")
        }
        says("You have Yearly. It renews on", "the plan bought is not said")
        XCTAssertTrue(app.buttons["pro-manage"].exists, "no way to the subscription")
        XCTAssertFalse(buy.exists, "the plan it has is offered again")
        capture("pro-plan-yearly")
        app.buttons["pro-monthly"].tap()
        XCTAssertTrue(buy.waitForExistence(timeout: 5))
        XCTAssertTrue(buy.label.contains("Change to Monthly for") && buy.label.contains("4.99"), buy.label)
        capture("pro-change-monthly")
        buy.tap()
        says("then Monthly", "the change to monthly is not said")
        capture("pro-plan-monthly-next")
        app.buttons["pro-lifetime"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["pro-lifetime-note"].firstMatch.waitForExistence(timeout: 5), "nothing says that Lifetime leaves the subscription")
        capture("pro-change-lifetime")
        buy.tap()
        says("You have Lifetime", "Lifetime is not said")
        XCTAssertFalse(app.buttons["pro-monthly"].exists, "there is still a plan to change to")
        capture("pro-plan-lifetime")
        app.buttons["pro-close"].tap()
        XCTAssertTrue(header.waitForExistence(timeout: 10))
    }

    /// SIRI-3, once the stand-in Claude Code asks (scripts/test/test-ios.sh).
    /// A stand-in Claude Code that asks its question, and the app not running.
    private func leaveAnAgentThatAsks(_ app: XCUIApplication) {
        app.startSession("Start Claude Code")
        XCTAssertTrue(app.buttons["compose-answer-button"].waitForExistence(timeout: 40), "the stand-in asked nothing")
        app.terminate()
    }

    private func askSiri(_ app: XCUIApplication) throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("the intents are run by a framework of iOS 27") }
        leaveAnAgentThatAsks(app)
        let done = expectation(description: "the intents ran")
        Task {
            do { try await SiriTests.answerTheAgentThatAsks(app) } catch { XCTFail("\(error)") }
            done.fulfill()
        }
        wait(for: [done], timeout: 120)
        capture("siri-opened")
    }

    /// QUESTION-7 (#382): three questions of one call, each answered where
    /// the last one was. What the agent was given is checked by
    /// scripts/test/test-ios.sh.
    private func answerSeveralQuestions(_ app: XCUIApplication) {
        app.startSession("Start Claude Code")
        let heading = app.staticTexts["question-heading"], question = app.staticTexts["compose-question"]
        func asks(_ number: String, _ words: String) {
            let told = NSPredicate(format: "label BEGINSWITH %@", number)
            wait(for: [expectation(for: told, evaluatedWith: heading)], timeout: 20)
            XCTAssertEqual(question.label, words)
        }
        asks("Question 1 of 3", "Which color?")
        XCTAssertFalse(app.buttons["compose-send-several"].exists, "one choice is sent when it is touched")
        capture("question-1")
        app.buttons["compose-choice-2"].tap()

        asks("Question 2 of 3", "Which toppings do you want on the pizza that is ordered for the whole team?")
        let next = app.buttons["compose-send-several"]
        XCTAssertEqual(next.label, "Next")
        XCTAssertFalse(next.isEnabled, "nothing is ticked")
        for index in [0, 1, 2, 1] { app.buttons["compose-choice-\(index)"].tap() }
        XCTAssertTrue(app.buttons["compose-choice-0"].isSelected, "what is ticked does not say so")
        XCTAssertFalse(app.buttons["compose-choice-1"].isSelected, "touched again, it is not unticked")
        capture("question-2")
        let own = app.descendants(matching: .any)["compose-answer"].firstMatch
        own.tap()
        own.typeText("Basil")
        // Long enough for the session to have another size, had it got one.
        _ = heading.waitForNonExistence(timeout: 2)
        capture("question-2-typing")
        next.tap()

        asks("Question 3 of 3", "Which size?")
        capture("question-3")
        app.buttons["compose-choice-1"].tap()
        XCTAssertTrue(heading.waitForNonExistence(timeout: 15), "all are answered, and the place to answer stayed")
        XCTAssertTrue(app.descendants(matching: .any)["compose"].firstMatch.waitForExistence(timeout: 5), "the prompt did not come back")
        capture("question-done")
    }

    private func answerWhileWritingAPrompt(_ app: XCUIApplication, compose: XCUIElement) {
        app.startSession("Start Claude Code")
        XCTAssertTrue(compose.waitForExistence(timeout: 10), "the Claude Code session did not open")
        let prompt = "add tests for the JSON parser first"
        compose.tap()
        compose.typeText(prompt)
        // The stand-in asks a few seconds after it starts (scripts/test/test-ios.sh).
        let answerButton = app.buttons["compose-answer-button"]
        XCTAssertTrue(answerButton.waitForExistence(timeout: 30), "no button to answer the agent with")
        capture("21-asks-while-writing")
        app.buttons["Send"].tap()
        let held = app.staticTexts["compose-held"]
        XCTAssertTrue(held.waitForExistence(timeout: 5), "Send in the prompt did not say why it was not sent")
        XCTAssertTrue(held.label.contains("waiting for an answer"), held.label)
        XCTAssertEqual(compose.value as? String, prompt, "the prompt was not kept")
        capture("22-prompt-held")

        // The place to answer: the question, its choices, a field of its own.
        answerButton.tap()
        let question = app.staticTexts["compose-question"]
        XCTAssertTrue(question.waitForExistence(timeout: 5), "the place to answer does not show the question")
        XCTAssertTrue(question.label.contains("Which parser"), question.label)
        XCTAssertFalse(compose.exists, "the prompt's field is shown with the answer's")
        let answer = app.descendants(matching: .any)["compose-answer"].firstMatch
        XCTAssertTrue(answer.exists, "no field to answer in")
        answer.tap()
        answer.typeText("not this one")
        // Back and forth: each keeps its own text.
        app.buttons["compose-prompt-button"].tap()
        XCTAssertTrue(compose.waitForExistence(timeout: 5), "the prompt did not come back")
        XCTAssertEqual(compose.value as? String, prompt, "the prompt was lost while answering")
        answerButton.tap()
        XCTAssertTrue(answer.waitForExistence(timeout: 5), "the answer did not come back")
        XCTAssertEqual(answer.value as? String, "not this one", "the answer was lost while the prompt was shown")
        capture("23-answer")
        let choice = app.buttons["compose-choice-1"]
        XCTAssertTrue(choice.exists, "the question's choices are not offered")
        XCTAssertEqual(choice.label, "The JSON parser")
        choice.tap()

        // Answered, the stand-in is done: the prompt is back, as it was.
        XCTAssertTrue(answerButton.waitForNonExistence(timeout: 15), "the agent no longer asks, and the button stayed")
        XCTAssertTrue(compose.waitForExistence(timeout: 5))
        XCTAssertEqual(compose.value as? String, prompt, "the prompt was lost")
        XCTAssertFalse(held.exists, "the held line stayed once the agent no longer asks")
        capture("24-prompt-back")
        app.buttons["Send"].tap()
        XCTAssertTrue(compose.waitForExistence(timeout: 5))
        let sent = NSPredicate(format: "value == nil OR value == '' OR value == 'Message'")
        wait(for: [expectation(for: sent, evaluatedWith: compose)], timeout: 5)
    }

    /// IOS-9 (#87): why an agent's state is not known is read on the phone
    /// too. A stand-in Antigravity, whose session always has a note:
    /// touched, its mark shows the words, and the session does not open.
    /// Starts in the sessions list.
    private func readANote(_ app: XCUIApplication, compose: XCUIElement) {
        app.startSession("Start Antigravity")
        XCTAssertTrue(compose.waitForExistence(timeout: 10), "the Antigravity session did not open")
        app.navigationBars.buttons.firstMatch.tap()
        let mark = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "state-note-")).firstMatch
        XCTAssertTrue(mark.waitForExistence(timeout: 10), "no note on the Antigravity session's row")
        // TAB-6 (#127): an agent's session pinned from here, from the menu
        // of its row; it runs on, for scripts/test/test-ios.sh to find that the
        // host was not told. Its name, on the row of its note's mark: the
        // folder's buttons to start one say it too.
        let names = app.staticTexts.matching(identifier: "Antigravity")
        let name = (0..<names.count).map { names.element(boundBy: $0) }.first { abs($0.frame.midY - mark.frame.midY) < 20 }
        XCTAssertNotNil(name, "the Antigravity session's row has no name")
        if let name { pick("Pin", fromMenuOf: name, in: app) }
        XCTAssertTrue(app.images["Pinned"].waitForExistence(timeout: 10), "the session's row does not say it is pinned")
        capture("17a-before-note")
        mark.tap()
        let note = app.staticTexts["state-note-text"]
        XCTAssertTrue(note.waitForExistence(timeout: 5), "touching the mark did not show the note")
        XCTAssertTrue(note.label.contains("does not say when it waits for permission"), note.label)
        XCTAssertFalse(compose.exists, "touching the mark opened the session")
        capture("17-note")
    }
}

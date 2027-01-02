import XCTest
import notify

/// What the iPhone keeps to write with (saved and recent prompts, the key
/// bar), and App Lock. Each starts in the sessions list.
extension FlowTests {
    private func openPrompts(_ app: XCUIApplication, _ list: String) {
        IdleWaits.skipped {
            app.buttons["compose-add"].tap()
            let entry = app.buttons[list].firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout: 5), "the + does not offer \(list)")
            capture("31-add-menu")
            entry.tap()
        }
        XCTAssertTrue(app.segmentedControls["prompts-kind"].waitForExistence(timeout: 5), "\(list) did not open")
    }

    private func write(_ app: XCUIApplication, name: String, text: String) {
        app.buttons["new-prompt"].tap()
        let field = app.descendants(matching: .any)["prompt-text"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["prompt-save"].isEnabled, "a prompt with nothing in it can be saved")
        field.tap()
        field.typeText(text)
        if !name.isEmpty {
            app.textFields["prompt-name"].tap()
            app.textFields["prompt-name"].typeText(name)
        }
        capture("33-new-prompt")
        app.buttons["prompt-save"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    }

    /// The button of a question, not the one under it that asked it.
    private func confirm(_ name: String, in app: XCUIApplication) {
        let buttons = app.buttons.matching(NSPredicate(format: "label == %@", name))
        wait(for: [expectation(for: NSPredicate(format: "count > 1"), evaluatedWith: buttons)], timeout: 5)
        buttons.allElementsBoundByIndex.last { $0.isHittable }?.tap()
    }

    private func sizes() -> [String] {
        let file = environment["AGENTTERM_SIZES"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
        return file.split(separator: "\n").map(String.init)
    }

    /// IOS-33 to IOS-35 and IOS-37.
    func promptsAndKeys(_ app: XCUIApplication, compose: XCUIElement) {
        app.startSession("Start Claude Code")
        XCTAssertTrue(compose.waitForExistence(timeout: 10), "the Claude Code session did not open")
        keyboardAndUsage(app, compose: compose)

        // Saved: none at first, then two, one of them without a name.
        openPrompts(app, "Saved Prompts")
        XCTAssertTrue(app.staticTexts["No Saved Prompts"].waitForExistence(timeout: 5))
        capture("32-no-prompts")
        write(app, name: "Tests", text: "Run all the tests and fix what fails.")
        write(app, name: "", text: "Plan first.")
        let saved = app.buttons.matching(identifier: "saved-prompt")
        XCTAssertEqual(saved.count, 2)
        XCTAssertTrue(saved.element(boundBy: 1).label.hasPrefix("Plan first."), "a prompt without a name is not called by its first line")
        capture("34-saved-prompts")
        // Picked, each goes after what is written, and nothing is sent.
        saved.element(boundBy: 0).tap()
        XCTAssertTrue(saved.firstMatch.waitForNonExistence(timeout: 5), "the list stays over the terminal")
        XCTAssertEqual(compose.value as? String, "Run all the tests and fix what fails.")
        openPrompts(app, "Saved Prompts")
        saved.element(boundBy: 1).tap()
        let message = "Run all the tests and fix what fails. Plan first."
        XCTAssertTrue(saved.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(compose.value as? String, message)
        capture("35-in-the-field")
        openPrompts(app, "Recent Prompts")
        XCTAssertTrue(app.staticTexts["No Recent Prompts"].waitForExistence(timeout: 5), "a prompt was sent by being picked")
        app.buttons["Cancel"].firstMatch.tap()
        app.buttons["Send"].tap()

        // Recent: what was sent; held, it is saved.
        openPrompts(app, "Recent Prompts")
        let recent = app.buttons.matching(identifier: "recent-prompt")
        XCTAssertTrue(recent.firstMatch.waitForExistence(timeout: 5), "what was sent is not in Recent")
        XCTAssertEqual(recent.firstMatch.label, message)
        capture("36-recent-prompts")
        pick("Save Prompt", fromMenuOf: recent.firstMatch, in: app)
        let text = app.descendants(matching: .any)["prompt-text"].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        XCTAssertEqual(text.value as? String, message)
        app.buttons["prompt-save"].tap()
        XCTAssertTrue(text.waitForNonExistence(timeout: 5))
        app.segmentedControls["prompts-kind"].buttons["Saved"].tap()
        XCTAssertTrue(saved.element(boundBy: 2).waitForExistence(timeout: 5), "the recent prompt was not saved")

        // Changed, moved and deleted.
        app.buttons["prompts-edit"].tap()
        capture("37-edit-prompts")
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
        XCTAssertEqual(handles.count, 3, "no handles to drag the prompts by")
        handles.element(boundBy: 2).press(forDuration: 0.6, thenDragTo: handles.element(boundBy: 0))
        sleep(1)
        XCTAssertTrue(saved.element(boundBy: 0).label.contains(message), "not moved: \(saved.allElementsBoundByIndex.map(\.label))")
        saved.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Edit Prompt"].waitForExistence(timeout: 5), "a prompt is not changed by touching it")
        capture("38-edit-prompt")
        app.buttons["prompt-delete"].tap()
        confirm("Delete Prompt", in: app)
        XCTAssertTrue(text.waitForNonExistence(timeout: 5))
        XCTAssertEqual(saved.count, 2)
        app.buttons["prompts-edit"].tap()
        saved.element(boundBy: 1).swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        wait(for: [expectation(for: NSPredicate(format: "count == 1"), evaluatedWith: saved)], timeout: 5)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(saved.firstMatch.waitForNonExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()

        // The same lists in Settings.
        app.openSettings("prompts")
        XCTAssertTrue(saved.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(saved.firstMatch.label.hasPrefix("Tests"), saved.firstMatch.label)
        app.segmentedControls["prompts-kind"].buttons["Recent"].tap()
        XCTAssertTrue(recent.firstMatch.waitForExistence(timeout: 5))
        app.buttons["prompts-edit"].tap()
        app.buttons["prompts-delete-all"].tap()
        confirm("Delete All Recent Prompts", in: app)
        XCTAssertTrue(app.staticTexts["No Recent Prompts"].waitForExistence(timeout: 5))
        app.leaveSettings()
        arrangeTheKeys(app, compose: compose)
    }

    /// IOS-37: the keyboard takes the usage band's place, and resizes the
    /// terminal once each way.
    private func keyboardAndUsage(_ app: XCUIApplication, compose: XCUIElement) {
        let band = app.descendants(matching: .any)["usage-bar"].firstMatch
        let title = app.descendants(matching: .any)["session-title"].firstMatch
        XCTAssertTrue(band.waitForExistence(timeout: 15), "the session shows no usage")
        XCTAssertTrue(title.label.contains("First Mac"), title.label)
        XCTAssertFalse(title.label.contains("left"), title.label)
        sleep(3)
        capture("30-keyboard-down")
        let before = sizes()
        compose.tap()
        XCTAssertTrue(app.buttons["hide-keyboard"].waitForExistence(timeout: 5))
        XCTAssertFalse(band.exists, "the usage band takes room with the keyboard up")
        XCTAssertTrue(title.label.contains("Week 62% left"), title.label)
        sleep(2)
        capture("30-keyboard-up")
        let up = sizes()
        XCTAssertEqual(up.count, before.count + 1, "the keyboard resized the terminal more than once: \(up.dropFirst(before.count))")
        app.buttons["hide-keyboard"].tap()
        XCTAssertTrue(band.waitForExistence(timeout: 5), "the usage band did not come back")
        XCTAssertFalse(title.label.contains("left"), title.label)
        sleep(2)
        let down = sizes()
        XCTAssertEqual(down.count, up.count + 1, "the terminal was resized more than once: \(down.dropFirst(up.count))")
        XCTAssertEqual(down.last, before.last ?? down.last)
    }

    /// IOS-35: the bar as it is put in Settings is over every keyboard.
    private func arrangeTheKeys(_ app: XCUIApplication, compose: XCUIElement) {
        app.openSettings("key-bar")
        let keys = app.descendants(matching: .any).matching(identifier: "bar-key")
        XCTAssertTrue(keys.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["key-bar-reset"].isEnabled)
        capture("39-key-bar")
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
        handles.element(boundBy: 3).press(forDuration: 0.6, thenDragTo: handles.element(boundBy: 0))
        wait(for: [expectation(for: NSPredicate(format: "label CONTAINS 'Control C'"), evaluatedWith: keys.element(boundBy: 0))], timeout: 5)
        // iOS's own minus has no name to be found by.
        let second = app.cells.containing(.any, identifier: "bar-key").element(boundBy: 1)
        second.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 30, dy: 0)).tap()
        let delete = app.buttons["Delete"].firstMatch
        if delete.waitForExistence(timeout: 2) { delete.tap() }
        let more = app.buttons["add-key-Control O"]
        app.scrollDown(to: more)
        more.tap()
        let other = app.buttons["add-combination"]
        app.scrollDown(to: other)
        XCTAssertTrue(app.buttons["add-key-Escape"].waitForExistence(timeout: 5), "a key taken out of the bar is not offered again")
        // Added, it takes its place as a row that can be moved.
        XCTAssertTrue(app.buttons["Reorder Control O"].waitForExistence(timeout: 5))
        capture("40-more-keys")
        other.tap()
        app.segmentedControls["combination-held"].buttons["Option"].tap()
        app.pickerWheels.firstMatch.adjust(toPickerWheelValue: "T")
        sleep(1)
        capture("41-combination")
        app.buttons["combination-add"].tap()
        XCTAssertTrue(app.buttons["combination-add"].waitForNonExistence(timeout: 5))
        app.leaveSettings()
        // Kept when the app is closed.
        app.terminate()
        app.launch()
        app.openASession()
        XCTAssertTrue(compose.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["key-Option T"].waitForExistence(timeout: 5), "the key combination is not in the bar")
        XCTAssertTrue(app.buttons["key-Control O"].exists)
        XCTAssertFalse(app.buttons["key-Escape"].exists, "a key taken out is still in the bar")
        XCTAssertLessThan(app.buttons["key-Control C"].frame.minX, app.buttons["key-Tab"].frame.minX)
        capture("42-own-bar")
        app.navigationBars.buttons.firstMatch.tap()
        app.openSettings("key-bar")
        app.buttons["key-bar-reset"].tap()
        XCTAssertTrue(app.buttons["key-bar-reset"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["key-bar-reset"].isEnabled)
        XCTAssertTrue(keys.firstMatch.label.contains("Escape"), keys.firstMatch.label)
    }

    // MARK: App Lock

    private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    /// A face the simulator's Face ID knows, or does not.
    private func face(isKnown: Bool) {
        sleep(1)
        notify_post(isKnown ? "com.apple.BiometricKit_Sim.pearl.match" : "com.apple.BiometricKit_Sim.pearl.nomatch")
    }

    /// The switch itself: the middle of its row does nothing.
    private func flip(_ lock: XCUIElement) {
        let itself = lock.switches.firstMatch
        (itself.exists ? itself : lock).tap()
    }

    /// IOS-36: turned on with Face ID, the app is locked each time it was
    /// left; an answer given in a notification goes once it is opened.
    func lockTheApp(_ app: XCUIApplication, compose: XCUIElement) {
        var enrolled: Int32 = 0
        notify_register_check("com.apple.BiometricKit.enrollmentChanged", &enrolled)
        notify_set_state(enrolled, 1)
        notify_post("com.apple.BiometricKit.enrollmentChanged")

        app.startSession("Start Claude Code")
        XCTAssertTrue(compose.waitForExistence(timeout: 10))
        app.openSettingsFromASession("app-lock")
        let lock = app.switches["app-lock"].firstMatch
        XCTAssertTrue(lock.waitForExistence(timeout: 5))
        XCTAssertEqual(lock.value as? String, "0", "the lock is on before anyone turned it on")
        capture("43-app-lock")
        flip(lock)
        let allow = springboard.alerts.buttons["OK"].firstMatch
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        face(isKnown: true)
        wait(for: [expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: lock)], timeout: 10)

        // Left and opened again: locked, whatever face looks at it.
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        let unlock = app.buttons["unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 5), "the app opens without asking")
        XCTAssertFalse(lock.exists, "what the app shows can be read behind the lock")
        capture("44-locked")
        face(isKnown: false)
        sleep(1)
        XCTAssertTrue(unlock.exists, "another face opened it")
        capture("45-not-known")
        let cancel = springboard.buttons["Cancel"].firstMatch
        if cancel.waitForExistence(timeout: 3) { cancel.tap() }
        XCTAssertTrue(unlock.waitForExistence(timeout: 5))
        unlock.tap()
        face(isKnown: true)
        XCTAssertTrue(unlock.waitForNonExistence(timeout: 10), "a known face does not open it")
        XCTAssertTrue(lock.waitForExistence(timeout: 5), "the app is not where it was left")

        // The stand-in asks. A computer tells an app that is away through
        // Apple, which the simulator has not: so it asks while the app is in
        // front, and is answered once it was left.
        let notice = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'parser'")).firstMatch
        let came = notice.waitForExistence(timeout: 60)
        XCTAssertTrue(came, "no notification of the question")
        XCUIDevice.shared.press(.home)
        sleep(1)
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0))
        top.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.8)))
        XCTAssertTrue(notice.waitForExistence(timeout: 10), "the notification went with the app")
        sleep(1)
        capture("46-notification")
        let choice = springboard.descendants(matching: .any).matching(NSPredicate(format: "label == 'The JSON parser'")).firstMatch
        // Notification Center takes no long press from a test; its View does
        // the same.
        notice.swipeLeft(velocity: .slow)
        let view = springboard.buttons["View"].firstMatch
        XCTAssertTrue(view.waitForExistence(timeout: 5))
        view.tap()
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "the notification has no buttons")
        capture("46-its-buttons")
        choice.tap()
        XCTAssertTrue(unlock.waitForExistence(timeout: 10), "the answer did not open the app to ask")
        capture("47-answer-held")
        face(isKnown: true)
        XCTAssertTrue(unlock.waitForNonExistence(timeout: 10))

        // Turned off again, by who can unlock it.
        XCTAssertTrue(lock.waitForExistence(timeout: 5))
        flip(lock)
        face(isKnown: true)
        wait(for: [expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: lock)], timeout: 10)
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        XCTAssertTrue(lock.waitForExistence(timeout: 5))
        XCTAssertFalse(unlock.exists)
        sleep(2)
    }
}

extension XCUIApplication {
    /// The first session of the list, its terminal.
    fileprivate func openASession() {
        let row = staticTexts["Claude Code"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the session is not listed")
        row.tap()
    }

    fileprivate func openSettingsFromASession(_ part: String) {
        navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(buttons["new-session"].waitForExistence(timeout: 10))
        openSettings(part)
    }
}

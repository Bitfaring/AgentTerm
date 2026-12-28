import AgentTermProtocol
import XCTest

/// What the Mac app and another device share through the host: the folders,
/// the sessions, and the settings that are the host's.
final class SharedSettingsTests: MacUITestCase {
    private func openSettings(_ pane: String) {
        app.menu(["AgentTermMacUITest", "Settings…"])
        app.press(.id("settings-\(pane.lowercased())"))
    }

    /// TEL-3 (#48): at its first launch a build that reports shows what it
    /// may send, a switch for each kind, both on; answered with one turned
    /// off, Settings says the same, and the screen does not come again.
    func testTheFirstLaunchScreenAsksOnceWithBothSwitchesOn() throws {
        // As a build with a reporting service starts, with nothing behind
        // it, and its answer kept in preferences of this test's own.
        appEnvironment["AGENTTERM_REPORTING_PREVIEW"] = "agentterm-ui-test-\(UUID().uuidString)"
        try relaunchApp()
        // The onboarding shows for it, whatever else (#48): its Reports step.
        app.wait(for: .id("onboarding"), timeout: 15)
        app.press(.id("onboarding-step-1"))
        app.wait(for: .id("reporting-choices"), timeout: 15)
        app.wait(for: .text("What AgentTerm May Send to Its Developer"))
        wait("both switches on") { self.app.first(.id("reporting-crash"))?.value == "1" && self.app.first(.id("reporting-usage"))?.value == "1" }
        shot("tel-3-screen")
        app.press(.id("reporting-usage"))
        wait("usage statistics off") { self.app.first(.id("reporting-usage"))?.value == "0" }
        app.press(.id("onboarding-next"))
        app.waitGone(.id("reporting-choices"))
        app.press(.id("onboarding-skip"))
        app.waitGone(.id("onboarding"))

        openSettings("Privacy")
        app.wait(for: .id("privacy-crash"))
        XCTAssertEqual(app.first(.id("privacy-crash"))?.value, "1")
        XCTAssertEqual(app.first(.id("privacy-usage"))?.value, "0")

        // Answered: not asked again.
        try relaunchApp()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertFalse(app.exists(.id("onboarding")), "the onboarding came again, the question answered")
    }

    /// SET-1: Settings opens on General each time, not on the pane it was left on.
    func testSettingsOpensOnGeneral() throws {
        openSettings("Privacy")
        app.wait(for: .containing("Send crash reports"))
        app.press(.id("place-sessions"))
        app.waitGone(.containing("Send crash reports"))
        app.menu(["AgentTermMacUITest", "Settings…"])
        app.wait(for: .id("menu-bar"))
        XCTAssertFalse(app.exists(.containing("Send crash reports")))
    }

    func testKeepAwakeIsTheSameOnBothDevices() throws {
        let phone = try device()
        openSettings("General")
        let toggle = MacDriver.Query.id("keep-awake")
        app.wait(for: toggle)
        XCTAssertEqual(phone.keepAwake, false)
        // AWAKE-2: switched on here, the phone is told.
        app.press(toggle)
        wait("the phone to hear it is on") { phone.keepAwake == true }
        // Switched off on the phone, it is off here.
        phone.send(.setKeepAwake(false))
        wait("the switch to go off here") { self.app.first(toggle)?.value == "0" }
    }

    func testFoldersAndSessionsOfAnotherDeviceShowHere() throws {
        let phone = try device()
        // WIN-1: a folder the phone adds is in the Mac's list.
        let demo = home.appendingPathComponent("Projects/demo").path
        phone.send(.addFolder(path: demo))
        app.wait(for: .text("demo, folder"), timeout: 15)
        // SES-6, NAME-3: a session the phone starts shows here, under its folder.
        phone.send(.create(CreateRequest(command: "codex", cwd: demo, title: "Codex", size: .default)))
        app.wait(for: .containing("Codex"), timeout: 15)
        wait("the session listed") { phone.sessions.count == 1 }
        // SES-10: ended on the phone, it is gone here.
        phone.send(.kill(session: phone.sessions[0].id))
        wait("the session to end") { phone.sessions.isEmpty }
        // WIN-1: removed on the phone, the folder is gone here.
        phone.send(.removeFolder(path: demo))
        app.waitGone(.text("demo, folder"), timeout: 15)
    }
}

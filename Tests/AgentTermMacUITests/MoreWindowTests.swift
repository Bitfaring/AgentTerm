import AgentTermClient
import AgentTermProtocol
import XCTest

/// The rest of the Mac window: sessions outside the listed folders, closing
/// many tabs, the Settings panes and pairing.
final class MoreWindowTests: MacUITestCase {
    func testASessionOutsideTheListedFoldersIsUnderOther() throws {
        let phone = try device()
        // WIN-2: started in a folder that is not on the list.
        phone.send(.create(CreateRequest(command: nil, cwd: home.appendingPathComponent("Projects/demo").path, title: "elsewhere", size: .default)))
        wait("the session") { phone.sessions.count == 1 }
        app.wait(for: .text("OTHER"), timeout: 15)
        app.wait(for: .id("session-\(phone.sessions[0].id)"))
    }

    func testClosingTheOtherTabsAsksAndSparesAPinnedOne() throws {
        let phone = try device()
        app.menu(["File", "New Shell"])
        app.menu(["File", "New Claude Code"])
        app.menu(["File", "New Codex"])
        wait("three sessions") { phone.sessions.count == 3 }
        let shell = try XCTUnwrap(phone.sessions.first { $0.title != "Claude Code" && $0.title != "Codex" })
        let claude = try XCTUnwrap(phone.sessions.first { $0.title == "Claude Code" })
        let codex = try XCTUnwrap(phone.sessions.first { $0.title == "Codex" })
        app.press(.id("session-\(shell.id)"))
        app.menu(["Tab", "Pin Tab"])
        wait("the pin") { phone.tabLayout?.pinned.contains(shell.layoutID) ?? false }
        // TAB-4: every tab but Claude Code's. It asks, since a session would end, and nothing ends before the answer.
        app.perform("Close Other Tabs", on: .id("tab-\(claude.id)"))
        app.wait(for: .button("End Sessions and Close"))
        XCTAssertEqual(phone.sessions.count, 3, "sessions ended before the question was answered")
        app.press(.button("End Sessions and Close"))
        // The one kept and the pinned one stay; the third is ended.
        wait("the other session to end") { !phone.sessions.contains { $0.id == codex.id } }
        XCTAssertEqual(Set(phone.sessions.map(\.id)), [shell.id, claude.id], "a pinned tab was closed with the others")
    }

    /// WIN-7 (#372): the window and its terminals are AppKit's. SwiftUI,
    /// which holds megabytes from its first view on, is there while Settings
    /// or a sheet is, and its views go with them.
    func testSwiftUIIsOnlyThereWithSettings() throws {
        func hosted() -> [String] { app.nodes().filter { MacDriver.string($0.element, kAXSubroleAttribute) == "AXHostingView" }.map(\.summary) }
        XCTAssertEqual(hosted(), [], "the empty window has a SwiftUI view")
        app.menu(["File", "New Shell"])
        app.wait(for: .id("terminal-view"))
        app.press(.id("split-right"))
        app.wait(for: .containing("Divider"))
        XCTAssertEqual(hosted(), [], "a window with terminals has a SwiftUI view")
        app.menu(["AgentTermMacUITest", "Settings…"])
        app.wait(for: .id("settings-permissions"))
        // What this looks for is there to be found.
        XCTAssertNotEqual(hosted(), [], "no SwiftUI view is found where there is one")
        app.press(.id("place-sessions"))
        app.waitGone(.id("settings-permissions"))
        XCTAssertEqual(hosted(), [], "Settings left a SwiftUI view behind")
    }

    func testSettingsListThePermissionsAgentsNeed() throws {
        // PERM-1.
        app.menu(["AgentTermMacUITest", "Settings…"])
        app.press(.id("settings-permissions"))
        // Named as this macOS names its pane.
        let appControl: String
        if #available(macOS 27.3, *) {
            appControl = "System & App Protection Override"
        } else if #available(macOS 27.0, *) {
            appControl = "Device Control and Data Access"
        } else {
            appControl = "Accessibility"
        }
        var permissions = [appControl, "Screen & System Audio Recording", "Automation", "Full Disk Access", "Microphone", "Camera"]
        if #available(macOS 27.3, *) { permissions.append("Files & Folders") }
        for permission in permissions {
            // Each says what it is, whether it is allowed, and what it is for.
            app.wait(for: .containing(permission + ", "))
        }
    }

    /// PAIR-11 (#308): a paired device is removed only once that is
    /// confirmed: Cancel keeps it; Remove takes it away.
    func testRemovingADeviceAsksFirst() throws {
        let link = pairingLink(state: state, port: port, name: "This Mac")
        let info = try XCTUnwrap(URL(string: link).flatMap(PairingInfo.init(url:)), "not a pairing link: \(link.isEmpty ? "nothing" : "a link")")
        let phone = AgentTermConnection(host: "127.0.0.1", port: port, credential: .pairingCode(info.code), clientName: "Test iPhone", kind: .iphone)
        var paired = false
        phone.onMessage = { if case .paired = $0 { paired = true } }
        phone.connect()
        clients.append(phone)
        wait("the phone to pair") { paired }

        app.press(.button("Pair Device"))
        app.wait(for: .text("Test iPhone"), timeout: 10)
        app.press(.button("Remove…"))
        app.wait(for: .containing(DeleteWords.deviceTitle("Test iPhone")), timeout: 5)
        shot("remove-asked")
        app.press(.button("Cancel"))
        app.waitGone(.containing(DeleteWords.deviceTitle("Test iPhone")), timeout: 5)
        XCTAssertTrue(app.exists(.text("Test iPhone")), "the device was removed without being confirmed")

        app.press(.button("Remove…"))
        app.press(.button(DeleteWords.removeDevice), timeout: 5)
        app.waitGone(.text("Test iPhone"), timeout: 10)
    }

    func testThePairingWindowShowsACodeOrWhatIsMissing() throws {
        // PAIR-4: a code when Tailscale is ready on this Mac, else what is missing.
        app.press(.button("Pair Device"))
        app.wait(for: .text("Pair a Device"))
        wait("a code, or what Tailscale is missing", timeout: 20) {
            self.app.exists(.containing("This code works once")) || self.app.exists(.containing("Tailscale"))
        }
    }
}

/// PAIR-14: one code for every way, and a switch for each. ::1 stands in for
/// this Mac's address on the local network, so that nothing listens on the
/// real one.
final class PairingWaysTests: MacUITestCase {
    override func setUpWithError() throws {
        hostEnvironment["AGENTTERM_LOCAL_ADDRESS"] = "::1"
        try super.setUpWithError()
    }

    func testOneCodeIsThereAtOnceAndEachWayCanBeTurnedOff() throws {
        app.press(.button("Pair Device"))
        app.wait(for: .text("Pair a Device"))
        app.wait(for: .containing("This code works once"), timeout: 10)
        for way in RemoteWay.allCases { app.wait(for: .id("pairing-way-\(way.rawValue)")) }
        app.wait(for: .containing("On the same Wi-Fi or wired network"))
        shot("pairing-ways")

        app.press(.id("pairing-way-local"))
        app.wait(for: .text("Off"), timeout: 10)
        app.waitGone(.containing("On the same network nothing else is needed"))
        // Every way off: a code would pair nothing, so there is none.
        app.press(.id("pairing-way-tailscale"))
        app.wait(for: .text("No device can reach this Mac now"), timeout: 10)
        XCTAssertFalse(app.exists(.containing("This code works once")), "a code with every way off")
        shot("pairing-none")

        app.press(.id("pairing-way-local"))
        app.wait(for: .containing("This code works once"), timeout: 10)
    }

    /// PAIR-16: with a code on show and many devices paired, the sheet still
    /// ends on the screen, its Done with it, and what does not fit scrolls.
    func testThePairingSheetStaysOnTheScreen() throws {
        for number in 1...8 {
            let info = try XCTUnwrap(URL(string: pairingLink(state: state, port: port, name: "This Mac")).flatMap(PairingInfo.init(url:)))
            let phone = AgentTermConnection(host: "127.0.0.1", port: port, credential: .pairingCode(info.code), clientName: "Test iPhone \(number)", kind: .iphone)
            var paired = false
            phone.onMessage = { if case .paired = $0 { paired = true } }
            phone.connect()
            clients.append(phone)
            wait("phone \(number) to pair") { paired }
        }
        app.press(.button("Pair Device"))
        app.wait(for: .containing("This code works once"), timeout: 10)
        app.wait(for: .text("Test iPhone 8"))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shot("pairing-many")
        // Accessibility counts from the top of the first screen.
        let first = try XCTUnwrap(NSScreen.screens.first)
        let window = try XCTUnwrap(app.frame(of: .id("mac-switcher")))
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: window.midX, y: first.frame.height - window.midY)) } ?? first
        let lowest = first.frame.height - screen.visibleFrame.minY
        let done = try XCTUnwrap(app.frame(of: .button("Done")))
        XCTAssertLessThanOrEqual(done.maxY, lowest, "Done is under the edge of the screen")
        let list = try XCTUnwrap(app.frame(of: .id("pairing-content")))
        XCTAssertLessThanOrEqual(list.maxY, done.minY, "what scrolls goes under Done")
    }
}

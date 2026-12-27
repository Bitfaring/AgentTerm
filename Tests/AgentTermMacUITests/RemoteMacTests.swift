import AgentTermProtocol
import XCTest

/// Using another Mac from this one: a second host stands in for it.
final class RemoteMacTests: MacUITestCase {
    private var otherState: URL!
    private var otherHome: URL!
    private var otherProject: URL!
    private var otherPort: UInt16 = 0

    private func startOtherMac() throws {
        otherState = root.appendingPathComponent("other/state")
        otherHome = root.appendingPathComponent("other/home")
        otherProject = root.appendingPathComponent("other/work")
        for folder in [otherState!, otherHome!, otherProject!] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: otherHome.appendingPathComponent("Sites/blog"), withIntermediateDirectories: true)
        try JSONEncoder().encode([otherProject.path]).write(to: otherState.appendingPathComponent("folders.json"))
        otherPort = port + 200
        try startHost(state: otherState, home: otherHome, port: otherPort)
    }

    /// Pairs with the other Mac.
    private func pair() {
        let link = pairingLink(state: otherState, port: otherPort, name: "Other Mac")
        XCTAssertFalse(link.isEmpty, "the other host gave no pairing link")
        app.press(.id("mac-switcher"))
        app.press(.button("Pair with Another Mac…"), menus: true)
        app.write(link, into: .id("pair-mac-link"), confirm: true)
        wait("the other Mac to be on screen", timeout: 20) { self.app.first(.id("mac-switcher"))?.value == "Other Mac" }
    }

    private func switchTo(_ name: String) {
        app.press(.id("mac-switcher"))
        app.press(.button(name), menus: true)
        wait("\(name) to be on screen", timeout: 20) { self.app.first(.id("mac-switcher"))?.value == name }
    }

    func testPairingShowsTheOtherMacsFolders() throws {
        try startOtherMac()
        // REMOTE-1.
        pair()
        // REMOTE-2: its folder, not this Mac's.
        app.wait(for: .text("work, folder"), timeout: 15)
        XCTAssertFalse(app.exists(.text("project, folder")), "this Mac's folder is listed under the other Mac")
        // REMOTE-7: what only this Mac can do is not offered.
        XCTAssertFalse(app.exists(.button("Pair Device")))
    }

    func testSessionsFoldersAndComingBackToTheOtherMac() throws {
        try startOtherMac()
        let otherDevice = try device("observer", state: otherState, port: otherPort)
        pair()
        app.wait(for: .text("work, folder"), timeout: 15)
        // A session started here runs on the other Mac.
        app.press(.button("Shell"))
        wait("a session on the other Mac") { otherDevice.sessions.count == 1 }
        XCTAssertEqual(otherDevice.sessions.first?.cwd, otherProject.path)

        // REMOTE-4: a folder of the other Mac, picked from what its host lists.
        app.press(.button("Add"))
        app.wait(for: .containing("Add a Folder on Other Mac"))
        app.press(.button("Sites"), timeout: 15)
        app.press(.button("blog"), timeout: 15)
        app.press(.id("add-remote-folder"))
        wait("the folder on the other Mac's list") { otherDevice.folders.contains { $0.hasSuffix("/Sites/blog") } }
        app.wait(for: .text("blog, folder"), timeout: 15)

        // REMOTE-5: this Mac again, with its own folder, and back: the session is still there.
        switchTo("This Mac")
        app.wait(for: .text("project, folder"), timeout: 15)
        XCTAssertFalse(app.exists(.text("work, folder")))
        switchTo("Other Mac")
        app.wait(for: .text("work, folder"), timeout: 15)
        XCTAssertEqual(otherDevice.sessions.count, 1, "leaving the other Mac ended its session")

        // REMOTE-6: the app comes back to the Mac that was on screen.
        try relaunchApp()
        wait("the other Mac after reopening", timeout: 20) { self.app.first(.id("mac-switcher"))?.value == "Other Mac" }
        app.wait(for: .text("work, folder"), timeout: 15)

        // REMOTE-8: the other Mac removes this one: it is forgotten here, with a word why.
        let devices = otherDevice.last { message -> [DeviceInfo]? in if case .devices(let list) = message { return list } else { return nil } } ?? []
        let this = try XCTUnwrap(devices.first, "the other Mac does not list this one as paired")
        otherDevice.send(.revokeDevice(id: this.id))
        app.wait(for: .containing("removed this Mac from its paired devices"), timeout: 20)
        wait("this Mac to be on screen again", timeout: 20) { self.app.first(.id("mac-switcher"))?.value == "This Mac" }
    }

    /// REMOTE-23 (#167): on another Mac, a session a phone uses at a grid
    /// narrower than the pane but taller is shown whole, in the middle, as
    /// on this Mac (SIZE-12): its first row is not cut off.
    func testANarrowButTallDevicesSessionOnTheOtherMacIsShownWhole() throws {
        try startOtherMac()
        let phone = try device("iPhone", state: otherState, port: otherPort)
        pair()
        app.wait(for: .text("work, folder"), timeout: 15)
        app.press(.button("Shell"))
        wait("a session on the other Mac") { phone.sessions.count == 1 }
        let id = phone.sessions[0].id
        let tall = TermSize(cols: 45, rows: 120)
        phone.send(.attach(session: id, size: tall))
        phone.send(.takeControl(session: id, size: tall))
        wait("the phone's size") { phone.size(of: id) == tall }
        app.wait(for: .button("Use This Size"), timeout: 15)
        phone.connection.sendInput(Data("clear; printf FIRST-ROW; tput cup 119 0; printf LAST-ROW\n".utf8), to: id)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot("narrow-tall-device-other-mac")
        XCTAssertEqual(app.first(.id("terminal-view"))?.help, "whole grid in sight")
    }

    /// REMOTE-24 (#167): the case as the owner saw it, on another Mac: an
    /// agent's shell in the lower part of its area, used by a phone at
    /// 45×35, is shown whole, in the middle, as on this Mac (SIZE-14).
    func testAnAgentsShellADeviceUsesOnTheOtherMacIsShownWhole() throws {
        try startOtherMac()
        let phone = try device("iPhone", state: otherState, port: otherPort)
        pair()
        app.wait(for: .text("work, folder"), timeout: 15)
        app.press(.button("Claude Code"))
        wait("the agent on the other Mac") { phone.sessions.contains { $0.agent == "claude" } }
        let agent = try XCTUnwrap(phone.sessions.first { $0.agent == "claude" })
        let shell = try openShell(of: agent, on: phone)
        app.wait(for: .id("agent-shells"), timeout: 15)
        let grid = TermSize(cols: 45, rows: 35)
        phone.send(.attach(session: shell.id, size: grid))
        phone.send(.takeControl(session: shell.id, size: grid))
        wait("the phone's size") { phone.size(of: shell.id) == grid }
        app.wait(for: .containing("In use on iPhone · 45×35"), timeout: 15)
        phone.connection.sendInput(Data("clear; printf FIRST-ROW; tput cup 34 0; printf LAST-ROW\n".utf8), to: shell.id)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot("agent-shell-device-other-mac")
        let nodes = app.nodes()
        let part = try XCTUnwrap(nodes.firstIndex { $0.identifier == "terminal-\(shell.id)" }, "the shell is not shown")
        let terminal = try XCTUnwrap(
            nodes[(part + 1)...].prefix { $0.depth > nodes[part].depth }.first { $0.identifier == "terminal-view" }, "the shell's terminal")
        XCTAssertEqual(terminal.help, "whole grid in sight")
    }

    private func listens(on port: UInt16) -> Bool {
        let find = Process()
        find.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        find.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-t"]
        let pipe = Pipe()
        find.standardOutput = pipe
        find.standardError = FileHandle.nullDevice
        try? find.run()
        let found = pipe.fileHandleForReading.readDataToEndOfFile()
        find.waitUntilExit()
        return !found.isEmpty
    }

    /// REMOTE-16.
    func testThisMacsTabsAreNotArrangedOnTheOtherMac() throws {
        try startOtherMac()
        let phone = try device()
        let otherDevice = try device("observer", state: otherState, port: otherPort)
        app.menu(["File", "New Shell"])
        wait("a session here") { phone.sessions.count == 1 }
        let own = try XCTUnwrap(phone.sessions.first)
        // A shell of the user's is held in the Shells tab of its project
        // (#127): that tab is this Mac's.
        wait("this Mac's host to have its tab") { phone.tabLayout?.order.contains { $0.hasPrefix("h:shells:") } == true }
        let ownOrder = try XCTUnwrap(phone.tabLayout?.order)
        XCTAssertFalse(ownOrder.contains(own.layoutID), "a shell of the user's has a tab of its own: \(ownOrder)")
        pair()
        app.wait(for: .text("work, folder"), timeout: 15)
        app.press(.button("Shell"))
        wait("a session on the other Mac") { otherDevice.sessions.count == 1 }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        // Nothing the other Mac's host was ever told names a tab of this Mac.
        let told = otherDevice.messages.compactMap { message -> TabLayout? in if case .tabLayout(let layout) = message { return layout } else { return nil } }
        XCTAssertFalse(told.contains { !Set($0.order).isDisjoint(with: ownOrder) }, "the other Mac was given this Mac's tabs: \(told.map(\.order))")
        // This Mac's own are as they were.
        switchTo("This Mac")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(phone.tabLayout?.order, ownOrder)
    }

    /// REMOTE-18.
    func testOpeningOnTheOtherMacStillStartsThisMacsHost() throws {
        try startOtherMac()
        pair()
        app.wait(for: .text("work, folder"), timeout: 15)
        // The Mac was restarted: the app opens on the other Mac, and
        // nothing has started this Mac's host.
        try relaunchApp {
            stopWhateverListens(on: port)
            wait("this Mac's host to be gone") { !self.listens(on: self.port) }
        }
        wait("the other Mac after reopening", timeout: 20) { self.app.first(.id("mac-switcher"))?.value == "Other Mac" }
        wait("this Mac's host to be started", timeout: 15) { self.listens(on: self.port) }
        // REMOTE-18, #179: a host the app starts in a test listens on
        // 127.0.0.1 only, as the tests' own hosts do; one left behind by a
        // run stopped in the middle was found on the Tailscale address.
        let addresses = listeningAddresses(on: port)
        XCTAssertTrue(addresses.allSatisfy { $0.hasPrefix("127.0.0.1:") || $0.hasPrefix("[::1]:") }, "the host the app started listens on \(addresses)")
    }

    /// REMOTE-19: the other Mac's host dies and is started again there.
    /// This Mac says so in words, rather than showing an empty list.
    func testWhenTheOtherMacsHostDiesThisMacSaysWhatEnded() throws {
        try startOtherMac()
        let otherDevice = try device("observer", state: otherState, port: otherPort)
        otherDevice.send(.create(CreateRequest(command: "sleep 600", cwd: otherProject.path, title: "deploy")))
        pair()
        app.wait(for: .containing("deploy"), timeout: 15)

        // Killed there, and started again there, as its own app would.
        killHost(on: otherPort)
        try startHost(state: otherState, home: otherHome, port: otherPort)
        app.wait(for: .containing("The host on Other Mac stopped unexpectedly"), timeout: 30)
        app.wait(for: .containing("and was started again"))
        app.wait(for: .containing("Its session ended: deploy"))
        shot("banner")
        app.press(.button("Dismiss"))
        app.waitGone(.containing("host on Other Mac stopped unexpectedly"))
    }
}

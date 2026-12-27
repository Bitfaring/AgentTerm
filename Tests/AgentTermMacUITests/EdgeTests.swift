import AgentTermProtocol
import XCTest

/// A host that is not the app's own.
final class OtherCopysHostTests: MacUITestCase {
    /// The same program from somewhere else: to the app it is the host of
    /// another copy of AgentTerm, an older one for all it knows.
    override var hostExecutable: URL {
        let copy = root.appendingPathComponent("another-copy/agenttermd")
        if !FileManager.default.fileExists(atPath: copy.path) {
            try? FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: products.appendingPathComponent("agenttermd"), to: copy)
        }
        return copy
    }

    func testAHostFromAnotherCopyOfTheAppIsNamedAndCanBeReplaced() throws {
        // HOST-1: the banner names the other host by where it is.
        app.wait(for: .containing("held by the host of another copy"), timeout: 15)
        app.wait(for: .containing("another-copy/agenttermd"))
        // It offers this app's own host, after asking: the sessions of the other end with it.
        app.press(.button("Use This App's Host…"))
        app.press(.button("Restart Host"))
        app.waitGone(.containing("held by the host of another copy"), timeout: 30)
        // Connected again, to a host that is the app's own.
        app.wait(for: .button("Shell"), timeout: 30)
        app.wait(for: .text("project, folder"), timeout: 15)
    }
}

/// HOST-13 (#204): what listens on the app's port is a program that is not
/// an AgentTerm host, a proxy in front of the host (this test runner
/// itself, through its `SlowProxy`).
final class PortInUseTests: MacUITestCase {
    private var proxy: SlowProxy!
    private var proxyPort: UInt16 = 0
    override var appPort: UInt16 { proxyPort }

    override func beforeTheAppStarts() throws {
        proxy = try SlowProxy(to: port, bytesPerSecond: 50_000_000)
        proxyPort = proxy.start()
    }

    override func tearDown() {
        // The app quits first (#203, TEST-9).
        super.tearDown()
        proxy?.stop()
    }

    func testAProgramThatIsNotAHostOnThePortIsNamedAndNotOfferedToBeStopped() throws {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        XCTAssertGreaterThan(proc_pidpath(getpid(), &buffer, UInt32(buffer.count)), 0)
        let program = (String(cString: buffer) as NSString).lastPathComponent
        // Said by name, in the words both apps take theirs from.
        app.wait(for: .containing(PortWords.inUse(port: proxyPort, by: program)), timeout: 15)
        // Not another copy's host, and nothing offers to stop it.
        XCTAssertFalse(app.exists(.containing("held by the host of another copy")))
        XCTAssertFalse(app.exists(.button("Use This App's Host…")))
        XCTAssertFalse(app.exists(.button("Restart Host…")))
        // The app works through it all the same.
        app.wait(for: .button("Shell"), timeout: 15)
        shot("banner")
    }
}

/// A link to the host that is slow, to see what the app shows while it waits.
final class WaitingTests: MacUITestCase {
    private var proxy: SlowProxy!
    private var proxyPort: UInt16 = 0
    override var appPort: UInt16 { proxyPort }

    override func beforeTheAppStarts() throws {
        // A session with thousands of long lines above its screen, which
        // the app is sent when it opens: most of a megabyte.
        let phone = try device()
        let line = "%06g-" + String(repeating: "x", count: 60)
        phone.send(.create(CreateRequest(command: "seq -f '\(line)' 1 12000; sleep 600", cwd: project.path, title: "long", size: .default)))
        wait("the session's output", timeout: 30) { (phone.sessions.first.map { phone.text($0.id).utf8.count } ?? 0) > 600_000 }
        proxy = try SlowProxy(to: port, bytesPerSecond: 20_000)
        proxyPort = proxy.start()
    }

    override func tearDown() {
        // The app quits first: with the proxy gone under it, it started a
        // host of its own on the proxy's port, which outlived the test
        // (#203, TEST-9).
        super.tearDown()
        proxy?.stop()
    }

    func testWhileASessionLoadsTheAppSaysSoAndThenThatItTakesLong() throws {
        // LOAD-1: what is being waited for is said.
        app.wait(for: .containing("Loading the session…"), timeout: 20)
        XCTAssertTrue(app.exists(.id("loading")))
        // LOAD-2: and that it is taking long, once it does.
        app.wait(for: .containing("This is taking longer than usual"), timeout: 20)
        // When it has all arrived, the word goes.
        app.waitGone(.containing("Loading the session…"), timeout: 90)
    }
}

/// REMOTE-36 (#274), the pictures: a host that cannot listen on its
/// Tailscale address (a stand-in, 127.0.0.2, which this Mac does not have)
/// says so in the window's banner and on the pairing sheet.
final class ListenerFailureBannerTests: MacUITestCase {
    override func setUpWithError() throws {
        hostEnvironment["AGENTTERM_TAILSCALE_ADDRESS"] = "127.0.0.2"
        try super.setUpWithError()
    }

    func testAnAddressTheHostCannotListenOnIsSaid() throws {
        app.wait(for: .containing("could not listen on its Tailscale address 127.0.0.2"), timeout: 20)
        shot("listener-failed")
        app.press(.button("Pair Device"))
        app.wait(for: .text("Pair a Device"))
        app.wait(for: .id("pairing-listener-failure"), timeout: 10)
        // Said whole on the sheet as in the banner behind it.
        app.wait("the sheet's warning, whole", timeout: 5) { self.app.all(.containing("Quit what else uses the port there")).count >= 2 }
        shot("listener-failed-pairing")
    }
}

/// HOST-16 (#273) on the screen: a settings file the host cannot read is
/// put aside, and the banner says so, with its name.
final class UnreadableStateTests: MacUITestCase {
    override func makeFixtures() throws {
        try super.makeFixtures()
        // JSON, but not of a shape this build knows.
        try #"{"keepAwake":"of another build"}"#.write(to: state.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
    }

    func testAStateFileTheHostCannotReadIsSaidInTheBanner() throws {
        app.wait(for: .containing("could not read its settings"), timeout: 20)
        shot("unreadable-state")
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.appendingPathComponent("settings.json.unreadable").path), "the file that could not be read was not put aside")
    }
}

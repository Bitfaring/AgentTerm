import AgentTermProtocol
import AppKit
import XCTest

/// PERF-24 (#374): what is opened in the window and closed again goes. The
/// app's own objects are counted with `heap` after a few rounds of opening
/// and closing everything, and again after more: a kind of which each round
/// leaves one is held somewhere. `leaks` then says what nothing holds.
final class LeakTests: MacUITestCase {
    /// What CoreImage keeps, as long as the app runs, of each picture it is
    /// asked to draw: a pairing code's.
    private static let codeSurface = "CI::SurfaceCacheEntry"
    private static let warmUp = 3
    private static let rounds = 6
    /// AGENTTERM_HEAP_DIR: where to put the app's memory after the first
    /// rounds and after the last, with where each part of it was asked for:
    /// `heap -s --diffFrom=<first> <last>`, then `malloc_history`.
    private static let heapFolder = ProcessInfo.processInfo.environment["AGENTTERM_HEAP_DIR"]

    override func setUpWithError() throws {
        if Self.heapFolder != nil { appEnvironment["MallocStackLogging"] = "1" }
        try super.setUpWithError()
    }

    func testNothingStaysOfWhatWasClosed() throws {
        app.wait(for: .text("project, folder"), timeout: 20)
        // The app loses its host, and with it a connection.
        killHost(on: port)
        app.wait(for: .containing("host stopped unexpectedly"), timeout: 20)
        app.press(.button("Dismiss"))
        app.waitGone(.containing("host stopped unexpectedly"))
        let phone = try device("later")
        // The one that stays, in front while the others come and go.
        phone.send(.create(CreateRequest(command: "cat", cwd: project.path, title: "stays")))
        wait("the session that stays") { phone.sessions.count == 1 }
        let stays = try XCTUnwrap(phone.sessions.first?.id)

        try checkNothingStays { try openAndCloseEverything(phone, stays: stays) }
    }

    /// The sheets the first test does not open: pairing with another
    /// computer, the onboarding, how to install an agent, and the folders of
    /// another computer.
    func testNothingStaysOfTheOtherSheets() throws {
        try startOtherMac()
        pair()
        app.wait(for: .text("work, folder"), timeout: 15)
        try checkNothingStays {
            app.press(.button("Add"))
            app.wait(for: .containing("Add a Folder on Other Mac"))
            app.press(.button("Cancel"))
            app.waitGone(.containing("Add a Folder on Other Mac"))

            switchTo("This Mac")
            app.wait(for: .text("project, folder"), timeout: 15)
            app.choose("Pair with Another Computer…", from: .id("mac-switcher")) { app.exists(.id("pair-mac-link")) }
            app.press(.button("Cancel"))
            app.waitGone(.id("pair-mac-link"))

            app.press(.button("Copilot CLI, not installed"))
            app.wait(for: .id("install-docs"))
            app.press(.button("Close"))
            app.waitGone(.id("install-docs"))

            app.press(.id("place-settings"))
            app.press(.id("settings-hooks"))
            app.press(.id("show-onboarding"))
            app.wait(for: .id("onboarding"))
            app.press(.id("onboarding-skip"))
            app.waitGone(.id("onboarding"))
            app.press(.id("place-sessions"))

            switchTo("Other Mac")
            app.wait(for: .text("work, folder"), timeout: 15)
        }
    }

    private func checkNothingStays(after round: () throws -> Void) throws {
        for _ in 0..<Self.warmUp { try round() }
        let before = try ownObjects()
        XCTAssertGreaterThan(before.count, 5, "`heap` named none of the app's kinds")
        for _ in 0..<Self.rounds { try round() }
        let after = try ownObjects()

        let grown = after.filter { $0.value - (before[$0.key] ?? 0) >= Self.rounds }
        XCTAssertEqual(grown.map { "\($0.key): \(before[$0.key] ?? 0) to \($0.value)" }.sorted(), [], "each round leaves some of these")

        let report = run("/usr/bin/leaks", [String(app.pid)])
        XCTAssertTrue(report.contains("leaks for"), "`leaks` did not look: \(report.prefix(300))")
        let own = report.split(separator: "\n").filter { line in line.contains("ROOT") && after.keys.contains { line.contains("<\($0) ") } }
        XCTAssertEqual(own.map(String.init), [], "leaked")
        print("MEASURE after \(Self.warmUp + Self.rounds) rounds: \(report.split(separator: "\n").first { $0.contains("leaks for") } ?? "")")
    }

    private func openAndCloseEverything(_ phone: Device, stays: SessionID) throws {
        app.press(.id("session-\(stays)"))
        app.wait(for: .id("terminal-\(stays)"))
        // An agent that waits, with its notice over the window; then its own
        // terminal.
        phone.send(.create(CreateRequest(command: try agentThatWaits().path, cwd: project.path, title: "review")))
        wait("the agent's session") { phone.sessions.count == 2 }
        let review = try XCTUnwrap(phone.sessions.first { $0.id != stays }?.id)
        app.wait(for: .id("floating-notice-dismiss-\(review)"), timeout: 20)
        app.press(.id("floating-notice-dismiss-\(review)"))
        app.waitGone(.id("floating-notice-\(review)"))
        app.press(.id("session-\(review)"))
        app.wait(for: .id("terminal-\(review)"))

        app.menu(["AgentTermMacUITest", "Settings…"])
        app.wait(for: .id("settings-permissions"))
        app.press(.id("place-sessions"))
        app.waitGone(.id("settings-permissions"))
        app.press(.id("split-right"))
        app.wait(for: .containing("Divider"))
        app.press(.id("split-right"))
        app.waitGone(.containing("Divider"))

        app.press(.button("Pair Device"))
        app.wait(for: .text("Pair a Device"))
        app.press(.button("Done"))
        app.waitGone(.text("Pair a Device"))

        phone.send(.kill(session: review))
        wait("the agent's session to end") { phone.sessions.count == 1 }
        app.waitGone(.id("session-\(review)"))

        app.closeWindow(titled: windowTitle)
        app.waitGone(.id("mac-switcher"))
        try openAgain()
        app.wait(for: .id("session-\(stays)"), timeout: 15)
    }

    private let windowTitle = "AgentTerm Dev"

    /// What the Dock sends to an app that runs, as in `ReopenTests`.
    private func openAgain() throws {
        let reopen = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: app.pid), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        _ = try reopen.sendEvent(options: [.noReply], timeout: 5)
    }

    private func agentThatWaits() throws -> URL {
        let folder = root.appendingPathComponent("stand-in")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("claude")
        let event = #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"make test"}}"#
        try "#!/bin/sh\nprintf '%s' '\(event)' | '\(hostExecutable.path)' hook claude PermissionRequest\nexec sleep 600\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    /// How many there are of each kind the app itself makes.
    private func ownObjects() throws -> [String: Int] {
        // What the last round let go of late: the animations, the window.
        Thread.sleep(forTimeInterval: 2)
        var counts: [String: Int] = [:]
        let listing = run("/usr/bin/heap", ["-s", String(app.pid)])
        if let folder = Self.heapFolder { _ = run("/usr/bin/leaks", ["--outputGraph=\(folder)/\(Int(Date().timeIntervalSince1970)).memgraph", String(app.pid)]) }
        for line in listing.split(separator: "\n") {
            let words = line.split(separator: " ").map(String.init)
            // Count, bytes, average, name, language, program.
            if words.contains(Self.codeSurface), let count = Int(words[0]) { counts[Self.codeSurface, default: 0] += count }
            guard words.count >= 6, words.last?.hasPrefix("AgentTerm") == true, words[words.count - 2] == "Swift", let count = Int(words[0]) else { continue }
            counts[words[3..<(words.count - 2)].joined(separator: " "), default: 0] += count
        }
        return counts
    }

    private func run(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "\(error)" }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return output
    }
}

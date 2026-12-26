import AgentTermProtocol
import ApplicationServices
import XCTest

/// PERF-10 (#21): how long the Mac app's main thread is held up while it
/// does its heaviest things, against the threshold of one frame, 16 ms.
/// Printed as `MEASURE main thread, <what>: …`; nothing fails on a figure.
/// Run by `MEASURE=1 scripts/test-mac.sh MainThreadMeasurements`, and
/// skipped otherwise.
///
/// The app notes its own stalls (`MainThreadWatch`). While a step is
/// measured the test asks the app nothing: looking at its window is
/// answered on its main thread, and would be counted.
final class MainThreadMeasurements: MacUITestCase {
    private var notes: URL { root.appendingPathComponent("main-thread.txt") }

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AGENTTERM_MEASURE_UI"] != nil, "run with MEASURE=1 scripts/test-mac.sh")
        try super.setUpWithError()
    }

    /// The stalls the app noted since a moment: how long each was, in ms.
    private func stalls(since start: Date, until end: Date) -> [Double] {
        let text = (try? String(contentsOf: notes, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { line -> Double? in
            let parts = line.split(separator: " ")
            guard parts.count == 2, let at = Double(parts[0]), let took = Double(parts[1]) else { return nil }
            // Noticed when it was over.
            return at >= start.timeIntervalSince1970 && at <= end.timeIntervalSince1970 + 0.05 ? took : nil
        }
    }

    /// Does a step, leaves the app alone for a while, and says how its
    /// main thread fared meanwhile.
    private func measured(_ what: String, for seconds: TimeInterval = 3, _ step: () -> Void) {
        Thread.sleep(forTimeInterval: 0.5)
        let start = Date()
        step()
        Thread.sleep(forTimeInterval: seconds)
        let found = stalls(since: start, until: Date())
        let longest = found.max() ?? 0
        print(
            String(
                format: "MEASURE main thread, %@: %@", what,
                found.isEmpty
                    ? "never held up over 16 ms"
                    : String(format: "held up %d times, the longest %.0f ms, %.0f ms in all", found.count, longest, found.reduce(0, +))))
    }

    func testTheMainThreadInTheHeavyCases() throws {
        // The app started again so that it notes its stalls.
        appEnvironment["AGENTTERM_MEASURE_MAIN"] = notes.path
        try relaunchApp()
        let phone = try device()
        app.wait(for: .text("project, folder"), timeout: 20)
        Thread.sleep(forTimeInterval: 2)

        measured("at rest, the window open") {}

        // A session that writes 12,000 lines at once, on show.
        phone.send(.create(CreateRequest(command: "sh -c 'sleep 4; seq 1 12000; exec cat'", cwd: project.path, title: "writes fast")))
        wait("the session", timeout: 20) { phone.sessions.contains { $0.title == "writes fast" } }
        let session = try XCTUnwrap(phone.sessions.first { $0.title == "writes fast" })
        let row = try XCTUnwrap(app.wait(for: .id("session-\(session.id)"), timeout: 20))
        AXUIElementPerformAction(row.element, kAXPressAction as CFString)
        measured("a session on show writing 12,000 lines at once", for: 8) {}
    }

    // MARK: What the app weighs (PERF-14)

    /// The memory the app answers for, as Activity Monitor counts it, and
    /// the processor time it has used, in seconds.
    private func weight(of pid: pid_t? = nil) throws -> (megabytes: Double, seconds: Double) {
        var info = rusage_info_current()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid ?? app.pid, RUSAGE_INFO_CURRENT, $0) }
        }
        XCTAssertEqual(result, 0, "the app's use could not be read")
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticks = Double(info.ri_user_time + info.ri_system_time)
        return (Double(info.ri_phys_footprint) / 1_048_576, ticks * Double(timebase.numer) / Double(timebase.denom) / 1e9)
    }

    /// Leaves both alone for a while, then says what the app and its host
    /// hold, and the share of one processor core each used meanwhile.
    private func weigh(_ what: String, over seconds: TimeInterval = 8) throws {
        let host = try XCTUnwrap(listeners(on: port).first)
        let app = try weight().seconds, its = try weight(of: host).seconds, start = Date()
        Thread.sleep(forTimeInterval: seconds)
        let passed = Date().timeIntervalSince(start)
        let after = try weight(), hostAfter = try weight(of: host)
        print(
            String(
                format: "MEASURE %@: the app %.0f MB, %.2f%% of a core; the host %.0f MB, %.2f%%", what, after.megabytes,
                (after.seconds - app) / passed * 100, hostAfter.megabytes, (hostAfter.seconds - its) / passed * 100))
    }

    /// PERF-14: the app's memory and processor use with no session, with ten
    /// long ones of which one is on show, while one out of sight writes
    /// without pause, and while the one on show does.
    func testWhatTheAppWeighs() throws {
        appEnvironment["AGENTTERM_KEPT_OUT_OF_SIGHT"] = "6"
        try relaunchApp()
        let phone = try device()
        app.wait(for: .text("project, folder"), timeout: 20)
        Thread.sleep(forTimeInterval: 3)
        // Which app it is: a copy of a build folder once ran another's.
        print("MEASURE weighing \(Self.argumentsAndEnvironment(of: app.pid)?.0.first ?? "?")")
        try weigh("no session")

        // Each fills what a terminal keeps, then waits.
        let fill = "seq -f '%.0f the quick brown fox jumps over the lazy dog, again and again' 1 20000"
        // Ten lines, fifty times a second: a busy build, not a flood.
        let busy = "while :; do seq 1 10; sleep 0.02; done"
        func start(_ title: String, _ command: String) throws -> SessionID {
            phone.send(.create(CreateRequest(command: "sh -c \"\(command)\"", cwd: project.path, title: title)))
            wait(title, timeout: 20) { phone.sessions.contains { $0.title == title } }
            return try XCTUnwrap(phone.sessions.first { $0.title == title }).id
        }
        var long: [SessionID] = []
        for index in 1...10 { long.append(try start("long \(index)", fill + "; exec cat")) }
        let row = try XCTUnwrap(app.wait(for: .id("session-\(long[0])"), timeout: 20))
        AXUIElementPerformAction(row.element, kAXPressAction as CFString)
        Thread.sleep(forTimeInterval: 8)
        try weigh("ten sessions of 20,000 lines, one on show")

        for session in long {
            let row = try XCTUnwrap(app.wait(for: .id("session-\(session)"), timeout: 20))
            AXUIElementPerformAction(row.element, kAXPressAction as CFString)
            Thread.sleep(forTimeInterval: 0.4)
        }
        try weigh("each of the ten just looked at", over: 1)
        Thread.sleep(forTimeInterval: 8)
        try weigh("the same a while after", over: 1)

        let writer = try start("busy", busy)
        Thread.sleep(forTimeInterval: 2)
        try weigh("one out of sight writing 500 lines a second")
        let its = try XCTUnwrap(app.wait(for: .id("session-\(writer)"), timeout: 20))
        AXUIElementPerformAction(its.element, kAXPressAction as CFString)
        Thread.sleep(forTimeInterval: 2)
        try weigh("the one on show writing 500 lines a second")
    }
}

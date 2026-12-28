import AgentTermProtocol
import ApplicationServices
import XCTest

/// PERF-10 (#21): how long the Mac app's main thread is held up while it
/// does its heaviest things, against the threshold of one frame, 16 ms.
/// Printed as `MEASURE main thread, <what>: …`; nothing fails on a figure.
/// Run by `MEASURE=1 scripts/test/test-mac.sh MainThreadMeasurements`, and
/// skipped otherwise.
///
/// The app notes its own stalls (`MainThreadWatch`). While a step is
/// measured the test asks the app nothing: looking at its window is
/// answered on its main thread, and would be counted.
final class MainThreadMeasurements: MacUITestCase {
    private var notes: URL { root.appendingPathComponent("main-thread.txt") }

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AGENTTERM_MEASURE_UI"] != nil, "run with MEASURE=1 scripts/test/test-mac.sh")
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

    /// PERF-21: what the app holds while agents work for long: three
    /// sessions that draw as an agent does, their titles turning ten times a
    /// second, looked at in turn. What it holds must not follow how long.
    func testWhatTheAppHoldsWhileAgentsWork() throws {
        try relaunchApp()
        let phone = try device()
        app.wait(for: .text("project, folder"), timeout: 20)
        let script = root.appendingPathComponent("works.sh")
        try """
        i=0
        while :; do i=$((i+1))
        printf '\\033]2;%s Working on the parser\\007' $i
        printf '\\033[s\\033[1;1H\\033[38;5;%dmStep %d: thinking about the tests\\033[0m\\033[K\\033[u' $((i%200+16)) $i
        [ $((i%5)) = 0 ] && printf 'line %d of what the agent writes, with a few more words on it\\r\\n' $i
        sleep 0.1; done
        """.write(to: script, atomically: true, encoding: .utf8)
        var ids: [SessionID] = []
        for index in 1...3 {
            let title = "works \(index)"
            phone.send(.create(CreateRequest(command: "sh '\(script.path)'", cwd: project.path, title: title)))
            wait(title, timeout: 20) { phone.sessions.count == index }
            ids = phone.sessions.map(\.id)
        }
        let start = Date()
        for round in 0..<7 {
            let row = try XCTUnwrap(app.wait(for: .id("session-\(ids[round % 3])"), timeout: 20))
            AXUIElementPerformAction(row.element, kAXPressAction as CFString)
            Thread.sleep(forTimeInterval: 10)
            print(
                String(
                    format: "MEASURE agents at work, after %.0f s: the app %.1f MB, the host %.1f MB", Date().timeIntervalSince(start), try weight().megabytes,
                    try weight(of: try XCTUnwrap(listeners(on: port).first)).megabytes))
            if let folder = ProcessInfo.processInfo.environment["AGENTTERM_HEAP_DIR"], round == 0 || round == 6 {
                let heap = Process()
                heap.executableURL = URL(fileURLWithPath: "/bin/sh")
                heap.arguments = ["-c", "heap -s \(app.pid) > '\(folder)/soak-\(round).txt' 2>/dev/null"]
                try heap.run()
                heap.waitUntilExit()
            }
        }
        try weigh("agents at work, one on show")
    }

    // MARK: The figures to meet (PERF-16)

    /// How often the app and the host woke the processor so far.
    private func wakeUps(of pid: pid_t) -> Double {
        var info = rusage_info_current()
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, $0) }
        }
        return Double(info.ri_pkg_idle_wkups + info.ri_interrupt_wkups)
    }

    /// PERF-16: what PR #348 measured of its app, of this one, in the same
    /// way: `cat` of 100,000 lines, tabs out of sight, 10,000 lines at rest,
    /// wake-ups. The file is given by AGENTTERM_FLOOD_FILE.
    func testTheFiguresToMeet() throws {
        let flood = try XCTUnwrap(ProcessInfo.processInfo.environment["AGENTTERM_FLOOD_FILE"], "AGENTTERM_FLOOD_FILE names the 100,000 lines")
        try relaunchApp()
        let phone = try device()
        app.wait(for: .text("project, folder"), timeout: 20)
        let host = try XCTUnwrap(listeners(on: port).first)
        func start(_ title: String, _ command: String) throws -> SessionID {
            phone.send(.create(CreateRequest(command: "sh -c \"\(command)\"", cwd: project.path, title: title)))
            wait(title, timeout: 20) { phone.sessions.contains { $0.title == title } }
            return try XCTUnwrap(phone.sessions.first { $0.title == title }).id
        }
        func show(_ id: SessionID) throws {
            let row = try XCTUnwrap(app.wait(for: .id("session-\(id)"), timeout: 20))
            AXUIElementPerformAction(row.element, kAXPressAction as CFString)
        }
        func say(_ what: String, _ before: (Double, Double), _ after: (Double, Double), per count: Double = 1) {
            print(String(format: "MEASURE %@: the app %+.1f MB, the host %+.1f MB", what, (after.0 - before.0) / count, (after.1 - before.1) / count))
        }
        func both() throws -> (Double, Double) { (try weight().megabytes, try weight(of: host).megabytes) }

        try show(try start("first", "exec cat"))
        Thread.sleep(forTimeInterval: 6)
        let rest = try both()
        print(String(format: "MEASURE one empty session on show: the app %.1f MB, the host %.1f MB", rest.0, rest.1))
        // Twice: just after the session came, and once all of that is over.
        for when in ["soon after", "at rest"] {
            let woke = (wakeUps(of: app.pid), wakeUps(of: host))
            Thread.sleep(forTimeInterval: 10)
            print(
                String(
                    format: "MEASURE wake-ups a second, %@: the app %.1f, the host %.1f", when, (wakeUps(of: app.pid) - woke.0) / 10,
                    (wakeUps(of: host) - woke.1) / 10))
        }

        for index in 1...5 { _ = try start("empty \(index)", "exec cat") }
        Thread.sleep(forTimeInterval: 5)
        let tabs = try both()
        say("each further empty session, out of sight", rest, tabs, per: 5)

        try show(try start("ten thousand", "head -10000 '\(flood)'; exec cat"))
        Thread.sleep(forTimeInterval: 7)
        say("a session of 10,000 lines on show, at rest", tabs, try both())

        for index in 1...3 {
            let out = root.appendingPathComponent("took-\(index)")
            try show(try start("flood \(index)", "sleep 2; /usr/bin/time -p cat '\(flood)' 2> '\(out.path)'; exec cat"))
            wait("the lines", timeout: 30) { ((try? String(contentsOf: out, encoding: .utf8)) ?? "").contains("sys") }
            let took = try String(contentsOf: out, encoding: .utf8).split(separator: "\n").first ?? "?"
            print("MEASURE cat of 100,000 lines, \(index): \(took) s")
        }
    }

    /// PERF-16: what a long session weighs with all of its lines kept, and
    /// what 200 tabs opened and closed leave behind in the app and the host.
    func testWhatLongSessionsAndClosedTabsLeave() throws {
        let flood = try XCTUnwrap(ProcessInfo.processInfo.environment["AGENTTERM_FLOOD_FILE"], "AGENTTERM_FLOOD_FILE names the 100,000 lines")
        appArguments = ["-scrollbackLines", "<integer>100000</integer>"]
        try relaunchApp()
        let phone = try device()
        app.wait(for: .text("project, folder"), timeout: 20)
        let host = try XCTUnwrap(listeners(on: port).first)
        func start(_ title: String, _ command: String) throws -> SessionID {
            phone.send(.create(CreateRequest(command: "sh -c \"\(command)\"", cwd: project.path, title: title)))
            wait(title, timeout: 20) { phone.sessions.contains { $0.title == title } }
            return try XCTUnwrap(phone.sessions.first { $0.title == title }).id
        }
        func both() throws -> (Double, Double) { (try weight().megabytes, try weight(of: host).megabytes) }
        func say(_ what: String, _ before: (Double, Double), _ after: (Double, Double)) {
            print(
                String(
                    format: "MEASURE %@: the app %.1f to %.1f MB (%+.1f), the host %.1f to %.1f MB (%+.1f)", what, before.0, after.0, after.0 - before.0, before.1,
                    after.1, after.1 - before.1))
        }
        func show(_ id: SessionID) throws {
            let row = try XCTUnwrap(app.wait(for: .id("session-\(id)"), timeout: 20))
            AXUIElementPerformAction(row.element, kAXPressAction as CFString)
        }
        let first = try start("first", "exec cat")
        try show(first)
        Thread.sleep(forTimeInterval: 5)

        // Opened and closed before, so that what is only made once is there.
        func openAndClose(_ count: Int) throws {
            for round in stride(from: 0, to: count, by: 10) {
                let ids = try (0..<10).map { try start("tab \(round + $0)", "exec cat") }
                try show(ids[0])
                ids.forEach { phone.send(.kill(session: $0)) }
                wait("the tabs closed", timeout: 20) { phone.sessions.count == 1 }
            }
            Thread.sleep(forTimeInterval: 4)
        }
        try openAndClose(20)
        let before = try both()
        try openAndClose(200)
        say("200 tabs opened and closed", before, try both())

        let rest = try both()
        try show(try start("all lines", "cat '\(flood)'; exec cat"))
        Thread.sleep(forTimeInterval: 8)
        say("100,000 lines, all kept", rest, try both())
    }

    /// PERF-17: from a key to the frame with its echo, and from the start of
    /// the app to the first screen of a session, on a host that runs.
    func testHowSoonAKeyAndTheFirstScreenAreSeen() throws {
        let phone = try device()
        phone.send(.create(CreateRequest(command: "sh -c \"exec cat\"", cwd: project.path, title: "keys")))
        wait("the session", timeout: 20) { phone.sessions.contains { $0.title == "keys" } }
        let id = try XCTUnwrap(phone.sessions.first { $0.title == "keys" }).id
        let row = try XCTUnwrap(app.wait(for: .id("session-\(id)"), timeout: 20))
        AXUIElementPerformAction(row.element, kAXPressAction as CFString)
        func lines(_ file: URL, _ kind: String) -> [[Double]] {
            ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0.hasPrefix(kind) }.map {
                $0.split(separator: " ").dropFirst().compactMap { Double($0) }
            }
        }
        var launches: [Double] = []
        for index in 1...7 {
            let file = root.appendingPathComponent("keys-\(index)")
            appEnvironment["AGENTTERM_MEASURE_KEYS"] = file.path
            try relaunchApp()
            wait("the first screen", timeout: 20) { !lines(file, "launch").isEmpty }
            launches.append(lines(file, "launch")[0][0])
            guard index == 7 else { continue }
            wait("the keys", timeout: 40) { !lines(file, "done").isEmpty }
            let keys = lines(file, "key").filter { $0.count == 2 }
            XCTAssertGreaterThan(keys.count, 250, "keys were not drawn")
            for (what, column) in [("a key to its echo drawn", 0), ("the app's share of it", 1)] {
                let sorted = keys.map { $0[column] }.sorted()
                print(
                    String(
                        format: "MEASURE %@: median %.2f ms, 99th percentile %.2f ms, most %.2f ms", what, sorted[sorted.count / 2],
                        sorted[sorted.count * 99 / 100], sorted.last ?? 0))
            }
        }
        print("MEASURE launch to the first screen: median \(launches.sorted()[launches.count / 2]) ms of \(launches.map { Int($0) })")
    }
}

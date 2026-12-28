import Darwin
import XCTest

@testable import AgentTermHost

/// TEST-17 (#369): a command the host runs does not outlive the host. The
/// login shell asked for its `PATH` runs in a session of its own, and one
/// that hangs stayed for hours once its host was gone. These run the real
/// `agenttermd`, whose login shell reads startup files of the test's own that
/// never end. They end by themselves after 45 seconds, so a test that fails
/// leaves nothing running for long.
final class CommandEndsWithHostTests: XCTestCase {
    private var root: URL!
    private var host: Process?

    override func setUpWithError() throws {
        let shell = (HostEnvironment.shell as NSString).lastPathComponent
        try XCTSkipUnless(["zsh", "bash"].contains(shell), "the startup files written here are zsh's and bash's")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agentterm-ends-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Ignores SIGTERM, as an interactive shell does, and starts a program.
        let startup = "trap '' TERM\necho $$ > '\(pidFile.path)'\n/bin/sleep 45\n"
        for name in [".zshrc", ".bash_profile"] {
            try startup.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
    }

    override func tearDown() {
        if let host, host.isRunning {
            kill(host.processIdentifier, SIGKILL)
            host.waitUntilExit()
        }
        host = nil
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private struct NotAsked: Error, CustomStringConvertible { var description: String { "the host did not ask its login shell" } }

    private var pidFile: URL { root.appendingPathComponent("shell.pid") }

    /// Starts a host and returns the group of the login shell it asks.
    private func startHostThatAsksItsShell() throws -> pid_t {
        let tool = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("agenttermd")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: tool.path), "agenttermd is not built next to the tests")
        let process = Process()
        process.executableURL = tool
        process.arguments = ["--port", "0", "--local-only", "--no-account-usage", "--home", root.path, "--agents", root.appendingPathComponent("agents").path]
        var environment = OwnEnvironment.withoutAgentTerms
        environment["AGENTTERM_STATE_DIR"] = root.appendingPathComponent("state").path
        environment["HOME"] = root.path
        environment["ZDOTDIR"] = root.path
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        host = process
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8), let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) { return pid }
            usleep(20_000)
        }
        throw NotAsked()
    }

    private func check(theHostEndsBy signal: Int32) throws {
        let group = try startHostThatAsksItsShell()
        XCTAssertEqual(kill(-group, 0), 0, "the shell is there while its host is")
        let host = try XCTUnwrap(host)
        XCTAssertTrue(host.isRunning)
        kill(host.processIdentifier, signal)
        host.waitUntilExit()
        let deadline = Date().addingTimeInterval(15)
        while kill(-group, 0) == 0, Date() < deadline { usleep(50_000) }
        let isGone = kill(-group, 0) == -1 && errno == ESRCH
        XCTAssertTrue(isGone, "the login shell, or what it started, is still there 15 seconds after its host ended")
    }

    func testTheLoginShellGoesWithAHostThatWasAskedToEnd() throws {
        try check(theHostEndsBy: SIGTERM)
    }

    func testTheLoginShellGoesWithAHostThatWasKilled() throws {
        try check(theHostEndsBy: SIGKILL)
    }

    /// A command that ends by itself leaves nobody watching over it.
    func testNothingIsLeftOfACommandThatEnded() throws {
        // The sessions of tests that ran before in this process are not its own.
        let before = try Self.children()
        for _ in 0..<20 { XCTAssertEqual(Subprocess.run("/usr/bin/true", [])?.ending, .exited(0)) }
        let deadline = Date().addingTimeInterval(5)
        var left = try Self.children().subtracting(before)
        while !left.isEmpty, Date() < deadline {
            usleep(50_000)
            left = try Self.children().subtracting(before)
        }
        XCTAssertEqual(left, [])
    }

    /// What this process started and has not reaped, running or ended, by
    /// process id. Asked without `Subprocess`, whose own would be there.
    private static func children() throws -> Set<String> {
        let ps = Process()
        let output = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "ppid=,pid="]
        ps.standardOutput = output
        try ps.run()
        let listed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()
        var children = Set<String>()
        for line in listed.split(separator: "\n") {
            let ids = line.split(separator: " ").compactMap { pid_t($0) }
            if ids.count == 2, ids[0] == getpid(), ids[1] != ps.processIdentifier { children.insert(String(ids[1])) }
        }
        return children
    }
}

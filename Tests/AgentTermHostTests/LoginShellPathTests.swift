import XCTest

@testable import AgentTermHost

/// What the host learns from the user's login shell: its `PATH` and the
/// variables that move the agents' folders. The shell is stood in for by a
/// script that prints what a real one would.
final class LoginShellPathTests: XCTestCase {
    private var root: URL!
    private var shell: URL { root.appendingPathComponent("shell") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agentterm-shellpath-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func script(_ text: String) throws {
        try text.write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)
    }

    /// SHELLPATH-1
    func testTheShellIsAskedOnce() throws {
        let counter = root.appendingPathComponent("asked")
        try script("#!/bin/sh\necho x >> '\(counter.path)'\nprintf 'AGENTTERM_PATH:%s\\n' '/usr/bin:/bin'\n")
        let path = LoginShellPath(shell: { [shell] in shell.path })
        XCTAssertEqual(path.value(), "/usr/bin:/bin")
        XCTAssertEqual(path.value(), "/usr/bin:/bin")
        XCTAssertEqual(try String(contentsOf: counter, encoding: .utf8), "x\n")
    }

    /// SHELLPATH-1
    func testAShellThatSaysNothingIsNotGuessedFor() throws {
        try script("#!/bin/sh\nexit 1\n")
        let path = LoginShellPath(shell: { [shell] in shell.path })
        XCTAssertNil(path.value())
        XCTAssertEqual(path.variables(), [:])
    }

    /// SHELLPATH-2
    func testTheUsersOwnShellIsNeverStartedByTheTests() {
        XCTAssertTrue(LoginShellPath.underTests)
        let before = LoginShellPath.refusedUnderTests
        XCTAssertNil(LoginShellPath().value())
        XCTAssertEqual(LoginShellPath.refusedUnderTests, before + 1, "the ask was refused, not sent to the shell")
    }

    /// SHELLPATH-1
    func testReadingWhatTheShellPrints() {
        XCTAssertEqual(LoginShellPath.parse("AGENTTERM_PATH:/opt/homebrew/bin:/usr/bin\n"), "/opt/homebrew/bin:/usr/bin")
        XCTAssertEqual(LoginShellPath.parse("Last login: today\nAGENTTERM_PATH:/a:/b\n"), "/a:/b")
        XCTAssertEqual(LoginShellPath.parse("AGENTTERM_PATH:/has a space/bin:/usr/bin\n"), "/has a space/bin:/usr/bin")
        XCTAssertNil(LoginShellPath.parse("AGENTTERM_PATH:\n"))
        XCTAssertNil(LoginShellPath.parse("nothing of the kind\n"))
    }
}

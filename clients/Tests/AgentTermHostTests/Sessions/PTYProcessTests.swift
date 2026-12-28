import AgentTermProtocol
import XCTest

@testable import AgentTermHost

final class PTYProcessTests: XCTestCase {
    private let queue = DispatchQueue(label: "test.pty")

    /// Runs `/bin/sh -c script` in a PTY and collects output until it exits.
    private func run(
        _ script: String,
        size: TermSize = .default,
        during: ((PTYProcess, @escaping () -> String) -> Void)? = nil
    ) throws -> (output: String, status: Int32) {
        try run(executable: "/bin/sh", arguments: ["sh", "-c", script], size: size, during: during)
    }

    private func run(
        executable: String,
        arguments: [String],
        size: TermSize = .default,
        during: ((PTYProcess, @escaping () -> String) -> Void)? = nil
    ) throws -> (output: String, status: Int32) {
        let exited = expectation(description: "exit")
        var output = Data()
        var status: Int32 = -1
        var environment = OwnEnvironment.withoutAgentTerms
        environment["LC_ALL"] = "en_US.UTF-8"
        // Started on its queue, as the host does it: a program that ends at
        // once is not told of before `onExit` is there to hear it.
        let process = try queue.sync {
            let process = try PTYProcess(
                executable: executable, arguments: arguments,
                environment: environment, cwd: "/tmp", size: size, queue: queue
            )
            process.onOutput = { output.append($0) }
            process.onExit = {
                status = $0; exited.fulfill()
            }
            return process
        }
        during?(process) { self.queue.sync { String(decoding: output, as: UTF8.self) } }
        wait(for: [exited], timeout: 10)
        return (queue.sync { String(decoding: output, as: UTF8.self) }, status)
    }

    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { usleep(20_000) }
    }

    func testOutputAndExitStatus() throws {
        let result = try run("echo hello-$((40+2)); exit 7")
        XCTAssertTrue(result.output.contains("hello-42"), result.output)
        XCTAssertEqual(result.status, 7)
    }

    func testChildHasAControllingTerminalOfTheRequestedSize() throws {
        let result = try run("tty; stty size < /dev/tty", size: TermSize(cols: 48, rows: 30))
        XCTAssertTrue(result.output.contains("/dev/ttys"), result.output)
        XCTAssertTrue(result.output.contains("30 48"), result.output)
        XCTAssertEqual(result.status, 0)
    }

    func testWorkingDirectory() throws {
        let result = try run("pwd -P")
        XCTAssertTrue(result.output.contains("/private/tmp"), result.output)
    }

    func testResizeSendsSIGWINCH() throws {
        let script = "trap 'stty size; exit 0' WINCH; echo ready; while :; do sleep 0.05; done"
        let result = try run(script) { process, output in
            self.waitUntil { output().contains("ready") }
            self.queue.sync { process.resize(TermSize(cols: 50, rows: 20)) }
            XCTAssertEqual(self.queue.sync { process.size }, TermSize(cols: 50, rows: 20))
        }
        XCTAssertTrue(result.output.contains("20 50"), result.output)
    }

    /// zsh, unlike bash, does not claim the terminal for itself. A program
    /// started through it only hears about a resize if the terminal was made
    /// its controlling terminal when it was started.
    func testAProgramStartedThroughZshIsToldAboutAResize() throws {
        let exited = expectation(description: "exit")
        var output = Data()
        let script = "trap 'echo GOT-WINCH; exit 0' WINCH; echo ready; while :; do sleep 0.05; done"
        // -f: no startup files, so the test does not depend on the user's setup.
        // "exec zsh" replaces the first shell the way a login shell replaces
        // itself with the last command, which is how agents are started.
        let process = try queue.sync {
            let process = try PTYProcess(
                executable: "/bin/zsh", arguments: ["zsh", "-f", "-c", "exec /bin/zsh -f -c \"$0\"", script],
                environment: ["TERM": "xterm-256color"], cwd: "/tmp", size: .default, queue: queue
            )
            process.onOutput = { output.append($0) }
            process.onExit = { _ in exited.fulfill() }
            return process
        }
        waitUntil { self.queue.sync { String(decoding: output, as: UTF8.self).contains("ready") } }
        queue.sync { process.resize(TermSize(cols: 50, rows: 20)) }
        wait(for: [exited], timeout: 10)
        XCTAssertTrue(queue.sync { String(decoding: output, as: UTF8.self) }.contains("GOT-WINCH"))
    }

    func testEveryProgramGetsAControllingTerminal() throws {
        // The terminal's name is only known to a process that has one.
        for executable in ["/bin/zsh", "/bin/sh"] {
            let result = try run(executable: executable, arguments: [(executable as NSString).lastPathComponent, "-c", "exec /bin/ps -o tty= -p $$"])
            XCTAssertTrue(result.output.contains("ttys"), "\(executable): \(result.output)")
        }
    }

    func testControlCInterruptsTheForegroundProgram() throws {
        let result = try run("echo ready; sleep 30") { process, output in
            self.waitUntil { output().contains("ready") }
            self.queue.sync { process.write(Data([0x03])) }
        }
        XCTAssertEqual(result.status, 128 + SIGINT)
    }

    func testVietnameseInputRoundTrips() throws {
        let text = "Tiếng Việt: ờ ữ ẩ đ ỵ"
        let result = try run("IFS= read -r line; printf 'got[%s]\\n' \"$line\"") { process, _ in
            self.queue.sync { process.write(Data((text + "\n").utf8)) }
        }
        XCTAssertTrue(result.output.contains("got[\(text)]"), result.output)
    }

    func testLargeInputIsNotTruncated() throws {
        let line = String(repeating: "x", count: 1000) + "\n"
        let result = try run("stty -echo; echo ready; wc -c") { process, output in
            self.waitUntil { output().contains("ready") }
            self.queue.sync { process.write(Data(String(repeating: line, count: 300).utf8)) }
            self.queue.sync { process.write(Data([0x04])) }
        }
        XCTAssertTrue(result.output.contains("300300"), String(result.output.suffix(200)))
    }

    /// A script an agent types into a shell at once, as a heredoc's (#91):
    /// 25 lines of about a hundred characters.
    private static let script = (1...25).map { "print(\"line \($0): " + String(repeating: "abcdefghij", count: 8) + "\")  # \($0)" }.joined(separator: "\n")

    /// SHELL-5 (#91): a long text of many lines, written at once to an
    /// interactive zsh (its line editor on, its echo on) at a heredoc,
    /// reaches the program whole, 20 times out of 20.
    func testALongHeredocReachesTheProgramWhole() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pty-heredoc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var wrong: [String] = []
        for attempt in 1...20 {
            let file = folder.appendingPathComponent("\(attempt).txt")
            let result = try run(executable: "/bin/zsh", arguments: ["zsh", "-f", "-i"]) { process, output in
                self.waitUntil { output().contains("% ") }
                self.queue.sync { process.write(Data(("cat > '\(file.path)' <<'EOF'\n" + Self.script + "\nEOF\nexit\n").utf8)) }
            }
            let got = (try? String(contentsOf: file, encoding: .utf8)) ?? "(no file)"
            if got != Self.script + "\n" { wrong.append("attempt \(attempt): \(got.count) of \(Self.script.count + 1) characters; the screen:\n\(result.output.suffix(600))") }
        }
        XCTAssertEqual(wrong, [], "\(wrong.count) of 20 came wrong")
    }

    func testHangUpEndsTheProgram() throws {
        let result = try run("echo ready; sleep 30") { process, output in
            self.waitUntil { output().contains("ready") }
            self.queue.sync { process.hangUp() }
        }
        XCTAssertEqual(result.status, 128 + SIGHUP)
    }

    func testMissingExecutableThrows() {
        XCTAssertThrowsError(
            try PTYProcess(
                executable: "/nonexistent/program", arguments: ["x"], environment: [:],
                cwd: "/tmp", size: .default, queue: queue
            ))
    }
}

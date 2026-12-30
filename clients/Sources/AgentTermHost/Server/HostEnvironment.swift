#if os(macOS)
import AgentTermProtocol
import Darwin
import Foundation

/// Where the host keeps its files and how it starts user programs.
public enum HostEnvironment {
    /// Token, folder list and log live here. `AGENTTERM_STATE_DIR` moves them,
    /// which keeps test runs away from the real pairing.
    public static var supportDirectory: URL {
        if let custom = ProcessInfo.processInfo.environment["AGENTTERM_STATE_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // A development build keeps its files apart from the released app's.
        let directory = base.appendingPathComponent(AppChannel.current.appName, isDirectory: true)
        // The app was called Agentty before. What it kept, the paired
        // devices above all, moves over the first time the released app
        // runs under the new name.
        let former = base.appendingPathComponent("Agentty", isDirectory: true)
        if AppChannel.current == .release, !FileManager.default.fileExists(atPath: directory.path), FileManager.default.fileExists(atPath: former.path) {
            try? FileManager.default.moveItem(at: former, to: directory)
        }
        return directory
    }

    public static var tokenFile: URL { supportDirectory.appendingPathComponent("token") }

    public static var devicesFile: URL { supportDirectory.appendingPathComponent("devices.json") }
    /// Which ways a device may reach this Mac (`RemoteWay`).
    public static var remoteWaysFile: URL { supportDirectory.appendingPathComponent("remote-ways.json") }

    /// The devices told through Apple while they are away, with their keys (#66).
    public static var pushesFile: URL { supportDirectory.appendingPathComponent("pushes.json") }

    /// The notices of the last 30 days, and which device was told of which (#66).
    public static var noticesFile: URL { supportDirectory.appendingPathComponent("notices.json") }

    public static var foldersFile: URL { supportDirectory.appendingPathComponent("folders.json") }

    /// What Claude Code sessions report about their usage, one file each.
    public static var usageDirectory: URL { supportDirectory.appendingPathComponent("usage", isDirectory: true) }

    public static var homeDirectory: String { NSHomeDirectory() }

    /// The user's login shell.
    public static var shell: String {
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            let path = String(cString: shell)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        if let shell = ProcessInfo.processInfo.environment["SHELL"],
            FileManager.default.isExecutableFile(atPath: shell)
        {
            return shell
        }
        return "/bin/zsh"
    }

    /// Environment for programs running inside a session.
    public static func sessionEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        // When the host was itself started from inside an agent's terminal,
        // that agent's variables would make a new agent think it is nested.
        // Only the markers are removed, not settings the user may have made.
        for key in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_CHILD_SESSION"] {
            env[key] = nil
        }
        withoutTheOuterSessions(&env)
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "AgentTerm"
        env["SHELL"] = shell
        env["HOME"] = homeDirectory
        // A UTF-8 locale is required for Vietnamese and other non-ASCII input
        // to round-trip. GUI-launched processes often have no locale at all.
        let hasUTF8 = ["LC_ALL", "LC_CTYPE", "LANG"].contains { env[$0]?.uppercased().contains("UTF-8") == true }
        if !hasUTF8 {
            env["LANG"] = "en_US.UTF-8"
            env["LC_CTYPE"] = "en_US.UTF-8"
        }
        // Under XCTest, a session's zsh reads none of the user's startup
        // files, as `LoginShellPath` does not start their shell: a test
        // touches nothing of theirs, and their .zshrc took long enough on a
        // busy machine for tests waiting on a session's program to give up.
        // Also over a ZDOTDIR the person running the tests has set: under
        // XCTest it can only be theirs. A host a test script starts, with a
        // home of its own as ZDOTDIR, is not under XCTest.
        if LoginShellPath.underTests { env["ZDOTDIR"] = testShellHome.path }
        // Nor does a git run in one read their identity, hooks or signing.
        if LoginShellPath.underTests { env["GIT_CONFIG_GLOBAL"] = "/dev/null" }
        return env
    }

    /// The variables a host gives each of its sessions, of both builds
    /// (#207). A host started from inside a session of AgentTerm (a test's
    /// host, a development build's, the tests themselves) has that
    /// session's: passed on, an agent in one of its sessions would report
    /// to the other host, or use its key (principle 7). The host sets its
    /// own build's afterwards; the other build's a session does not have.
    static let sessionsOwnVariables = [
        AppChannel.release.eventsVariable, AppChannel.dev.eventsVariable, AppChannel.release.usageVariable, AppChannel.dev.usageVariable,
        // Given by the hosts before 0.16.0, for their MCP server.
        "AGENTTERM_MCP",
    ]

    static func withoutTheOuterSessions(_ env: inout [String: String]) {
        for key in sessionsOwnVariables { env[key] = nil }
    }

    /// An empty folder for a session's zsh to read its startup files from,
    /// under XCTest.
    private static let testShellHome: URL = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agentterm-test-zdotdir", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// Arguments that start `command` through the login shell, or a plain
    /// login shell when `command` is nil. Going through the shell gives the
    /// program the same PATH the user has in a regular terminal.
    public static func shellArguments(command: String?, shell: String = shell) -> [String] {
        let name = (shell as NSString).lastPathComponent
        guard let command, !command.isEmpty else { return ["-" + name] }
        return [name, "-l", "-i", "-c", command]
    }

    /// Returns the Mac's own token, creating it on first use. It lets apps on
    /// this Mac talk to the host and is never given to another device. The
    /// file is readable by the user only.
    public static func loadOrCreateToken() throws -> String {
        let fm = FileManager.default
        if let data = fm.contents(atPath: tokenFile.path),
            let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
            token.count >= 32
        {
            return token
        }
        try fm.createDirectory(at: supportDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let token = DeviceRegistry.randomToken()
        guard fm.createFile(atPath: tokenFile.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return token
    }
}

/// Runs a short helper command and returns its standard output.
enum Subprocess {
    /// How a command ended (#52): three facts that one number cannot tell
    /// apart, since exit 15 and SIGTERM, which the timeout sends, are both 15.
    enum Ending: Equatable {
        /// It exited by itself, with this status.
        case exited(Int32)
        /// Something else killed it, with this signal.
        case signalled(Int32)
        /// It took longer than its timeout and was stopped.
        case timedOut
    }

    /// What a command printed and how it ended.
    struct Result {
        var ending: Ending
        var output: Data

        /// Its exit status, or -1 when it did not exit by itself: a check
        /// for a status is never met by a signal of the same number.
        var status: Int32 {
            if case .exited(let status) = ending { return status }
            return -1
        }
    }

    /// How long a command that reached its time limit, and everything it
    /// started, is given to end at SIGTERM before it is killed, and its
    /// output is read no more (#261).
    static let graceAfterTimeout: TimeInterval = 1

    /// Ends a command, with its group, when this process ends before it does
    /// (#369). Killed or crashed, this process can do nothing itself, and a
    /// command in a session of its own is told of nothing: zsh, whose output
    /// nobody reads any more, may then wait for itself for ever.
    ///
    /// A shell reads from a pipe that only this process writes to. The pipe
    /// closes with this process, however it ends.
    private struct Watch {
        private static let ended = "ended"
        private static let script = """
            read -r said; [ "$said" = \(ended) ] && exit
            kill -TERM -- "-$1"; kill -CONT -- "-$1"
            /bin/sleep \(Int(graceAfterTimeout)); kill -KILL -- "-$1"
            """

        private let watcher: pid_t
        private let writing: Int32

        /// Nil when it could not be started: the command still has its time
        /// limit.
        init?(group: pid_t) {
            var pipe: [Int32] = [0, 0]
            guard Darwin.pipe(&pipe) == 0 else { return nil }
            // Not passed on: whoever else had it would keep it open.
            _ = fcntl(pipe[1], F_SETFD, FD_CLOEXEC)
            _ = fcntl(pipe[1], F_SETNOSIGPIPE, 1)
            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            posix_spawn_file_actions_adddup2(&actions, pipe[0], STDIN_FILENO)
            posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
            posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
            var attributes: posix_spawnattr_t?
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID))
            // Its type is written out: the older Swift that CodeQL builds with
            // takes the list for one of C strings when it is mapped in place.
            let arguments: [String] = ["/bin/sh", "-c", Self.script, "sh", String(group)]
            let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
            defer { argv.forEach { free($0) } }
            // None of the user's environment: it needs none.
            let envp: [UnsafeMutablePointer<CChar>?] = [nil]
            var pid: pid_t = 0
            let spawned = posix_spawn(&pid, "/bin/sh", &actions, &attributes, argv, envp)
            close(pipe[0])
            guard spawned == 0 else {
                close(pipe[1])
                return nil
            }
            watcher = pid
            writing = pipe[1]
        }

        /// The command ended: there is nothing left to end.
        func commandEnded() {
            let said = Array("\(Self.ended)\n".utf8)
            _ = Darwin.write(writing, said, said.count)
            close(writing)
            let watcher = watcher
            DispatchQueue.global(qos: .utility).async {
                var status: Int32 = 0
                while waitpid(watcher, &status, 0) < 0 && errno == EINTR {}
            }
        }
    }

    /// - Parameters:
    ///   - mergeErrors: also capture what the command writes to standard error.
    ///   - input: what it reads, instead of nothing.
    ///
    /// Started with `posix_spawn` and waited for with `waitpid`: Foundation's
    /// `Process` took some 70 ms to start a command and to see it end (#21).
    ///
    /// The time limit holds (#261): the command runs in a session and a
    /// process group of its own, with no terminal, and at its limit the
    /// whole group is asked to end, then killed a moment later; its output
    /// is read no longer than that, also while a program it left behind
    /// in another group keeps it open. It does not outlive this process
    /// either (#369, `Watch`).
    static func run(
        _ executable: String, _ arguments: [String], cwd: String? = nil, timeout: TimeInterval = 10, mergeErrors: Bool = false,
        environment: [String: String]? = nil, input: Data? = nil
    ) -> Result? {
        var pipe: [Int32] = [0, 0]
        guard Darwin.pipe(&pipe) == 0 else { return nil }
        var stdin: [Int32] = [-1, -1]
        if input != nil, Darwin.pipe(&stdin) != 0 {
            close(pipe[0])
            close(pipe[1])
            return nil
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if input != nil {
            posix_spawn_file_actions_adddup2(&actions, stdin[0], STDIN_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        }
        posix_spawn_file_actions_adddup2(&actions, pipe[1], STDOUT_FILENO)
        if mergeErrors {
            posix_spawn_file_actions_adddup2(&actions, pipe[1], STDERR_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        }
        if let cwd { posix_spawn_file_actions_addchdir_np(&actions, cwd) }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Nothing of this process's but the three is passed on; a session
        // of its own, whose group can be ended as one.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID))

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = (environment ?? ProcessInfo.processInfo.environment).map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        close(pipe[1])
        if input != nil { close(stdin[0]) }
        guard spawned == 0 else {
            close(pipe[0])
            if input != nil { close(stdin[1]) }
            return nil
        }
        let watch = Watch(group: pid)
        if let input {
            let writing = stdin[1]
            // Set off on its own: a command that does not read it all must
            // not stop its output from being read.
            // A command that ends without reading it all is no signal here.
            _ = fcntl(writing, F_SETNOSIGPIPE, 1)
            DispatchQueue.global().async {
                input.withUnsafeBytes { buffer in
                    var offset = 0
                    while offset < buffer.count {
                        let n = Darwin.write(writing, buffer.baseAddress! + offset, buffer.count - offset)
                        if n > 0 { offset += n } else if n < 0 && errno == EINTR { continue } else { break }
                    }
                }
                close(writing)
            }
        }

        // Stopped when it takes too long, with its group; never once it was
        // reaped, when its number may be another program's.
        let lock = NSLock()
        var reaped = false
        var stopped = false
        let timer = DispatchWorkItem {
            lock.lock()
            defer { lock.unlock() }
            guard !reaped else { return }
            stopped = true
            kill(-pid, SIGTERM)
            kill(-pid, SIGCONT)
            DispatchQueue.global().asyncAfter(deadline: .now() + graceAfterTimeout) {
                lock.lock()
                defer { lock.unlock() }
                if !reaped { kill(-pid, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        // Read before waiting so a full pipe cannot stall the child; no
        // longer than the limit and the grace after it.
        let lastRead = Date().addingTimeInterval(timeout + graceAfterTimeout + 0.5)
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let left = lastRead.timeIntervalSinceNow
            guard left > 0 else { break }
            var ready = pollfd(fd: pipe[0], events: Int16(POLLIN), revents: 0)
            let polled = poll(&ready, 1, Int32(min(left * 1000, Double(Int32.max)).rounded(.up)))
            if polled < 0 && errno == EINTR { continue }
            if polled <= 0 { break }
            let count = read(pipe[0], &buffer, buffer.count)
            if count > 0 {
                output.append(buffer, count: count)
            } else if count < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        close(pipe[0])
        // Seen to end but not reaped, so that its number is still its own
        // while the timer may yet signal its group; reaped once it cannot.
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) < 0 && errno == EINTR {}
        lock.lock()
        reaped = true
        let timedOut = stopped
        lock.unlock()
        timer.cancel()
        // Before it is reaped too: its number is still its own.
        watch?.commandEnded()
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        let signal = status & 0x7f
        // Stopped at its timeout whatever it then did with the signal: a
        // command may catch SIGTERM and exit with a status of its own.
        if timedOut { return Result(ending: .timedOut, output: output) }
        return Result(ending: signal == 0 ? .exited((status >> 8) & 0xff) : .signalled(signal), output: output)
    }
}
#endif

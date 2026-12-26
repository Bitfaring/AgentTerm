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

    /// Where an agent that writes a commit message runs: a folder of the
    /// host's own, so the run leaves nothing in the project.
    public static var commitWriterDirectory: URL { supportDirectory.appendingPathComponent("commit-writer", isDirectory: true) }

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
        keepGitOffTheirConfiguration(&env)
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
        HostServer.agentShellsVariable,
    ]

    static func withoutTheOuterSessions(_ env: inout [String: String]) {
        for key in sessionsOwnVariables { env[key] = nil }
    }

    /// Under XCTest, git reads no global configuration: the identity, hooks
    /// and signing of the person running the tests are theirs, and a test
    /// sets in its repository what it needs.
    static func keepGitOffTheirConfiguration(_ env: inout [String: String]) {
        if LoginShellPath.underTests { env["GIT_CONFIG_GLOBAL"] = "/dev/null" }
    }

    /// What every command the host starts by itself is given, a session's
    /// program not among them: the gits it starts take no lock they can do
    /// without (`GIT_OPTIONAL_LOCKS=0`). Asked for a status, git otherwise
    /// rewrites the index when a file's time changed, holding `index.lock`
    /// meanwhile; the host asks whenever a file changes, and a commit made
    /// in a terminal in that moment, by the user or by an agent, failed
    /// with "Unable to create index.lock". A git that has to write, a
    /// commit or an add the user asked for, still takes its lock.
    ///
    /// `git diff` rewrites the index too, whatever that says, when it finds
    /// files whose time changed and whose text did not: it is told not to
    /// (`diff.autoRefreshIndex=false`), after whatever settings the
    /// environment already carries.
    static func forTheHostsOwnCommands(_ env: inout [String: String]) {
        keepGitOffTheirConfiguration(&env)
        env["GIT_OPTIONAL_LOCKS"] = "0"
        let count = env["GIT_CONFIG_COUNT"].flatMap(Int.init) ?? 0
        env["GIT_CONFIG_KEY_\(count)"] = "diff.autoRefreshIndex"
        env["GIT_CONFIG_VALUE_\(count)"] = "false"
        env["GIT_CONFIG_COUNT"] = String(count + 1)
    }

    /// What a command the host runs for the user through their login shell
    /// is given, as a worktree's setup command or `gh`: the host's own
    /// environment, and under XCTest none of the user's startup files, as
    /// a session's shell (`sessionEnvironment`). Nil: the host's own.
    static var loginShellCommandEnvironment: [String: String]? {
        guard LoginShellPath.underTests else { return nil }
        var env = ProcessInfo.processInfo.environment
        env["ZDOTDIR"] = testShellHome.path
        withoutTheOuterSessions(&env)
        return env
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

    /// Asks a command to end. One that the terminal stopped (a shell that
    /// reached for the terminal the host was started from) does not get the
    /// signal until it is let go on, so it is.
    static func end(_ pid: pid_t) {
        kill(pid, SIGTERM)
        kill(pid, SIGCONT)
    }

    /// The programs running in the session a program leads, itself among them.
    static func session(of leader: pid_t) -> [pid_t] {
        let room = proc_listallpids(nil, 0)
        guard room > 0 else { return [leader] }
        var pids = [pid_t](repeating: 0, count: Int(room) + 64)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard found > 0 else { return [leader] }
        return pids.prefix(Int(found)).filter { $0 > 0 && getsid($0) == leader }
    }

    /// A command that was started and runs by itself, to be stopped or
    /// waited for: an agent that writes a commit message, which takes as
    /// long as it takes and can be given up on.
    ///
    /// It runs in a session of its own, without the terminal the host may
    /// have been started from. A login shell that is interactive and finds
    /// itself at the head of a process group with a terminal takes that
    /// terminal for its own; from the background it is stopped for it, and
    /// neither runs its command nor ends.
    final class Started {
        let pid: pid_t
        private let lock = NSLock()
        private var status: Int32?
        /// The programs seen in its session once it was asked to end.
        private var seen: [pid_t] = []

        fileprivate init(pid: pid_t) { self.pid = pid }

        /// Whether it has not ended yet.
        var isRunning: Bool {
            lock.lock()
            defer { lock.unlock() }
            guard status == nil else { return false }
            var found: Int32 = 0
            if waitpid(pid, &found, WNOHANG) == pid { status = found }
            return status == nil
        }

        /// Asks it to end, unless it has: its number may be another
        /// program's once it was waited for.
        ///
        /// With everything it started: it is the first of a session of its
        /// own, and every program of that session is asked to end. An
        /// interactive shell takes no notice of being asked, and where it
        /// stays the parent of the program it runs, that program would
        /// otherwise go on to its own end. A shell that is still there a
        /// moment later is told its terminal is gone, which it does heed,
        /// and what is there after three seconds is killed: also when the
        /// shell itself ended at once, since what it started may not have.
        func stop() {
            lock.lock()
            defer { lock.unlock() }
            guard status == nil else { return }
            seen = Subprocess.session(of: pid)
            for member in seen where member != pid { Subprocess.end(member) }
            Subprocess.end(pid)
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { [self] in
                lock.lock()
                defer { lock.unlock() }
                // Not waited for here: its number stays its own until `wait`.
                guard status == nil else { return }
                seen += Subprocess.session(of: pid).filter { !seen.contains($0) }
                guard !hasExited else { return }
                kill(pid, SIGHUP)
                kill(pid, SIGCONT)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [self] in
                lock.lock()
                defer { lock.unlock() }
                if status == nil {
                    // Not waited for yet, so the session is still its own:
                    // everything in it, what was started since too.
                    for member in Subprocess.session(of: pid) { kill(member, SIGKILL) }
                } else {
                    // Waited for: its number may be another program's now.
                    // What was seen in its session and is there still.
                    for member in seen where member != pid && getsid(member) == pid { kill(member, SIGKILL) }
                }
            }
        }

        /// Whether it ended, without waiting for it: its number stays its
        /// own. Called with the lock held.
        private var hasExited: Bool {
            var info = siginfo_t()
            return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
        }

        /// Waits for it to end, and says how it did.
        @discardableResult
        func wait() -> Ending {
            // Seen to end before it is reaped, so that `stop` never signals
            // a number the system has given to another program.
            var info = siginfo_t()
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) < 0 && errno == EINTR {}
            lock.lock()
            defer { lock.unlock() }
            if status == nil {
                var found: Int32 = 0
                while waitpid(pid, &found, 0) < 0 && errno == EINTR {}
                status = found
            }
            let signal = (status ?? 0) & 0x7f
            return signal == 0 ? .exited(((status ?? 0) >> 8) & 0xff) : .signalled(signal)
        }
    }

    /// Starts a command by itself, with nothing to read and nowhere to
    /// write, in a session of its own. Nil when it could not be started.
    static func start(_ executable: String, _ arguments: [String], cwd: String? = nil, environment: [String: String]? = nil) -> Started? {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        if let cwd { posix_spawn_file_actions_addchdir_np(&actions, cwd) }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID))
        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        var given = environment ?? ProcessInfo.processInfo.environment
        HostEnvironment.forTheHostsOwnCommands(&given)
        let envp: [UnsafeMutablePointer<CChar>?] = given.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        guard posix_spawn(&pid, executable, &actions, &attributes, argv, envp) == 0 else { return nil }
        return Started(pid: pid)
    }

    /// Runs a command and hands over what it prints as it prints it, a
    /// piece at a time, on the calling thread (#45): a search gives its
    /// first results while it goes on. `taken` returns false to have the
    /// command ended there, and so does `isCancelled` returning true,
    /// asked also while the command prints nothing (#50). Nil when it
    /// could not be started.
    @discardableResult
    static func stream(
        _ executable: String, _ arguments: [String], cwd: String? = nil, environment: [String: String]? = nil, isCancelled: (() -> Bool)? = nil,
        taken: (Data) -> Bool
    ) -> Ending? {
        var pipe: [Int32] = [0, 0]
        guard Darwin.pipe(&pipe) == 0 else { return nil }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, pipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        if let cwd { posix_spawn_file_actions_addchdir_np(&actions, cwd) }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        var given = environment ?? ProcessInfo.processInfo.environment
        HostEnvironment.forTheHostsOwnCommands(&given)
        let envp: [UnsafeMutablePointer<CChar>?] = given.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        close(pipe[1])
        guard spawned == 0 else {
            close(pipe[0])
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var ended = false
        while true {
            // Looked at between reads, and every tenth of a second while it
            // prints nothing: not wanted any more, it is ended there.
            if let isCancelled {
                var ready = pollfd(fd: pipe[0], events: Int16(POLLIN), revents: 0)
                let polled = poll(&ready, 1, 100)
                if polled < 0, errno == EINTR { continue }
                if isCancelled() {
                    end(pid)
                    ended = true
                    break
                }
                if polled == 0 { continue }
            }
            let count = read(pipe[0], &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            if !taken(Data(buffer[0..<count])) {
                // Enough was had: it is not waited on to print the rest.
                end(pid)
                ended = true
                break
            }
        }
        close(pipe[0])
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        let signal = status & 0x7f
        if ended { return .signalled(SIGTERM) }
        return signal == 0 ? .exited((status >> 8) & 0xff) : .signalled(signal)
    }

    /// How long a command that reached its time limit, and everything it
    /// started, is given to end at SIGTERM before it is killed, and its
    /// output is read no more (#261).
    static let graceAfterTimeout: TimeInterval = 1

    /// - Parameters:
    ///   - mergeErrors: also capture what the command writes to standard error.
    ///   - input: what it reads, instead of nothing.
    ///   - forTheHost: whether it is one of the host's own commands, given
    ///     `forTheHostsOwnCommands`, or the user's, given `environment` as
    ///     it is.
    ///
    /// Started with `posix_spawn` and waited for with `waitpid`: Foundation's
    /// `Process` took some 70 ms to start a command and to see it end, which
    /// a git action or a look at the changes runs several of (#21).
    ///
    /// The time limit holds (#261): the command runs in a session and a
    /// process group of its own, with no terminal, and at its limit the
    /// whole group is asked to end, then killed a moment later; its output
    /// is read no longer than that, also while a program it left behind
    /// in another group keeps it open.
    static func run(
        _ executable: String, _ arguments: [String], cwd: String? = nil, timeout: TimeInterval = 10, mergeErrors: Bool = false,
        environment: [String: String]? = nil, input: Data? = nil, forTheHost: Bool = true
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
        var given = environment ?? ProcessInfo.processInfo.environment
        if forTheHost { HostEnvironment.forTheHostsOwnCommands(&given) }
        let envp: [UnsafeMutablePointer<CChar>?] = given.map { strdup("\($0.key)=\($0.value)") } + [nil]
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

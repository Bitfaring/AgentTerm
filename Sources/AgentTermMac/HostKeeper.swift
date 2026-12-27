import AgentTermHost
import AgentTermProtocol
import AgentTermTelemetry
import Foundation

/// This Mac's own host, as a program: starts it, watches how it ends, says
/// whose it is, and stops starting it when it keeps dying. The connection
/// to it is `AppModel`'s.
@MainActor
final class HostKeeper: ObservableObject {
    let port = ProcessInfo.processInfo.environment["AGENTTERM_PORT"].flatMap(UInt16.init) ?? agenttermDefaultPort
    /// Asked to stop: its going then is not a death.
    private var isStopping = false
    /// Started once since it last answered, or since the user asked.
    private var isLaunched = false

    /// When this Mac's host died lately, as the app saw it go. A host that
    /// dies this often within a minute is not started again by itself.
    private var deaths: [Date] = []
    /// Three times in sixty seconds, as the host counts too.
    static let deathsThatBreak = HostMarker.deathsThatBreak
    static let deathWindow = HostMarker.deathWindow
    /// True when the host died too often to be started again by itself.
    @Published private(set) var isBroken = false
    /// How often it died within the minute, for saying so.
    @Published private(set) var recentDeaths = 0
    /// How the last host this app started ended, in words, once it has.
    @Published private(set) var lastExit: String?
    /// The host this app started last, and whether it ever answered.
    private var launched: pid_t?
    private var launchedAnswered = false
    /// Counts the starts, so that what is learnt of one that is over is dropped.
    private var launchCount = 0
    /// Why the host this app started could not be started: it ended
    /// before it ever answered.
    private var launchFailure: String?

    /// What the launch screen says when the host keeps dying.
    var brokenReason: String {
        var text = "It stopped unexpectedly \(recentDeaths) times within a minute, so it is not started again by itself."
        if let lastExit { text += " The last time, \(lastExit)." }
        text += " Try Again starts it; its log is \((DaemonLauncher.logFile.path as NSString).abbreviatingWithTildeInPath)."
        return text
    }

    /// Stops the host that is running, for this app's own to be started in
    /// its place. Its sessions end with it.
    func restart(refused: @escaping (String?) -> Void) {
        other = nil
        otherPID = nil
        isLaunched = false
        let port = port
        DispatchQueue.global(qos: .userInitiated).async {
            let listener = DaemonLauncher.listener(onPort: port)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // Never a program that is not a host (#204); and nothing
                // stopped is said, and not counted as stopping (#306): the
                // next time the host dies is a death.
                let restart = DaemonLauncher.restart(of: listener)
                guard case .stop(let pid) = restart else {
                    refused(restart.refusal(port: port))
                    return
                }
                self.isStopping = true
                DispatchQueue.global(qos: .userInitiated).async { DaemonLauncher.stop(pid) }
            }
        }
    }

    /// What listens on this Mac's port when it is not the host this app
    /// ships with.
    enum PortHolder: Equatable {
        /// The host of another copy of AgentTerm, by its path. It may be an
        /// older version.
        case otherCopysHost(path: String)
        /// A program that is not an AgentTerm host at all (#204), by its
        /// name: a proxy in front of the host, say. The app never stops it.
        case otherProgram(name: String, port: UInt16)
    }

    /// Set when what answered on this Mac's port is not the host this app
    /// ships with.
    @Published private(set) var other: PortHolder?
    /// The other copy's host, which Use This App's Host stops; never set
    /// for a program that is not a host.
    private var otherPID: pid_t?

    /// Looks at which program is the host, off the main thread.
    func checkWhose() {
        let port = port
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let listener = DaemonLauncher.listener(onPort: port)
            let foreign = listener.flatMap { DaemonLauncher.isBundled($0.path) ? nil : $0 }
            // Another copy's host is an `agenttermd`; anything else is said
            // by its name, and is not offered to be stopped (#204).
            let holder: PortHolder? = foreign.map {
                DaemonLauncher.isAHost($0.path)
                    ? .otherCopysHost(path: $0.path) : .otherProgram(name: ($0.path as NSString).lastPathComponent, port: port)
            }
            DispatchQueue.main.async {
                self?.other = holder
                self?.otherPID = foreign.flatMap { DaemonLauncher.isAHost($0.path) ? $0.pid : nil }
            }
        }
    }

    /// Stops the other copy's host, for this app's own to be started in its
    /// place. The sessions the other host holds end with it.
    func replaceOther() -> Bool {
        guard let pid = otherPID else { return false }
        isStopping = true
        other = nil
        otherPID = nil
        // The connection closes when the host goes; reconnecting then
        // starts the bundled one.
        isLaunched = false
        DaemonLauncher.stop(pid)
        return true
    }

    /// Another Mac is looked at, or this one again.
    func left() {
        other = nil
        otherPID = nil
        isLaunched = false
    }

    /// A host answered. The one the app started, itself or through launchd,
    /// is the one that does.
    func answered() {
        isBroken = false
        launchedAnswered = true
        // A host that is lost later is started again: until 0.6.0 this
        // stayed set, and only the first host that was lost ever was.
        isLaunched = false
    }

    /// The connection closed; `wasInUse`: to this Mac's host, after it had
    /// answered. It went away then, and when nobody asked it to stop, it
    /// died: a host that stops as asked removes its marker first, one that
    /// was killed or crashed cannot.
    func connectionClosed(wasInUse: Bool) {
        if wasInUse, !isStopping, HostMarker.exists(in: HostEnvironment.supportDirectory, port: port) {
            Telemetry.shared.recordProblem(.hostExitedUnexpectedly)
            let now = Date()
            deaths = deaths.filter { now.timeIntervalSince($0) < Self.deathWindow } + [now]
        }
        isStopping = false
    }

    /// Has the host started when it is not yet, and says why there is no
    /// use in waiting for it, when there is none.
    func startIfNeeded() -> String? {
        // Broken means three times in sixty seconds: then it is not started
        // again by itself, and the user is told why, with Try Again.
        if deaths.count >= Self.deathsThatBreak {
            recentDeaths = deaths.count
            isBroken = true
            // Nor by launchd, which would start it again ten seconds later.
            if let item = DaemonLauncher.bundledExecutable.flatMap(loginItem) {
                DispatchQueue.global(qos: .utility).async { if item.jobState()?.pid == nil { item.unload() } }
            }
            return brokenReason
        }
        if !isLaunched, let executable = DaemonLauncher.bundledExecutable {
            isLaunched = true
            launch(executable)
        }
        // It ended before it ever answered: waiting longer will not help.
        return launchFailure.map { "The AgentTerm host could not be started: \($0)." }
    }

    /// What is said once it was waited for long enough.
    func noAnswer(_ reason: String?) -> String {
        DaemonLauncher.bundledExecutable == nil
            ? "This copy of AgentTerm has no host program (agenttermd) next to it to start."
            : "The AgentTerm host does not answer on port \(port)\(reason.map { ": \($0)" } ?? ".")"
    }

    /// The user asked: whatever happened before starts over, also for the
    /// host, which counts the deaths it is told of too.
    func startOver(isOnScreen: Bool) {
        isLaunched = false
        deaths = []
        if isOnScreen { HostMarker.forgetDeaths(in: HostEnvironment.supportDirectory, port: port) }
        isBroken = false
        launchFailure = nil
    }

    /// Starts this Mac's host when the app opens on another Mac. Nothing
    /// else would: connecting to it is what starts it otherwise, and its
    /// phones and the other Macs reach this Mac through it all the same.
    func startBeside() {
        guard let executable = DaemonLauncher.bundledExecutable else { return }
        let arguments = ["--port", String(port)]
        let port = port
        DispatchQueue.global(qos: .utility).async {
            guard DaemonLauncher.listener(onPort: port) == nil else { return }
            // Through launchd while Start at Login is on, as always.
            let item = LoginItem.forHost(executable: executable, arguments: arguments)
            guard case .spawned(let pid) = DaemonLauncher.startHost(executable: executable, arguments: arguments, loginItem: item).start else { return }
            // Only to take it off the system's books when it ends.
            DaemonLauncher.watch(pid) { _ in }
        }
    }

    /// The launch agent of this app's host, nil for an app with a state
    /// folder of its own.
    private func loginItem(_ executable: String) -> LoginItem? {
        LoginItem.forHost(executable: executable, arguments: ["--port", String(port)])
    }

    /// Starts this Mac's host, and watches it: how it ends is what the app
    /// says when it cannot be started, or keeps stopping. While Start at
    /// Login is on, launchd starts it (`DaemonLauncher.startHost`), so the
    /// host has one owner; the app learns from launchd how it ended.
    private func launch(_ executable: String) {
        launchFailure = nil
        launchedAnswered = false
        launched = nil
        launchCount += 1
        let count = launchCount
        let arguments = ["--port", String(port)]
        let item = loginItem(executable)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (start, lastExit) = DaemonLauncher.startHost(executable: executable, arguments: arguments, loginItem: item)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.launchCount == count else {
                        if case .spawned(let pid) = start { DaemonLauncher.watch(pid) { _ in } }
                        return
                    }
                    // How the host launchd ran last ended: launchd started
                    // it again, or was about to.
                    if let lastExit { self.lastExit = DaemonLauncher.describe(exitStatus: lastExit, log: item?.log) }
                    switch start {
                    case .spawned(let pid): self.watchSpawned(pid)
                    case .launchd: if let item { self.watchLaunchd(item, count: count) }
                    case .running: if let item { self.watchLaunchd(item, count: count, startIfGone: executable) }
                    case .failed(let why): self.launchFailure = why
                    }
                }
            }
        }
    }

    private func watchSpawned(_ pid: pid_t) {
        launched = pid
        DaemonLauncher.watch(pid) { [weak self] status in
            MainActor.assumeIsolated {
                guard let self, self.launched == pid else { return }
                let how = DaemonLauncher.describe(exitStatus: status)
                self.lastExit = how
                // One that ended before it ever answered could not be
                // started: that is said at once, with its reason.
                if !self.launchedAnswered { self.launchFailure = how }
            }
        }
    }

    /// The same for a host launchd started, which is not this app's child:
    /// launchd is asked how it is doing until it answers. One that ended
    /// before it ever answered could not be started, and launchd would
    /// only try again every ten seconds: it is said at once, with its
    /// reason, and launchd is told to stop until Try Again.
    ///
    /// `startIfGone`: the host launchd was running when the app looked may
    /// have been the one that just died, not yet seen to end. Gone, it is
    /// started afresh rather than left to launchd's ten seconds.
    private func watchLaunchd(_ item: LoginItem, count: Int, look: Int = 1, startIfGone executable: String? = nil) {
        guard look <= 30 else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { [weak self] in
            let state = item.jobState()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.launchCount == count, !self.launchedAnswered else { return }
                    // Gone, and long enough after the start that launchd has
                    // run it: it ended. Status 0 too: a host that keeps
                    // dying does not run, and exits cleanly so launchd leaves it.
                    if let executable, state?.pid == nil {
                        self.launch(executable)
                        return
                    }
                    if let state, state.pid == nil, state.lastExitStatus != 0 || look >= 3 {
                        let how = DaemonLauncher.describe(exitStatus: state.lastExitStatus, log: item.log)
                        self.lastExit = how
                        self.launchFailure = how
                        DispatchQueue.global(qos: .utility).async { item.unload() }
                        return
                    }
                    self.watchLaunchd(item, count: count, look: look + 1, startIfGone: executable)
                }
            }
        }
    }
}

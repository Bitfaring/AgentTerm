#if os(macOS)
import AgentTermProtocol
import Foundation
import Network

/// Owns every terminal session and serves them to clients over WebSocket.
///
/// All state is confined to one serial queue.
public final class HostServer {
    public struct Configuration {
        public var port: UInt16
        public var token: String
        /// Also listen on the Mac's Tailscale address so paired phones can connect.
        /// The protocol version the host says it speaks. Only tests change
        /// it, to see what a client does with a host of another release.
        public var protocolVersion = agenttermProtocolVersion
        /// The release the host says it is from. Only tests change it, to
        /// see what the Mac does with a host left from another release (#121).
        public var release = AppVersion.current
        /// What the host says it is built from; tests change it (#121).
        public var revision = AppVersion.hostRevision
        public var listenOnTailscale: Bool
        /// Bytes of recent output kept per session, for a client that comes
        /// back after losing its connection: it is sent what it missed.
        public var scrollbackLimit: Int
        /// Lines above the screen kept per session and sent, with the
        /// screen, to a client that attaches.
        public var screenLines = Self.screenLinesKept
        /// The same as every host has it, for an app that counts on them.
        public static let screenLinesKept = 10_000
        /// A folder to take the agents' programs from, for tests: a
        /// session's command that starts with an agent's name then runs the
        /// program of that name in here, not the installed one the shell
        /// would find.
        public var agentsDirectory: String?
        /// What starts this host at login, for a host that can be. Nil for
        /// one that cannot: clients then show no switch for it.
        public var loginItem: LoginItem?
        /// Overrides agent detection, mainly for tests.
        public var detectAgents: () -> [AgentInfo]
        /// Where the shared folder list is saved. `nil` keeps it in memory only.
        public var foldersFile: URL?
        /// Where paired devices are saved. `nil` keeps them in memory only.
        public var devicesFile: URL?
        /// Home folder whose agent files name the conversations.
        public var home: String
        /// Where those reports are kept, one file per session, and what the
        /// agents' hooks tell of each session (`AgentHooks`).
        public var usageDirectory: URL?
        /// How long since a key or the pointer was used on the Mac, in
        /// seconds; nil when that is not known. A test stands one in.
        public var idleSeconds: () -> TimeInterval? = { MacUse.idleSeconds() }
        /// Asks the agents' services what their accounts have left. `nil`
        /// asks nobody, which is what tests want.
        public var fetchAccountUsage: ((String) -> AccountUsage?)?
        /// Whether the Mac is plugged in. Tests say so themselves.
        public var isOnPower: () -> Bool = { PowerSource.isOnPower }
        /// Takes or lets go of the hold that keeps the Mac awake (whether to
        /// hold, whether the display too) and says whether it is held. Nil
        /// for macOS's own; a test stands in one that refuses.
        public var holdAwake: ((_ held: Bool, _ display: Bool) -> Bool)?
        /// How often sessions are named and measured, in seconds. Tests
        /// shorten it.
        public var refreshInterval: TimeInterval = 6
        /// How often the Tailscale address is looked for and listened on.
        public var tailscaleInterval: TimeInterval = 15
        /// The Tailscale address, for a test: nil asks Tailscale.
        public var tailscaleAddress: (() -> String?)?
        /// The local network's addresses, for a test: nil asks the Mac.
        public var localAddresses: (() -> [String])?
        /// Which ways the user has this Mac listen. Nil keeps none.
        public var remoteWaysFile: URL?
        /// How the host stops itself when it can no longer be reached
        /// (#274): it ends, and whoever started it starts it again.
        public var stopItself: () -> Void = { exit(EXIT_FAILURE) }
        /// How long an agent's hooks have to be heard from
        /// before its session says they are missing (#129). Tests shorten it.
        public var linkGrace: TimeInterval = 20
        /// How long an agent's notice waits before it is a notification
        /// (`Notice.alertDelay`, #322). Tests shorten it.
        public var alertDelay: TimeInterval = Notice.alertDelay
        /// How long the Live Activity is kept, updated, with nothing
        /// working or waiting (`LiveActivityRule.keptIdle`). Tests shorten it.
        public var activityKeptIdle: TimeInterval = LiveActivityRule.keptIdle
        /// The relay that passes notices on to Apple for devices that are
        /// away (#66). Nil sends none: a development build, a test.
        public var pushRelay: URL?
        /// Where the devices that are told through Apple are kept, with
        /// their keys. Nil keeps them in memory only.
        public var pushesFile: URL?
        /// How the relay is asked; tests stand one in. Nil asks it over
        /// the network.
        public var pushTransport: PushCenter.Transport?
        /// Where the notices of the last 30 days are kept (#66). Nil keeps
        /// them in memory only.
        public var noticesFile: URL?
        /// How long after a session's output the program in front of its shell
        /// is looked at, for an agent typed by hand (#129). Tests shorten it.
        public var foregroundInterval: TimeInterval = 2
        /// Adds AgentTerm's hooks to the agents' own
        /// configuration when a client asks (#129). Nil does nothing: a
        /// test's host.
        public var agentSetup: AgentSetup?
        /// The time. A test sets its own clock.
        public var now: () -> Date = Date.init
        /// Where the host notes that it is running (`HostMarker`), so the
        /// host after it can tell that it died, and keeps the reports of
        /// parts that stopped until someone has seen them (`FailureLog`).
        /// Nil does neither.
        public var stateDirectory: URL?

        public init(
            port: UInt16 = agenttermDefaultPort,
            token: String,
            listenOnTailscale: Bool = true,
            scrollbackLimit: Int = 256 * 1024,
            loginItem: LoginItem? = nil,
            detectAgents: @escaping () -> [AgentInfo] = AgentDetector.detect,
            foldersFile: URL? = nil,
            devicesFile: URL? = nil,
            home: String = NSHomeDirectory(),
            usageDirectory: URL? = nil,
            fetchAccountUsage: ((String) -> AccountUsage?)? = nil
        ) {
            self.port = port
            self.token = token
            self.listenOnTailscale = listenOnTailscale
            self.scrollbackLimit = scrollbackLimit
            self.loginItem = loginItem
            self.detectAgents = detectAgents
            self.foldersFile = foldersFile
            self.devicesFile = devicesFile
            self.home = home
            self.usageDirectory = usageDirectory
            self.fetchAccountUsage = fetchAccountUsage
        }
    }

    public enum StartError: Error, CustomStringConvertible {
        case listenerFailed(String)
        /// The hosts before this one died too often within a minute
        /// (`HostMarker.deathsThatBreak`): it is not to run until the user
        /// asks. A host that gets this exits with status 0, so that launchd
        /// does not start it again either.
        case keepsDying(Int)

        public var description: String {
            switch self {
            case .listenerFailed(let reason): return "could not listen: \(reason)"
            case .keepsDying(let count):
                return "the host stopped unexpectedly \(count) times within a minute, so it is not started again until AgentTerm is opened and asked to"
            }
        }
    }

    private final class Client {
        let id: ClientID
        let connection: NWConnection
        /// The way it came; nil on the loopback interface.
        let way: RemoteWay?
        var isLocal: Bool { way == nil }
        /// Opens what it says and seals what it is told, once it has a
        /// channel (`SecureChannel`).
        var receiver: SecureReceiver?
        var sender: SecureSender?
        /// What it called itself when it said hello: "Mac" for the Mac's own
        /// app, a device's name for a device.
        var name = ""
        /// It was refused and is being let go: nothing more of it is read.
        var refused = false
        /// What the device said it is (#157); nil when it did not.
        var kind: DeviceKind?
        var identity: DeviceRegistry.Identity?
        var attached: Set<SessionID> = []
        /// Sessions whose screen is being written out for this client, with
        /// the output that came since, sent once the screen is.
        var awaitingScreen: [SessionID: (attach: Int, output: [DataFrame])] = [:]
        /// A Mac app that says it is in front: someone is at the Mac.
        var inFront = false
        /// A device that says its app went to the background
        /// (`deviceInBackground`, #190): away, though iOS may keep its
        /// connection open while it is suspended. What it is told goes
        /// through Apple until it is in front again.
        var inBackground = false
        /// The same device connected again since (#233): this connection
        /// may be one the device left behind, say when it changed networks,
        /// which nothing told the host is gone. The newest one says whether
        /// the device is in front; this one counts as away.
        var superseded = false
        /// Away, as far as notices and the Live Activity go.
        var away: Bool { inBackground || superseded }
        /// Numbers the large messages sent in pieces.
        var nextMessage: UInt32 = 0
        /// Joins a large message the client sends in pieces (#289).
        var joiner = MessageParts.Joiner()
        /// A message of the client's refused as too large: its pieces left.
        var refusedMessage: UInt32?
        /// Bytes handed to the connection and not yet sent (#270).
        var unsent = 0
        /// The sessions whose output it is not sent while it does not read,
        /// with how far into each it has all (#270): it is caught up from
        /// there once it reads again.
        var behind: [SessionID: Int] = [:]

        var authenticated: Bool { identity != nil }
        /// The Mac's own apps may pair and revoke devices.
        var isAdmin: Bool { identity == .local }
        /// A paired device: the user's, from afar.
        var isDevice: Bool { if case .device = identity { return true } else { return false } }

        init(id: ClientID, connection: NWConnection, way: RemoteWay?) {
            self.id = id
            self.connection = connection
            self.way = way
        }
    }

    private final class Session {
        var info: SessionInfo
        let process: PTYProcess
        var arbiter: SizeArbiter
        /// The session's screen, which a client that attaches is sent. Only
        /// used on `mirrorQueue`: writing it out for a client that attaches
        /// takes tens of milliseconds for a long session, which the queue
        /// every session's output goes through must not wait for (#21).
        let mirror: ScreenMirror
        let mirrorQueue: DispatchQueue
        /// Whether its lines are to be packed soon. Only used on `mirrorQueue`.
        private var isPackingAsked = false
        /// Bytes of output handed to the mirror and not yet fed to it.
        var mirrorBacklog = 0
        /// The last of the raw output, for a client that was here before.
        var scrollback: RecentOutput
        /// Where the end of `scrollback` is in all the session ever wrote.
        /// It starts at a number of its own rather than at nothing: session
        /// numbers start over when the host does, and a client that comes
        /// back with a place in a session of before must not be taken to
        /// have a place in this one.
        var written = Int.random(in: 0..<(1 << 40))
        /// Its program was asked to end (the tab closed, the host stopping):
        /// a signal it then dies of is not reported.
        var endAsked = false
        /// What the status line relay could not save was reported.
        var usageFailureReported = false
        /// The last event its agent's hooks saved, as read.
        var lastEvent: Data?
        /// Since when its agent runs: the session's start, or when one typed
        /// in it was found (#129). Its hooks have until a grace after
        /// it to be heard from.
        var agentSince: Date?
        var firstPromptInput = FirstPromptInput()
        var firstPromptAt: Date?
        /// What is to be typed into it, without Return, once its shell has
        /// written something: then it is at its prompt (`CreateRequest.typed`).
        var pendingTyped: String?
        /// What Settings > Shell has run first in it, typed with Return
        /// once it shows its prompt, as a person would.
        var pendingStartup: String?
        /// It was started as a shell, not with a command of its own.
        var isShell = true

        init(info: SessionInfo, process: PTYProcess, screenLines: Int, recentOutput: Int) {
            self.scrollback = RecentOutput(limit: recentOutput)
            self.info = info
            self.process = process
            self.mirror = ScreenMirror(size: info.size, scrollback: screenLines)
            self.mirrorQueue = DispatchQueue(label: "agentterm.screen.\(info.id)")
            self.arbiter = SizeArbiter(fallback: info.size)
        }

        /// Packs the lines above the screen in a while, once for all that is
        /// written until then, so nothing runs for a session that is quiet.
        /// Called on `mirrorQueue`, after what leaves lines unpacked: output,
        /// another size, or the screen being written out.
        func packLinesLater() {
            guard !isPackingAsked else { return }
            isPackingAsked = true
            mirrorQueue.asyncAfter(deadline: .now() + HostServer.packingDelay) { [weak self] in
                guard let self else { return }
                self.isPackingAsked = false
                self.mirror.compress()
            }
        }
    }

    private let configuration: Configuration
    private let queue = DispatchQueue(label: "agentterm.host")
    private let detectionQueue = DispatchQueue(label: "agentterm.host.detect")
    /// File reading for clients, kept off the queue that moves terminal bytes.
    private let workQueue = DispatchQueue(label: "agentterm.host.work", qos: .userInitiated, attributes: .concurrent)

    private var listeners: [String: NWListener] = [:]
    /// The way each address but loopback's is listened on for.
    private var listenerWays: [String: RemoteWay] = [:]
    /// The failures told of listeners, by address, until they listen.
    private var listenerFailures: [String: String] = [:]
    /// The ways the user has this Mac listen.
    private var ways = waysAtFirst
    private var tailscaleTimer: DispatchSourceTimer?
    private var summaryTimer: DispatchSourceTimer?
    /// Files of the host's that could not be read and were set aside, told
    /// of once it runs (#273).
    private var setAsideAtStart: [(what: String, at: URL)] = []
    private var summarizing = false
    /// What each agent's account has left, and when its service was last asked.
    private var accountUsage: [String: AccountUsage] = [:]
    private var accountAsked: [String: Date] = [:]
    private var accountAsking: Set<String> = []
    /// Services are asked this often while an agent has a session.
    private static let accountInterval: TimeInterval = 300
    private var clients: [ClientID: Client] = [:]
    private var sessions: [SessionID: Session] = [:]
    private var nextClientID: ClientID = 1
    private var nextSessionID: SessionID = 1
    private var agents: [AgentInfo]?
    private var agentWaiters: [ClientID] = []
    private var detecting = false
    private var boundPort: UInt16 = 0
    private var folders: [String] = []
    private let registry: DeviceRegistry
    /// Parts that stopped without being asked to, until the user has seen
    /// them on one of the clients.
    private var failures: [PartFailure] = []

    /// What a session's agent said or asks that the user has seen on one
    /// device (#60), for the devices that connect later.
    private var noticesSeen: [SessionID: AgentState] = [:]
    /// The devices told through Apple while they are away (#66).
    private let push: PushCenter
    /// What agents asked and finished, and what stopped work (#66).
    private let notices: NoticeCenter
    /// What this host notes about itself in the state folder while it runs.
    private var marker: HostMarker?
    private var markerFile: URL?

    public init(configuration: Configuration) {
        self.configuration = configuration
        registry = DeviceRegistry(localToken: configuration.token, file: configuration.devicesFile)
        push = PushCenter(relay: configuration.pushRelay, file: configuration.pushesFile, transport: configuration.pushTransport, queue: queue)
        notices = NoticeCenter(file: configuration.noticesFile)
        if let file = configuration.foldersFile, let data = try? Data(contentsOf: file),
            let saved = try? JSONDecoder().decode([String].self, from: data)
        {
            folders = saved
        }
        if let file = settingsFile, let data = try? Data(contentsOf: file), MessageCoding.decode(Settings.self, from: data) == nil {
            // Not written over at the next change (#273).
            if let aside = StateFile.setAside(file) { setAsideAtStart.append(("settings", aside)) }
        }
        if let file = settingsFile, let data = try? Data(contentsOf: file),
            let saved = MessageCoding.decode(Settings.self, from: data)
        {
            keepAwake = saved.keepAwake ?? false
            keepAwakeOptions = saved.keepAwakeOptions ?? KeepAwakeOptions()
            startAtLoginChosen = saved.startAtLoginChosen ?? false
            shellSettings = saved.shell ?? ShellSettings()
        }
        if let file = tabLayoutFile, let data = try? Data(contentsOf: file),
            let saved = try? JSONDecoder().decode(TabLayout.self, from: data)
        {
            tabLayout = saved
        }
    }

    /// Whether to keep the Mac awake while sessions run. Kept next to the folders.
    private var keepAwake = false
    private let sleepGuard = SleepGuard()
    private var settingsFile: URL? {
        configuration.foldersFile?.deletingLastPathComponent().appendingPathComponent("settings.json")
    }

    /// The display too, only on power, and for how long.
    private var keepAwakeOptions = KeepAwakeOptions()
    /// What the host keeps in `settings.json`. Every field is optional, so
    /// the file of an earlier version still reads.
    private struct Settings: Codable {
        var keepAwake: Bool?
        var keepAwakeOptions: KeepAwakeOptions?
        /// The user turned Start at Login on or off once: from then on it
        /// is theirs. Until then it is turned on, the default.
        var startAtLoginChosen: Bool?
        /// How shells are started (Settings > Shell).
        var shell: ShellSettings?
    }

    /// How shells are started (Settings > Shell).
    private var shellSettings = ShellSettings()

    /// The program a new session starts: the shell picked for a shell, the
    /// login shell for a command, which is written for it.
    private func program(forCommand command: String?) -> String {
        guard (command ?? "").isEmpty, let program = shellSettings.program, FileManager.default.isExecutableFile(atPath: program) else {
            return HostEnvironment.shell
        }
        return program
    }

    /// The shells the Mac has, to pick from: those `/etc/shells` names and
    /// those Homebrew put in its folders.
    private static var availableShells: [String] {
        let listed = ((try? String(contentsOfFile: "/etc/shells", encoding: .utf8)) ?? "").split(separator: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { $0.hasPrefix("/") }
        let brewed = ["/opt/homebrew/bin", "/usr/local/bin"].flatMap { folder in ["zsh", "bash", "fish", "nu"].map { "\(folder)/\($0)" } }
        var seen = Set<String>()
        return (listed + brewed).filter { FileManager.default.isExecutableFile(atPath: $0) && seen.insert($0).inserted }
    }

    private var shellSettingsMessage: ServerMessage {
        .shellSettings(shellSettings, loginShell: HostEnvironment.shell, shells: Self.availableShells)
    }

    /// Whether the user has turned Start at Login on or off.
    private var startAtLoginChosen = false

    /// Start at Login is on by default: turned on the first time a host
    /// that can be started at login runs, until the user has chosen.
    private func startAtLoginByDefault() {
        // Without a settings file the user's choice could not be kept: then
        // it is not turned on by itself either.
        guard let item = configuration.loginItem, settingsFile != nil, !startAtLoginChosen else { return }
        // One that could not be turned on is not the user's choice: the
        // next host tries again.
        if !item.isOn {
            do { try item.turnOn() } catch { return }
        }
        startAtLoginChosen = true
        saveSettings()
    }

    private func saveSettings() {
        guard let file = settingsFile else { return }
        let settings = Settings(
            keepAwake: keepAwake, keepAwakeOptions: keepAwakeOptions,
            startAtLoginChosen: startAtLoginChosen, shell: shellSettings)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? MessageCoding.encode(settings).write(to: file, options: .atomic)
    }

    /// The hold on sleep follows the setting and whether anything runs:
    /// with no session there is nothing to stay awake for. A hold that was
    /// given a time ends when the time is up.
    private func updateSleepGuard() {
        if keepAwake, let until = keepAwakeOptions.until, until <= Date() {
            keepAwake = false
            keepAwakeOptions.until = nil
            saveSettings()
            broadcastKeepAwake()
        }
        let powered = !keepAwakeOptions.onlyOnPower || configuration.isOnPower()
        // Any session holds the Mac awake, or only an agent at work.
        let running = keepAwakeOptions.onlyWhileWorking ? sessions.values.contains { $0.info.state?.isWorking == true } : !sessions.isEmpty
        let wanted = keepAwake && running && powered
        let held =
            configuration.holdAwake.map { $0(wanted, keepAwakeOptions.display) }
            ?? sleepGuard.set(held: wanted, display: keepAwakeOptions.display)
        noteSleepHold(wanted: wanted, held: held)
    }

    /// The report of a hold macOS refused, while it is refused.
    private var refusedHold: String?

    /// A hold that is wanted and refused is reported once; it is asked for
    /// again on every refresh, and the report says so once it is held.
    private func noteSleepHold(wanted: Bool, held: Bool) {
        if wanted && !held {
            guard refusedHold == nil else { return }
            let failure = PartFailure(
                part: .keepAwake, at: Date(), restarted: false,
                reason: "macOS would not hold it, so the Mac may sleep while sessions run. AgentTerm asks again every few seconds.")
            refusedHold = failure.id
            report(failure)
        } else if let id = refusedHold {
            refusedHold = nil
            // Held again: said in the report that is still there. One that
            // is no longer wanted is left as it was.
            guard wanted, let index = failures.firstIndex(where: { $0.id == id }) else { return }
            failures[index].restarted = true
            saveFailures()
            broadcastFailures()
        }
    }

    private func broadcastKeepAwake() {
        for client in clients.values where client.authenticated {
            send(.keepAwake(keepAwake), to: client)
            send(.keepAwakeOptions(keepAwakeOptions), to: client)
        }
    }

    /// Looks again when a timed hold is due to end.
    private func scheduleKeepAwakeEnd() {
        guard keepAwake, let until = keepAwakeOptions.until else { return }
        queue.asyncAfter(deadline: .now() + max(0, until.timeIntervalSinceNow) + 0.05) { [weak self] in self?.updateSleepGuard() }
    }

    /// True while the Mac is being kept awake. For tests.
    public var isKeepingAwake: Bool { queue.sync { sleepGuard.isHeld } }
    /// True while the display is being kept on too. For tests.
    public var isKeepingDisplayAwake: Bool { queue.sync { sleepGuard.holdsDisplay } }

    /// How the tabs are arranged, for every client. Kept next to the folders.
    private var tabLayout = TabLayout()
    private var tabLayoutFile: URL? {
        configuration.foldersFile?.deletingLastPathComponent().appendingPathComponent("tabs.json")
    }

    // MARK: Lifecycle

    /// Starts listening on the loopback interface and returns the bound port.
    /// The Tailscale listener is added when the interface is up, now or later.
    @discardableResult
    public func start() throws -> UInt16 {
        let port = try listen(on: "127.0.0.1", port: configuration.port)
        queue.sync { loadRemoteWays() }
        // The login shell is asked once, here off every queue, so that what
        // needs its PATH or the agents' folders (#264) does not wait for it.
        DispatchQueue.global(qos: .utility).async { _ = LoginShellPath.shared.value() }
        let deaths = queue.sync {
            boundPort = port
            // Only once the port is this host's: a host that cannot listen
            // there leaves the one that can to find out what happened.
            return noteStart()
        }
        if let deaths {
            stop()
            throw StartError.keepsDying(deaths)
        }

        // Names sessions after the conversations their agents are having.
        let summaries = DispatchSource.makeTimerSource(queue: queue)
        summaries.schedule(deadline: .now() + min(3, configuration.refreshInterval), repeating: configuration.refreshInterval, leeway: Self.leeway(of: configuration.refreshInterval))
        summaries.setEventHandler { [weak self] in
            guard let self else { return }
            // Still alive: what the next host takes for the time this one
            // died, should it die.
            if let file = self.markerFile { HostMarker.touch(file) }
            // Power may have been plugged in or pulled since the last look.
            self.updateSleepGuard()
            self.updateMacInUse()
            self.checkLoginItem()
            self.checkStatusLines()
            // In case the folder's watch missed one.
            self.readEvents()
            self.refreshSummaries()
            self.lookAtAgentLinks()
        }
        queue.sync {
            summaryTimer = summaries
            watchEvents()
            if let aside = registry.setAside { setAsideAtStart.append(("paired devices", aside)) }
            for (what, aside) in setAsideAtStart {
                report(
                    PartFailure(
                        part: .savedState, name: what, at: configuration.now(), restarted: false,
                        reason: "What it held is kept as \(aside.path), to be put back by hand."))
            }
            setAsideAtStart = []
            startAtLoginByDefault()
            scheduleKeepAwakeEnd()
        }
        summaries.resume()
        guard configuration.listenOnTailscale else { return port }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: configuration.tailscaleInterval, leeway: Self.leeway(of: configuration.tailscaleInterval))
        // Tailscale is asked which address is its own off the queue, as its
        // command takes a moment (#268).
        timer.setEventHandler { [weak self] in
            DispatchQueue.global().async {
                guard let self else { return }
                let addresses = self.remoteAddresses()
                self.queue.async { self.syncRemoteListeners(addresses) }
            }
        }
        queue.sync { tailscaleTimer = timer }
        timer.resume()
        return port
    }

    public func stop() {
        queue.sync {
            // A stop that was asked for, so it is not a death. Before the
            // clients are let go: an app that sees its connection close
            // looks for the marker to know which of the two it was.
            if let file = markerFile { try? FileManager.default.removeItem(at: file) }
            markerFile = nil
            marker = nil
            tailscaleTimer?.cancel()
            tailscaleTimer = nil
            summaryTimer?.cancel()
            eventsWatch?.cancel()
            eventsWatch = nil
            summaryTimer = nil
            listeners.values.forEach { $0.cancel() }
            listeners.removeAll()
            listenerWays.removeAll()
            clients.values.forEach { $0.connection.cancel() }
            clients.removeAll()
            sessions.values.forEach {
                $0.endAsked = true
                $0.process.hangUp()
            }
            sessions.removeAll()
            sleepGuard.set(held: false)
        }
    }

    public var sessionCount: Int { queue.sync { sessions.count } }

    // MARK: Parts that stopped

    /// Reads what the host before this one left, reports it if it died,
    /// and notes that this one runs. Returns how often the hosts before it
    /// died lately when that is too often for this one to run.
    private func noteStart(now: Date = Date()) -> Int? {
        guard let directory = configuration.stateDirectory else { return nil }
        failures = FailureLog.read(in: directory)
        let file = HostMarker.file(in: directory, port: boundPort)
        var deaths: [Date] = []
        if let found = HostMarker.read(file), !found.marker.isRunning {
            // It left its marker, so it did not stop as asked: it was
            // killed or it crashed, and its sessions ended with it. Whoever
            // started this host started it again.
            deaths = HostMarker.recent(found.marker.deaths + [found.aliveAt], now: now)
            // Broken means three times in sixty seconds, however the host
            // was started again: by the app, or by launchd with the app
            // closed. Then this one does not run.
            let broken = deaths.count >= HostMarker.deathsThatBreak
            failures.append(
                PartFailure(
                    part: .host, at: found.aliveAt, ended: found.marker.sessions, restarted: !broken, broken: broken, reason: found.marker.stopReason))
            failures = Array(failures.suffix(FailureLog.limit))
            FailureLog.write(failures, in: directory)
            if broken {
                // What is reported is kept; the deaths that were counted
                // are not, so the next start, which only the user makes
                // (opening the app, Try Again, logging in), runs.
                try? FileManager.default.removeItem(at: file)
                return deaths.count
            }
        }
        let marker = HostMarker(sessions: endedSessions(), deaths: deaths)
        marker.write(to: file)
        self.marker = marker
        markerFile = file
        // A client that came in while the listener was starting.
        if !failures.isEmpty { broadcastFailures() }
        return nil
    }

    /// The sessions as the marker names them: what would end with this host.
    private func endedSessions() -> [EndedSession] {
        sessions.values.map(\.info).sorted { $0.id < $1.id }.map(EndedSession.init)
    }

    /// Writes the marker again when what would end with the host changed.
    private func updateMarker() {
        guard let file = markerFile, var marker else { return }
        let now = endedSessions()
        guard now != marker.sessions else { return }
        marker.sessions = now
        marker.write(to: file)
        self.marker = marker
    }

    // MARK: Whether someone is at the Mac (#22, #24)

    /// Five minutes without a key or the pointer, and no app in front: no
    /// one is at the Mac.
    static let idleBeforeAway: TimeInterval = 5 * 60
    private var macInUse = true
    /// A device, not this Mac's own app, was the last to be used: until the
    /// Mac app is used again, no one is at the Mac, whether its app is in
    /// front or its keyboard was touched for something else. A phone put
    /// away is still the one in use: what an agent says goes to it.
    private var usedOnDevice = false

    /// A client typed, took a session or said it was used.
    private func used(by client: Client) {
        let onDevice = client.identity != .local
        guard onDevice != usedOnDevice else { return }
        usedOnDevice = onDevice
        updateMacInUse()
    }

    /// Works it out again, and tells every client when it changed.
    private func updateMacInUse() {
        let front = clients.values.contains { $0.authenticated && $0.inFront }
        let idle = configuration.idleSeconds()
        let now = !usedOnDevice && (front || idle.map { $0 < Self.idleBeforeAway } ?? true)
        guard now != macInUse else { return }
        macInUse = now
        for client in clients.values where client.authenticated { send(.macInUse(now), to: client) }
    }

    private func broadcastFailures() {
        for client in clients.values where client.authenticated { send(.failures(failures), to: client) }
        updateActivity()
    }

    /// A part stopped without being asked to: kept until someone has seen
    /// it, and told to every client.
    private func report(_ failure: PartFailure) {
        failures.append(failure)
        failures = Array(failures.suffix(FailureLog.limit))
        saveFailures()
        broadcastFailures()
        // To every device, and a notification when it stopped work (#66).
        if let notice = notices.report(failure, now: configuration.now()) { tellEveryone(notice) }
    }

    private func saveFailures() {
        if let directory = configuration.stateDirectory { FailureLog.write(failures, in: directory) }
    }

    /// Why a session's program ended, when it did not end by itself or as
    /// asked: killed, or crashed. `code` is what the session reports, 128
    /// and the signal for a program a signal ended. A signal the user sends
    /// from the keyboard (Control C) or the host sends to close it is not
    /// such an end.
    static func unexpectedEnd(code: Int32) -> String? {
        guard code > 128 else { return nil }
        switch code - 128 {
        case SIGKILL: return "It was killed (SIGKILL), by macOS or by another program."
        case SIGSEGV: return "It crashed (SIGSEGV)."
        case SIGBUS: return "It crashed (SIGBUS)."
        case SIGILL: return "It crashed (SIGILL)."
        case SIGABRT: return "It crashed (SIGABRT)."
        case SIGTRAP: return "It crashed (SIGTRAP)."
        case SIGFPE: return "It crashed (SIGFPE)."
        default: return nil
        }
    }

    /// Sessions of Claude Code whose usage the status line relay could not
    /// save: reported once each, until it saves again.
    private func checkStatusLines() {
        for session in sessions.values where session.info.agent == "claude" {
            guard let file = usageFile(for: session.info.id) else { continue }
            let problem = StatusLineRelay.failureFile(for: file.path)
            guard let said = FileManager.default.contents(atPath: problem) else {
                session.usageFailureReported = false
                continue
            }
            guard !session.usageFailureReported else { continue }
            session.usageFailureReported = true
            let reason = String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            report(
                PartFailure(
                    part: .statusLine, name: session.info.displayName, at: Date(), restarted: false,
                    reason: "Its usage band keeps the figures it had." + (reason.isEmpty ? "" : " " + reason)))
        }
    }

    private static func parameters(host: String, port: UInt16) -> NWParameters {
        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        webSocket.maximumMessageSize = 4 * 1024 * 1024
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
        parameters.requiredLocalEndpoint = .hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? .any
        )
        return parameters
    }

    /// Blocks until the listener is ready. Must not be called on `queue`.
    private func listen(on host: String, port: UInt16) throws -> UInt16 {
        let listener = try makeListener(host: host, port: port, way: nil)
        let ready = DispatchSemaphore(value: 0)
        var failure: String?
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let error): failure = error.localizedDescription; ready.signal()
            case .cancelled: failure = failure ?? "cancelled"; ready.signal()
            default: break
            }
        }
        listener.start(queue: queue)
        if ready.wait(timeout: .now() + 5) == .timedOut { failure = "timed out" }
        if let failure {
            listener.cancel()
            throw StartError.listenerFailed("\(host):\(port): \(failure)")
        }
        // The loopback listener is the only way the app reaches the host:
        // one that fails stops the host, so that the app starts it again,
        // and the next host says why (#274).
        listener.stateUpdateHandler = { [weak self] state in
            guard case .failed(let error) = state, let self else { return }
            self.stopItself(because: "Its listener on \(host):\(port) failed: \(error.localizedDescription).")
        }
        queue.sync { listeners[host] = listener }
        return listener.port?.rawValue ?? port
    }

    private func makeListener(host: String, port: UInt16, way: RemoteWay?) throws -> NWListener {
        let listener = try NWListener(using: Self.parameters(host: host, port: port))
        // Which listener took the connection tells the way it came.
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection, way: way) }
        return listener
    }

    // MARK: The ways a device reaches this Mac

    /// Tailscale until the user chose, as before there was a choice: the
    /// local network and Mesh are not listened on unasked.
    private static let waysAtFirst: Set<RemoteWay> = [.tailscale]

    private func loadRemoteWays() {
        guard let file = configuration.remoteWaysFile, let data = try? Data(contentsOf: file) else { return }
        if let read = try? JSONDecoder().decode(Set<RemoteWay>.self, from: data) {
            ways = read
        } else if let aside = StateFile.setAside(file) {
            setAsideAtStart.append(("the ways to reach this Mac", aside))
        }
    }

    private func setRemoteWay(_ way: RemoteWay, on: Bool) {
        if on { ways.insert(way) } else { ways.remove(way) }
        if let file = configuration.remoteWaysFile {
            do {
                try JSONEncoder().encode(ways).write(to: file, options: .atomic)
            } catch {
                NSLog("agenttermd: which ways to listen could not be saved: \(error.localizedDescription)")
            }
        }
        if !on {
            // At once, not at the next look: who came that way goes too.
            for (address, own) in listenerWays where own == way { stopListening(on: address) }
            for client in clients.values where client.way == way { close(client) }
        }
        tellRemoteWays()
    }

    /// Looks at each way off the queue, as Tailscale's command takes a
    /// moment, listens where it should, and tells the Mac's own apps.
    private func tellRemoteWays() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let addresses = self.remoteAddresses()
            let states = self.remoteWayStates(addresses)
            self.queue.async {
                self.syncRemoteListeners(addresses)
                let told = states.map { state in
                    var state = state
                    state.on = self.ways.contains(state.way)
                    return state
                }
                for client in self.clients.values where client.isAdmin { self.send(.remoteWays(told), to: client) }
            }
        }
    }

    /// This Mac's addresses, by way, whether listened on or not. Off the queue.
    private func remoteAddresses() -> [RemoteWay: [String]] {
        guard configuration.listenOnTailscale else { return [:] }
        let own = Tailscale.ownAddresses()
        let tailscale = configuration.tailscaleAddress.map { $0() } ?? Tailscale.ipv4Address(own: own)
        return [
            .local: configuration.localAddresses.map { $0() } ?? LocalNetwork.addresses(),
            .tailscale: tailscale.map { [$0] } ?? [],
            .mesh: CloudflareMesh.address(tailscaleOwn: own).map { [$0] } ?? [],
        ]
    }

    private func remoteWayStates(_ addresses: [RemoteWay: [String]]) -> [RemoteWayState] {
        RemoteWay.allCases.map { way in
            let address = addresses[way]?.first
            switch way {
            case .local:
                // By its name, which stays when the address changes.
                let host = address.map { configuration.localAddresses == nil ? LocalNetwork.hostName() ?? $0 : $0 }
                return RemoteWayState(way: way, on: false, readiness: host == nil ? .notConnected : .ready, host: host)
            case .tailscale:
                if configuration.tailscaleAddress != nil, let address { return RemoteWayState(way: way, on: false, readiness: .ready, host: address) }
                switch Tailscale.status() {
                case .ready(let host): return RemoteWayState(way: way, on: false, readiness: .ready, host: host)
                case .notInstalled: return RemoteWayState(way: way, on: false, readiness: .notInstalled)
                case .needsLogin: return RemoteWayState(way: way, on: false, readiness: .needsLogin)
                case .notConnected: return RemoteWayState(way: way, on: false, readiness: .notConnected)
                }
            case .mesh:
                if let address { return RemoteWayState(way: way, on: false, readiness: .ready, host: address) }
                return RemoteWayState(way: way, on: false, readiness: CloudflareMesh.isInstalled ? .notConnected : .notInstalled)
            }
        }
    }

    private func stopListening(on address: String) {
        listeners.removeValue(forKey: address)?.cancel()
        listenerWays[address] = nil
        listenerListens(on: address)
    }

    /// Keeps a listener on each address of the ways that are on, following
    /// the interfaces as they come up, go away or change address.
    private func syncRemoteListeners(_ addresses: [RemoteWay: [String]]) {
        var wanted: [String: RemoteWay] = [:]
        for way in ways { for address in addresses[way] ?? [] { wanted[address] = way } }
        for (address, way) in listenerWays where wanted[address] != way { stopListening(on: address) }
        // An address that is gone is no fault of the host's (a way's own
        // state is said where it is shown).
        for address in listenerFailures.keys where wanted[address] == nil { listenerListens(on: address) }
        for (address, way) in wanted where listeners[address] == nil { listen(on: address, way: way) }
    }

    private func listen(on address: String, way: RemoteWay) {
        let listener: NWListener
        do {
            listener = try makeListener(host: address, port: boundPort, way: way)
        } catch {
            return listenerFailed(on: address, way: way, String(describing: error))
        }
        listeners[address] = listener
        listenerWays[address] = way
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener else { return }
            switch state {
            case .ready:
                self.listenerListens(on: address)
            case .failed(let error), .waiting(let error):
                // Tried again at the next look; said once meanwhile (#274).
                listener.cancel()
                if self.listeners[address] === listener {
                    self.listeners[address] = nil
                    self.listenerWays[address] = nil
                }
                self.listenerFailed(on: address, way: way, error.localizedDescription)
            default:
                break
            }
        }
        listener.start(queue: queue)
    }

    /// Stops the host, its marker saying why for the host that follows.
    private func stopItself(because reason: String) {
        if var marker, let file = markerFile {
            marker.stopReason = reason
            marker.write(to: file)
            self.marker = marker
        }
        NSLog("agenttermd: \(reason) Stopping, to be started again.")
        configuration.stopItself()
    }

    /// Said to every client once, not at every try (#274).
    private func listenerFailed(on address: String, way: RemoteWay, _ reason: String) {
        guard listenerFailures[address] == nil else { return }
        let failure = PartFailure(part: .listener, name: way == .tailscale ? address : "\(way.name) \(address)", at: configuration.now(), restarted: false, reason: "\(reason).")
        listenerFailures[address] = failure.id
        report(failure)
    }

    /// It listens, or has nothing to listen on: what was told is taken back.
    private func listenerListens(on address: String) {
        guard let id = listenerFailures.removeValue(forKey: address) else { return }
        guard let index = failures.firstIndex(where: { $0.id == id }) else { return }
        failures.remove(at: index)
        saveFailures()
        broadcastFailures()
        handleNotices(notices.handle(failure: id, now: configuration.now()))
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection, way: RemoteWay?) {
        let client = Client(id: nextClientID, connection: connection, way: way)
        nextClientID += 1
        clients[client.id] = client
        connection.stateUpdateHandler = { [weak self, weak client] state in
            guard let self, let client else { return }
            switch state {
            case .failed, .cancelled: self.drop(client)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(from: client)

        // A client that never authenticates is not kept around.
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak client] in
            guard let self, let client, !client.authenticated else { return }
            self.close(client)
        }
    }

    /// Says in the host's log which message could not be read (#214): who
    /// sent it and its name, never what it held. Until then nothing told
    /// which message an app of another release had sent.
    private static func logUnread(_ data: Data?, from client: String) {
        let key = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?.keys.first ?? ""
        let name = key.count <= 40 && !key.isEmpty && key.allSatisfy { $0.isLetter && $0.isASCII } ? key : "not a message"
        // The client's name as it gave it, on one line of the log (#266).
        let who = String(client.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }.prefix(40).map(Character.init))
        FileHandle.standardError.write(Data("agenttermd: a message from \(who.isEmpty ? "a client" : who) could not be read: \(name)\n".utf8))
    }

    private func receive(from client: Client) {
        client.connection.receiveMessage { [weak self, weak client] data, context, _, error in
            guard let self, let client else { return }
            if error != nil {
                self.drop(client)
                return
            }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            switch metadata?.opcode {
            case .text:
                // Once there is a channel nothing in the open is listened
                // to, nor where one is needed: let go without a word.
                if client.receiver != nil || client.way?.needsChannel == true {
                    self.close(client)
                    return
                }
                self.received(data, isText: true, from: client)
            case .binary:
                if client.receiver != nil {
                    do {
                        if let message = try client.receiver!.open(data ?? Data()) { self.received(message.data, isText: message.isText, from: client) }
                    } catch {
                        // Changed, repeated or out of its place.
                        self.close(client)
                        return
                    }
                } else if !client.authenticated, let data, let id = SecureGreeting.keyID(of: data) {
                    self.greeted(with: data, key: id, by: client)
                } else if client.way?.needsChannel == true {
                    self.close(client)
                    return
                } else {
                    self.received(data, isText: false, from: client)
                }
            case .close:
                self.drop(client)
                return
            default:
                break
            }
            if self.clients[client.id] != nil { self.receive(from: client) }
        }
    }

    /// A device asks for a channel, naming its key.
    private func greeted(with greeting: Data, key id: Data, by client: Client) {
        guard !client.refused else { return }
        guard let key = registry.channelKey(id: id) else {
            client.refused = true
            transmitAsIs(SecureGreeting.unknownKey, opcode: .binary, to: client)
            queue.asyncAfter(deadline: .now() + 0.2) { [weak self, weak client] in
                if let self, let client { self.close(client) }
            }
            return
        }
        guard let answer = try? SecureGreeting.answer(greeting, key: key) else { return close(client) }
        transmitAsIs(answer.message, opcode: .binary, to: client)
        client.receiver = SecureReceiver(answer.channel)
        client.sender = SecureSender(answer.channel)
    }

    private func received(_ data: Data?, isText: Bool, from client: Client) {
        guard isText else {
            if let data, let frame = DataFrame(decoding: data) { handle(frame, from: client) }
            return
        }
        // A host told to be of an earlier protocol (`--protocol-version`,
        // for tests) does not have what came after it, as the real
        // one of that release would not (#214).
        if let data, let message = MessageCoding.decode(ClientMessage.self, from: data), message.isKnown(toHostAt: configuration.protocolVersion) {
            handle(message, from: client)
        } else if !client.authenticated {
            // A peer that has not signed in is let go at once, and
            // nothing of it is written in the log (#266).
            refuse(client, "malformed message")
        } else {
            Self.logUnread(data, from: client.name)
            send(.error("malformed message"), to: client)
        }
    }

    private func close(_ client: Client) {
        client.connection.cancel()
        drop(client)
    }

    private func drop(_ client: Client) {
        guard clients.removeValue(forKey: client.id) != nil else { return }
        client.connection.cancel()
        if client.inFront { updateMacInUse() }
        for id in client.attached {
            guard let session = sessions[id] else { continue }
            if session.arbiter.remove(client.id) { applySize(of: session) }
        }
        client.attached.removeAll()
        if case .device(let id) = client.identity {
            broadcastDevices()
            activityWentAway(id)
        }
    }

    private func send(_ message: ServerMessage, to client: Client) {
        let data = MessageCoding.encode(message)
        // Larger than a frame may be: in pieces, one after the other (#21).
        if let frames = MessageParts.frames(for: data, id: client.nextMessage) {
            client.nextMessage &+= 1
            for frame in frames { send(frame, to: client) }
            return
        }
        transmit(data, opcode: .text, to: client)
    }

    private func send(_ frame: DataFrame, to client: Client) {
        transmit(frame.encoded(), opcode: .binary, to: client)
    }

    /// Past this much output waiting for a session's mirror, the program's
    /// output is no longer read until the mirror took half of it.
    static let mirrorMostBehind = 4 * 1024 * 1024

    /// How long after a session wrote its lines are packed.
    static let packingDelay = 3.0

    /// A client is no longer sent a session's output once this much is
    /// waiting to go to it, and is caught up once less than `caughtUpBelow`
    /// is (#270): a client that does not read, an iPhone suspended with its
    /// connection open, made the host keep all of it, 460 MB in 10 seconds
    /// of a program that prints, until the host was stopped.
    static let mostUnsent = 8 * 1024 * 1024
    static let caughtUpBelow = 1024 * 1024
    /// The most ever waiting to go to one client, for the tests.
    var largestUnsent: Int { queue.sync { mostEverUnsent } }
    private var mostEverUnsent = 0
    /// The most output ever waiting for a session's mirror, for the tests.
    var largestMirrorBacklog: Int { queue.sync { mostEverBehind } }
    private var mostEverBehind = 0

    private func transmit(_ data: Data, opcode: NWProtocolWebSocket.Opcode, to client: Client) {
        guard client.sender != nil else { return transmitAsIs(data, opcode: opcode, to: client) }
        guard let pieces = try? client.sender!.seal(data, isText: opcode == .text) else { return close(client) }
        for piece in pieces { transmitAsIs(piece, opcode: .binary, to: client) }
    }

    private func transmitAsIs(_ data: Data, opcode: NWProtocolWebSocket.Opcode, to client: Client) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: opcode)
        let context = NWConnection.ContentContext(identifier: opcode == .text ? "text" : "binary", metadata: [metadata])
        let count = data.count
        client.unsent += count
        mostEverUnsent = max(mostEverUnsent, client.unsent)
        // Called on `queue`, which the connection runs on.
        client.connection.send(
            content: data, contentContext: context,
            completion: .contentProcessed { [weak self, weak client] _ in
                guard let self, let client else { return }
                client.unsent -= count
                if client.unsent < Self.caughtUpBelow, !client.behind.isEmpty { self.catchUp(client) }
            })
    }

    /// A client that reads again is sent what it missed of each session it
    /// fell behind in, from where it has all: nothing twice, nothing lost.
    /// What is no longer kept is sent as the screen, as on attaching.
    private func catchUp(_ client: Client) {
        let behind = client.behind
        client.behind = [:]
        for (id, have) in behind {
            guard let session = sessions[id], client.attached.contains(id) else { continue }
            if have >= 0, have <= session.written, session.written - have <= session.scrollback.count {
                sendReplay(session.scrollback.suffix(session.written - have), of: session, from: have, above: nil, to: client)
            } else {
                sendScreen(of: session, history: nil, to: client)
            }
        }
    }

    private func broadcastSessions() {
        updateSleepGuard()
        updateMarker()
        let list = sessions.values.map(\.info).sorted { $0.id < $1.id }
        for client in clients.values where client.authenticated {
            send(.sessions(list), to: client)
        }
        updateNotices(list)
        updateActivity()
    }

    // MARK: The Live Activity through Apple (#168)

    /// What the devices' Live Activities were last sent.
    private var activityStatus: AgentsStatus?
    private var activityPending = false
    private var activitySentAt = Date.distantPast
    /// iOS shows an activity as out of date when no update came for this
    /// long; while agents work, it is sent again before.
    static let activityRefresh: TimeInterval = 15 * 60

    /// The host's state changed, or may have: sent to the devices that are
    /// away, a burst of changes gathered into one update.
    private func updateActivity(force: Bool = false) {
        let status = AgentsStatus.of(sessions: sessions.values.map(\.info), failures: failures)
        guard force || status != activityStatus, !activityPending else { return }
        activityPending = true
        queue.asyncAfter(deadline: .now() + (force ? 0 : 3)) { [weak self] in self?.sendActivity() }
    }

    private func endActivityIfIdle() {
        guard let since = activityIdleSince, !activityEnded,
            configuration.now().timeIntervalSince(since) >= configuration.activityKeptIdle
        else { return }
        updateActivity(force: true)
    }

    /// Since when nothing has worked or waited; nil while something does.
    private var activityIdleSince: Date?
    /// The activities were ended, after `activityKeptIdle` with nothing.
    private var activityEnded = false
    /// The devices that were away when the activities ended, or went away
    /// since, and were sent the end (#192). One that was present then and
    /// goes away later is sent it when it goes: its own wait may not run
    /// out, since iOS suspends the app.
    private var activityEndSent: Set<String> = []

    private func sendActivity() {
        activityPending = false
        let status = AgentsStatus.of(sessions: sessions.values.map(\.info).sorted { $0.id < $1.id }, failures: failures)
        let now = configuration.now()
        if status.isActive {
            activityIdleSince = nil
            activityEnded = false
            activityEndSent = []
        } else if activityIdleSince == nil {
            activityIdleSince = now
            // Looked at again once it has been idle long enough to end.
            queue.asyncAfter(deadline: .now() + configuration.activityKeptIdle + 0.05) { [weak self] in
                self?.endActivityIfIdle()
            }
        }
        let decision = LiveActivityRule.decide(
            enabled: true, status: status, idleSince: activityIdleSince, now: now, keptIdle: configuration.activityKeptIdle)
        let end = decision != .show
        // Ended once; nothing more until something works again.
        if end && activityEnded { return }
        // Shown at once when it changes what needs the user, since the
        // last one sent (#233).
        let priority = status.priority(since: activityStatus)
        activityEnded = end
        activityStatus = status
        activitySentAt = now
        let mac = Host.current().localizedName ?? "Mac"
        for device in push.activityDevices where !presentDevices.contains(device) {
            if end { activityEndSent.insert(device) }
            if let item = push.activity(status, end: end, priority: priority, mac: mac, to: device) { sendPush(item) }
        }
    }

    /// A device went away, closed or in the background: when the
    /// activities were ended while it was present, it is sent the end now,
    /// once (#192).
    private func activityWentAway(_ device: String) {
        guard activityEnded, let status = activityStatus, !activityEndSent.contains(device), !presentDevices.contains(device),
            push.activityDevices.contains(device)
        else { return }
        activityEndSent.insert(device)
        if let item = push.activity(status, end: true, priority: .low, mac: Host.current().localizedName ?? "Mac", to: device) { sendPush(item) }
    }

    // MARK: Notices, on every device (#66)

    /// Who a client is told for: the Mac's own app, or a paired device. A
    /// client that does not say what it is is told none.
    private func noticeKey(of client: Client) -> String? {
        guard client.kind != nil, let identity = client.identity else { return nil }
        switch identity {
        case .local: return "local"
        case .device(let id): return id
        }
    }

    /// The devices connected with their app in front: the others are
    /// away, and told through Apple (#66). A device whose app went to the
    /// background is away though its connection may still be open (#190).
    private var presentDevices: Set<String> {
        Set(
            clients.values.compactMap { client -> String? in
                if case .device(let id) = client.identity, !client.away { return id }
                return nil
            })
    }

    private func updateNotices(_ list: [SessionInfo]) {
        let (new, handled) = notices.update(sessions: list, now: configuration.now())
        for notice in new { tellEveryone(notice) }
        for notice in handled { tellHandled(notice) }
    }

    /// A new notice: to every client at once, and when it alerts,
    /// a notification on every device at once too: nothing waits, whoever
    /// is at the Mac (the owner's decision, 2026-11-22, #234).
    private func tellEveryone(_ notice: Notice) {
        for client in clients.values where client.authenticated && noticeKey(of: client) != nil {
            send(.notice(notice), to: client)
        }
        guard notice.alerts else { return }
        // An agent's waits, to see whether the user acts meanwhile (#322):
        // one handled by then is not shown (`alert` asks).
        guard notice.waitsToAlert, configuration.alertDelay > 0 else { return alert(notice.id) }
        let id = notice.id
        queue.asyncAfter(deadline: .now() + configuration.alertDelay) { [weak self] in self?.alert(id) }
    }

    /// A notification on every device, over the connection or, for a
    /// device that is away, through Apple: only that way for one in the
    /// background (#190), so it is not shown twice.
    private func alert(_ id: UInt64) {
        guard let notice = notices.pending(id) else { return }
        notices.becameDue(id)
        var reached: Set<String> = []
        for client in clients.values where client.authenticated && !client.away {
            guard let key = noticeKey(of: client), !reached.contains(key) else { continue }
            send(.noticeAlert(id: id, notice: notice), to: client)
            reached.insert(key)
        }
        for key in reached { notices.told(id, to: key, throughApple: false) }
        for device in Set(push.targets.keys).subtracting(presentDevices) {
            guard let item = push.push(notice, to: device) else { continue }
            notices.told(id, to: device, throughApple: true)
            sendPush(item)
        }
    }

    /// What alerted that this client was not shown, here or through
    /// Apple: on connecting, and for a device back in front (#190).
    private func tellUntold(_ client: Client) {
        guard let key = noticeKey(of: client) else { return }
        for notice in notices.untold(to: key) {
            send(.noticeAlert(id: notice.id, notice: notice), to: client)
            notices.told(notice.id, to: key, throughApple: false)
        }
    }

    /// Handled: taken away on every client, and from the devices that had
    /// it through Apple and are away.
    private func tellHandled(_ notice: Notice) {
        guard let handled = notice.handled else { return }
        for client in clients.values where client.authenticated && noticeKey(of: client) != nil {
            send(.noticeHandled(id: notice.id, handled: handled), to: client)
        }
        for device in notices.pushedTo(notice.id) where !presentDevices.contains(device) {
            if let item = push.takeBack(notice.id, from: device) { sendPush(item) }
        }
    }

    private func handleNotices(_ handled: [Notice]) {
        for notice in handled { tellHandled(notice) }
    }

    private func sendPush(_ item: PushCenter.Push) {
        FileHandle.standardError.write(Data(PushCenter.logLine(item).utf8))
        push.send(item) { [weak self] reason, forgotten in
            self?.queue.async { self?.pushFailed(device: item.device, reason: reason, forgotten: forgotten) }
        }
    }

    /// Said in the banner of both apps (principle 3), once for each device:
    /// a newer failure takes the place of an earlier one not seen yet.
    private func pushFailed(device: String, reason: String, forgotten: Bool) {
        let name = registry.devices().first { $0.id == device }?.name ?? "a device"
        let then = forgotten ? " It is no longer told through Apple until its app connects again." : ""
        let failure = PartFailure(part: .push, name: name, at: configuration.now(), restarted: false, reason: "The relay said: \(reason).\(then)")
        // One for the device, the newest, in the banner; and one notice
        // while that one is not dismissed, not one per notification the
        // relay did not take (#272).
        let said = failures.contains { $0.part == .push && $0.name == name }
        failures.removeAll { $0.part == .push && $0.name == name }
        guard said else { return report(failure) }
        failures.append(failure)
        failures = Array(failures.suffix(FailureLog.limit))
        saveFailures()
        broadcastFailures()
    }

    private func sendPushState(_ state: PushState, toDevice device: String) {
        for client in clients.values where client.identity == .device(id: device) { send(.pushState(state), to: client) }
    }

    // MARK: Messages

    private func handle(_ message: ClientMessage, from client: Client) {
        if case .hello(let token, let name, let kind) = message {
            client.name = name
            client.kind = kind
            guard let identity = registry.authenticate(token: token, isLocal: client.isLocal, kind: kind) else {
                refuse(client, "invalid token")
                return
            }
            admit(client, as: identity)
            return
        }
        if case .pair(let code, let device, let kind) = message {
            client.kind = kind
            guard !client.authenticated, let paired = registry.redeem(code: code, deviceName: device, kind: kind) else {
                refuse(client, "invalid pairing code")
                return
            }
            // The token is sent once, here. Only its hash is kept.
            send(.paired(device: paired.device.id, token: paired.token), to: client)
            admit(client, as: .device(id: paired.device.id))
            return
        }
        guard client.authenticated else {
            close(client)
            return
        }

        switch message {
        case .hello, .pair:
            break
        case .agentSetupStatus:
            if let report = lastAgentSetup { send(.agentSetup(report), to: client) }
            reportAgentSetup(to: client)
        case .runAgentSetup(let agent, let remove):
            // Into this Mac's agents' configuration, with AgentTerm's own
            // commands only: from its own app, or a paired device (the
            // owner's decision, #155, 2026-11-18). An agent's server is not
            // the user.
            guard client.isAdmin || client.isDevice else { return send(.error("Only the user's devices set this Mac's agents up."), to: client) }
            runAgentSetup(agent: agent, remove: remove)
        case .setRemoteWay(let way, let on):
            guard client.isAdmin else { return send(.error("not allowed"), to: client) }
            setRemoteWay(way, on: on)
        case .checkRemoteWays:
            guard client.isAdmin else { return send(.error("not allowed"), to: client) }
            tellRemoteWays()
        case .createPairingCode:
            guard client.isAdmin else { return send(.error("not allowed"), to: client) }
            let created = registry.createCode()
            send(.pairingCode(code: created.code, expiresAt: created.expiresAt), to: client)
        case .cancelPairingCode:
            guard client.isAdmin else { return send(.error("not allowed"), to: client) }
            registry.cancelCode()
        case .listDevices:
            guard client.isAdmin else { return send(.error("not allowed"), to: client) }
            send(.devices(deviceList()), to: client)
        case .revokeDevice(let id):
            guard client.isAdmin else { return send(.error("not allowed"), to: client) }
            guard registry.revoke(id) else { return }
            push.unregister(device: id)
            notices.forget(device: id)
            for other in clients.values where other.identity == .device(id: id) { close(other) }
            broadcastDevices()
        case .list:
            send(.sessions(sessions.values.map(\.info).sorted { $0.id < $1.id }), to: client)
        case .agents(let refresh):
            requestAgents(for: client, refresh: refresh)
        case .create(let request):
            if let agent = request.openedBy {
                // A shell for an agent, opened by the user in its group
                // (#127): a shell only, for an agent that runs, in its folder.
                guard request.command == nil, let owner = sessions[agent], owner.info.agent != nil else {
                    send(.error("A shell can be opened only for an agent that runs.", request: request.requestID), to: client)
                    return
                }
                var shell = request
                shell.cwd = owner.info.cwd
                create(shell, for: client, openedBy: agent)
            } else {
                create(request, for: client)
            }
        case .setShellSettings(let settings):
            if let program = settings.program, !FileManager.default.isExecutableFile(atPath: program) {
                return send(.error("\(program) is not a program that can be run: the shell was not changed."), to: client)
            }
            shellSettings = settings
            saveSettings()
            let message = shellSettingsMessage
            for other in clients.values where other.authenticated { send(message, to: other) }
        case .noticeSeen(let id, let state):
            // Only what the agent still says: what it said before is gone
            // from every device already.
            guard let session = sessions[id], session.info.state == state else { return }
            noticesSeen[id] = state
            // Shown on one device is shown: no longer unseen on any (#67).
            if case .done = state, session.info.unseen == true {
                session.info.unseen = nil
                broadcastSessions()
            }
            for other in clients.values where other.authenticated && other !== client { send(.noticeSeen(session: id, state: state), to: other) }
            // Its notice is handled, on every device (#66).
            handleNotices(notices.handle(session: id, state: state, how: .opened, now: configuration.now()))
        case .answer(let id, let state, let text):
            // Only while the agent still asks what the reply answers: one
            // that comes later is not typed into what it asks next.
            guard let session = sessions[id], session.info.state == state else {
                send(.error(PushWords.movedOn), to: client)
                return
            }
            if let choice = PermissionChoice.picked(text, in: state) { return answerPermission(choice, state: state, in: session, for: client) }
            handleNotices(notices.handle(session: id, state: state, how: .answered, now: configuration.now()))
            // As a person types it, a step at a time: text and Return for a
            // prompt, the keys that pick a choice for a list of them (#55).
            // Whether the program takes a paste is known where its screen
            // is kept, after what it wrote before.
            let mirror = session.mirror
            let agent = session.info.agent
            session.mirrorQueue.async { [weak self, weak session] in
                let bracketedPaste = mirror.bracketedPasteMode
                self?.queue.async {
                    guard let self else { return }
                    for (index, step) in AgentAnswer.steps(agent: agent, state: state, text: text, bracketedPaste: bracketedPaste).enumerated() {
                        self.queue.asyncAfter(deadline: .now() + 0.15 * Double(index)) { [weak session] in session?.process.write(Data(step.utf8)) }
                    }
                }
            }
        case .appInFront(let front):
            client.inFront = front
            updateMacInUse()
        case .deviceInBackground(let away):
            // A device's app: in the background it is away (#190).
            guard client.inBackground != away, case .device(let device) = client.identity else { return }
            client.inBackground = away
            if away { activityWentAway(device) } else { tellUntold(client) }
        case .used:
            used(by: client)
        case .pushRegister(let registration):
            guard case .device(let id) = client.identity else { return send(.error("not allowed"), to: client) }
            push.register(registration, device: id) { [weak self] state in
                self?.queue.async { self?.sendPushState(state, toDevice: id) }
            }
        case .pushUnregister:
            guard case .device(let id) = client.identity else { return send(.error("not allowed"), to: client) }
            push.unregister(device: id)
            sendPushState(.off, toDevice: id)
        case .attach(let id, let size, let have, let history):
            guard let session = sessions[id] else {
                send(.error("no such session"), to: client)
                return
            }
            attach(client, to: session, size: size, have: have, history: history)
        case .detach(let id):
            client.attached.remove(id)
            client.behind[id] = nil
            if let session = sessions[id], session.arbiter.remove(client.id) { applySize(of: session) }
        case .resize(let id, let size):
            guard let session = sessions[id], client.attached.contains(id) else { return }
            if session.arbiter.update(client.id, size: size) { applySize(of: session) }
        case .takeControl(let id, let size):
            guard let session = sessions[id], client.attached.contains(id) else { return }
            let changed = session.arbiter.takeControl(client.id, size: size)
            if changed { applySize(of: session) } else { announceSize(of: session) }
            used(by: client)
        case .kill(let id):
            guard let session = sessions[id] else { return }
            endWithWhatItOpened(session)
        case .setStartAtLogin(let wanted):
            guard let item = configuration.loginItem else { return }
            startAtLoginChosen = true
            saveSettings()
            do {
                if wanted { try item.turnOn() } else { try item.turnOff() }
            } catch {
                send(.error("Could not \(wanted ? "set the host to start" : "stop the host from starting") at login: \(error.localizedDescription)"), to: client)
            }
            // To everyone, and as it is now: also when it could not be changed.
            startAtLoginSaid = item.isOn
            for other in clients.values where other.authenticated { send(.startAtLogin(item.isOn), to: other) }
        case .setKeepAwake(let wanted):
            // Nothing to change: the asker is told what is kept (as below).
            guard wanted != keepAwake else { return send(.keepAwake(keepAwake), to: client) }
            keepAwake = wanted
            // A switch-on lasts as long as the options say.
            keepAwakeOptions.until = wanted ? keepAwakeOptions.minutes.map { Date().addingTimeInterval(TimeInterval($0) * 60) } : nil
            saveSettings()
            updateSleepGuard()
            scheduleKeepAwakeEnd()
            broadcastKeepAwake()
        case .setKeepAwakeOptions(var options):
            options.minutes = options.minutes.flatMap { $0 > 0 ? min($0, 7 * 24 * 60) : nil }
            // When the hold ends is the host's to say: from now when the
            // length changed, as it was otherwise.
            if !keepAwake {
                options.until = nil
            } else if options.minutes != keepAwakeOptions.minutes {
                options.until = options.minutes.map { Date().addingTimeInterval(TimeInterval($0) * 60) }
            } else {
                options.until = keepAwakeOptions.until
            }
            guard options != keepAwakeOptions else { return send(.keepAwakeOptions(keepAwakeOptions), to: client) }
            keepAwakeOptions = options
            saveSettings()
            updateSleepGuard()
            scheduleKeepAwakeEnd()
            broadcastKeepAwake()
        case .setTabLayout(let layout):
            guard layout != tabLayout else { return }
            tabLayout = layout
            if let file = tabLayoutFile, let data = try? JSONEncoder().encode(layout) {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
            // The sender has it already.
            for other in clients.values where other.authenticated && other !== client {
                send(.tabLayout(layout), to: other)
            }
        case .moveFolder(let path, let before):
            guard path != before, let from = folders.firstIndex(of: path) else { return }
            var moved = folders
            moved.remove(at: from)
            moved.insert(path, at: before.flatMap { moved.firstIndex(of: $0) } ?? moved.count)
            guard moved != folders else { return }
            folders = moved
            foldersChanged()
        case .addFolder(let path):
            let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: standardized, isDirectory: &isDirectory), isDirectory.boolValue else {
                send(.error("not a folder: \(path)"), to: client)
                return
            }
            guard !folders.contains(standardized) else { return }
            folders.append(standardized)
            foldersChanged()
        case .removeFolder(let path):
            guard folders.contains(path) else { return }
            folders.removeAll { $0 == path }
            foldersChanged()
        case .accountUsage(let refresh):
            // Asking again is allowed, but not in a tight loop.
            if refresh { refreshAccountUsage(olderThan: 15) }
            send(.accountUsage(accountUsageList()), to: client)
        case .listDirectory(let path):
            let home = configuration.home
            work(for: client, { Self.listing(of: path ?? home, home: home) }) { server, client, listing in
                if let listing {
                    server.send(.directory(listing), to: client)
                } else {
                    server.send(.error("cannot open that folder"), to: client)
                }
            }
        case .dismissFailure(let id):
            // Seen on one device is seen: it goes from every one.
            guard let index = failures.firstIndex(where: { $0.id == id }) else { return }
            failures.remove(at: index)
            saveFailures()
            broadcastFailures()
            handleNotices(notices.handle(failure: id, now: configuration.now()))
        case .liveActivity(let token, let start):
            guard case .device(let id) = client.identity else { return send(.error("not allowed"), to: client) }
            push.setActivity(device: id, token: token, start: start)
        case .handleNotice(let id, let how):
            if let notice = notices.handle(id, how: how, now: configuration.now()) { tellHandled(notice) }
        }
    }

    /// Runs `job` off the server queue and hands its result back on it, if
    /// the client that asked is still connected.
    private func work<T>(for client: Client, _ job: @escaping () -> T, then: @escaping (HostServer, Client, T) -> Void) {
        let id = client.id
        workQueue.async { [weak self] in
            let result = job()
            self?.queue.async {
                guard let self, let client = self.clients[id] else { return }
                then(self, client, result)
            }
        }
    }

    /// The folders inside `path`, hidden ones left out.
    static func listing(of path: String, home: String) -> DirectoryListing? {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard
            let entries = try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            )
        else { return nil }
        let folders =
            entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .map(\.lastPathComponent)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let parent = url.path == "/" ? nil : url.deletingLastPathComponent().path
        let standardHome = URL(fileURLWithPath: home).standardizedFileURL.path
        return DirectoryListing(path: url.path, parent: parent, folders: folders, isHome: url.path == standardHome)
    }

    /// Asks the services of the agents that have a session, where the last
    /// answer is older than `age`.
    private func refreshAccountUsage(olderThan age: TimeInterval) {
        guard let fetch = configuration.fetchAccountUsage else { return }
        let now = Date()
        for agent in Set(sessions.values.compactMap(\.info.agent)) where !accountAsking.contains(agent) {
            if let asked = accountAsked[agent], now.timeIntervalSince(asked) < age { continue }
            accountAsking.insert(agent)
            accountAsked[agent] = now
            workQueue.async { [weak self] in
                let answer = fetch(agent)
                self?.queue.async {
                    guard let self else { return }
                    self.accountAsking.remove(agent)
                    guard var answer else { return }
                    // An answer that failed keeps the figures already known,
                    // with their age, and says what went wrong.
                    if answer.problem != nil, answer.groups.isEmpty, let known = self.accountUsage[agent], !known.groups.isEmpty {
                        var kept = known
                        kept.problem = answer.problem
                        answer = kept
                    }
                    guard self.accountUsage[agent] != answer else { return }
                    self.accountUsage[agent] = answer
                    let message = ServerMessage.accountUsage(self.accountUsageList())
                    for client in self.clients.values where client.identity != nil { self.send(message, to: client) }
                }
            }
        }
    }

    private func accountUsageList() -> [AccountUsage] {
        accountUsage.values.sorted { $0.agent < $1.agent }
    }

    private func usageFile(for id: SessionID) -> URL? {
        configuration.usageDirectory?.appendingPathComponent("session-\(id).json")
    }

    /// Where the hooks write, apart from the usage files: Claude Code's
    /// status line writes those several times a second, and the watch of
    /// the hooks' folder is not to wake for it.
    private var eventsDirectory: URL? { configuration.usageDirectory?.appendingPathComponent("events", isDirectory: true) }

    /// What a session's agent's hooks last said (`AgentHooks`).
    private func eventsFile(for id: SessionID) -> URL? {
        eventsDirectory?.appendingPathComponent("session-\(id).json")
    }

    /// Watches the folder the hooks write in, so that a state is known when
    /// it begins rather than at the next refresh.
    private var eventsWatch: DispatchSourceFileSystemObject?

    private func watchEvents() {
        guard let directory = eventsDirectory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: queue)
        source.setEventHandler { [weak self] in self?.readEvents() }
        source.setCancelHandler { Darwin.close(descriptor) }
        source.resume()
        eventsWatch = source
    }

    /// Reads what each session's hooks said since the last look, and tells
    /// every client of a state that changed.
    private func readEvents() {
        var changed = false
        for session in sessions.values {
            guard let file = eventsFile(for: session.info.id), let data = FileManager.default.contents(atPath: file.path),
                data != session.lastEvent
            else { continue }
            session.lastEvent = data
            guard let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                let agent = record["agent"] as? String, let event = record["event"] as? String
            else { continue }
            // Its hooks are heard (#129); in a shell, the agent typed in it.
            if hooksHeard(from: session, agent: agent) { changed = true }
            let at = (record["at"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? Date()
            guard case .set(var state) = AgentHooks.change(agent: agent, event: event, input: record["input"] as? [String: Any] ?? [:], now: at)
            else { continue }
            // Still working is working since it began.
            if case .working = state, case .working(let since)? = session.info.state { state = .working(since: since) }
            let note = AgentHooks.note(agent: session.info.agent, beforeAnyEvent: false)
            guard state != session.info.state || note != session.info.stateNote else { continue }
            // Done anew: unseen until a device shows it (#67). Any other
            // state takes that back; a question is told of by itself.
            if case .done = state {
                if session.info.state != state { session.info.unseen = true }
            } else {
                session.info.unseen = nil
            }
            session.info.state = state
            session.info.stateNote = note
            changed = true
        }
        if changed { broadcastSessions() }
    }

    /// Looks up what each agent session is about and tells the clients when
    /// a session's name changed. Reads the agents' files, so off this queue.
    private func refreshSummaries() {
        // Kept fresh while agents work: iOS shows an activity that is not
        // updated as out of date (#168).
        if activityStatus?.isActive == true, configuration.now().timeIntervalSince(activitySentAt) > Self.activityRefresh { updateActivity(force: true) }
        refreshAccountUsage(olderThan: Self.accountInterval)
        guard !summarizing else { return }
        let running = sessions.values.compactMap { session -> SessionSummaries.Running? in
            guard let agent = session.info.agent else { return nil }
            return SessionSummaries.Running(
                id: session.info.id, agent: agent, cwd: session.info.cwd,
                createdAt: session.info.createdAt, conversationID: session.info.conversationID
            )
        }
        guard !running.isEmpty else { return }
        summarizing = true
        let home = configuration.home
        var reports: [SessionID: URL] = [:]
        for session in running where session.agent == "claude" { reports[session.id] = usageFile(for: session.id) }
        workQueue.async { [weak self] in
            var conversations: [Conversation] = []
            for folder in Set(running.map(\.cwd)) {
                conversations += AgentHistory.conversations(in: folder, home: home)
            }
            let matches = SessionSummaries.assign(running, conversations: conversations)
            var usage: [SessionID: SessionUsage] = [:]
            for (id, conversation) in matches {
                if let file = conversation.source { usage[id] = AgentUsage.read(agent: conversation.agent, file: file) }
            }
            // What Claude Code reported itself says more: its limits, and
            // how large its context is.
            for (id, file) in reports {
                if let data = try? Data(contentsOf: file), let reported = StatusLineRelay.usage(from: data) { usage[id] = reported }
            }
            // Copilot CLI keeps a file of a session before there is a
            // conversation to match it by.
            for session in running where session.agent == "copilot" && usage[session.id] == nil {
                if let file = AgentUsage.copilotSessionFile(cwd: session.cwd, startedAfter: session.createdAt, home: home) {
                    usage[session.id] = AgentUsage.read(agent: "copilot", file: file)
                }
            }
            // Every agent's session names a model: the one its settings
            // name, until the session itself records which it uses.
            var configured: [String: String?] = [:]
            for session in running where usage[session.id]?.model == nil {
                let model = configured[session.agent] ?? AgentUsage.configuredModel(agent: session.agent, home: home)
                configured[session.agent] = .some(model)
                guard let model else { continue }
                var known = usage[session.id] ?? SessionUsage()
                known.model = model
                usage[session.id] = known
            }
            self?.queue.async {
                guard let self else { return }
                self.summarizing = false
                var changed = false
                for (id, used) in usage where matches[id] == nil {
                    // Usage can be known before the conversation is. What
                    // was read then is not lost to a later read with less.
                    guard let session = self.sessions[id] else { continue }
                    var used = used
                    if let known = session.info.usage {
                        used.contextTokens = used.contextTokens ?? known.contextTokens
                        used.contextWindow = used.contextWindow ?? known.contextWindow
                        used.effort = used.effort ?? known.effort
                    }
                    guard session.info.usage != used else { continue }
                    session.info.usage = used
                    changed = true
                }
                for (id, conversation) in matches {
                    guard let session = self.sessions[id] else { continue }
                    if session.info.summary != conversation.title || session.info.conversationID != conversation.sessionID {
                        session.info.summary = conversation.title
                        session.info.conversationID = conversation.sessionID
                        changed = true
                    }
                    // A read that found nothing keeps what was known.
                    if let used = usage[id], session.info.usage != used {
                        session.info.usage = used
                        changed = true
                    }
                }
                if changed { self.broadcastSessions() }
            }
        }
    }

    /// Tells the client why, then closes once the message had time to arrive.
    private func refuse(_ client: Client, _ reason: String) {
        guard !client.refused else { return }
        client.refused = true
        send(.error(reason), to: client)
        queue.asyncAfter(deadline: .now() + 0.2) { [weak self, weak client] in
            if let self, let client { self.close(client) }
        }
    }

    private func admit(_ client: Client, as identity: DeviceRegistry.Identity) {
        client.identity = identity
        // A device is as its newest connection says (#233).
        if case .device = identity {
            for other in clients.values where other !== client && other.identity == identity { other.superseded = true }
        }
        send(
            .welcome(
                version: configuration.protocolVersion, host: Host.current().localizedName ?? "Mac", release: configuration.release,
                revision: configuration.revision), to: client)
        if case .device(let id) = identity {
            send(.pushState(push.state(of: id)), to: client)
        }
        send(.sessions(sessions.values.map(\.info).sorted { $0.id < $1.id }), to: client)
        // What it was not told of yet,
        // here or through Apple (#66).
        if noticeKey(of: client) != nil {
            tellUntold(client)
        }
        // What stopped before this client came, until someone has seen it.
        send(.failures(failures), to: client)
        if !accountUsage.isEmpty { send(.accountUsage(accountUsageList()), to: client) }
        send(.folders(folders), to: client)
        send(.tabLayout(tabLayout), to: client)
        send(.keepAwake(keepAwake), to: client)
        send(.keepAwakeOptions(keepAwakeOptions), to: client)
        send(.macInUse(macInUse), to: client)
        // What was seen on another device while this one was away, as far
        // as its agent still says it.
        noticesSeen = noticesSeen.filter { sessions[$0.key]?.info.state == $0.value }
        for (id, state) in noticesSeen { send(.noticeSeen(session: id, state: state), to: client) }
        send(shellSettingsMessage, to: client)
        if let item = configuration.loginItem { send(.startAtLogin(item.isOn), to: client) }
        if client.isAdmin {
            send(.devices(deviceList()), to: client)
        } else {
            broadcastDevices()
        }
    }

    private func deviceList() -> [DeviceInfo] {
        let connected = Set(
            clients.values.compactMap { client -> String? in
                if case .device(let id) = client.identity { return id }
                return nil
            })
        return registry.devices(connected: connected)
    }

    /// Paired devices are the Mac's business only.
    private func broadcastDevices() {
        let list = deviceList()
        for client in clients.values where client.isAdmin {
            send(.devices(list), to: client)
        }
    }

    private func foldersChanged() {
        if let file = configuration.foldersFile, let data = try? JSONEncoder().encode(folders) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        for client in clients.values where client.authenticated {
            send(.folders(folders), to: client)
        }
    }

    /// A piece of a large message of a client's (#289), joined up to
    /// `MessageParts.largestFromAClient`; one larger is refused in words, and
    /// its other pieces are left. Only a client that signed in sends them.
    private func joinPiece(_ frame: DataFrame, from client: Client) {
        guard client.authenticated else { return refuse(client, "malformed message") }
        if client.refusedMessage == frame.session {
            if frame.kind == .messageEnd { client.refusedMessage = nil }
            return
        }
        guard let whole = client.joiner.add(frame) else {
            if client.joiner.joined > MessageParts.largestFromAClient {
                client.joiner.reset()
                if frame.kind == .messagePart { client.refusedMessage = frame.session }
                send(.error(HostErrorWords.tooLargeMessage), to: client)
            }
            return
        }
        if whole.count > MessageParts.largestFromAClient {
            return send(.error(HostErrorWords.tooLargeMessage), to: client)
        }
        if let message = MessageCoding.decode(ClientMessage.self, from: whole), message.isKnown(toHostAt: configuration.protocolVersion) {
            handle(message, from: client)
        } else {
            Self.logUnread(whole, from: client.name)
            send(.error("malformed message"), to: client)
        }
    }

    private func handle(_ frame: DataFrame, from client: Client) {
        if frame.kind == .messagePart || frame.kind == .messageEnd {
            return joinPiece(frame, from: client)
        }
        guard client.authenticated, frame.kind == .input,
            client.attached.contains(frame.session), let session = sessions[frame.session]
        else { return }
        if TerminalReply.isReply(frame.payload) {
            // An emulator answering the program's question, not a person
            // typing. Only the answer of the client in use is passed on, and
            // it does not move the session to that client.
            if session.arbiter.answerer == client.id { session.process.write(frame.payload) }
            return
        }
        // Typing takes control of the session's size.
        if session.arbiter.activity(client.id) { applySize(of: session) }
        used(by: client)
        if session.info.link != nil, session.info.link?.hooks == nil, session.firstPromptAt == nil,
            session.firstPromptInput.submitted(frame.payload)
        {
            session.firstPromptAt = configuration.now()
        }
        session.process.write(frame.payload)
        // It may have stopped the turn, and not every agent says so.
        if session.info.state?.isWorking == true, AgentHooks.mayStopATurn(frame.payload) {
            session.info.state = nil
            session.info.unseen = nil
            broadcastSessions()
        }
    }

    /// Allow or Deny, given away from the session: typed only while the
    /// agent's terminal shows that very question (`AgentAnswer.shows`).
    private func answerPermission(_ choice: PermissionChoice, state: AgentState, in session: Session, for client: Client) {
        guard let question = ComposeSend.question(of: state) else { return }
        let mirror = session.mirror
        let agent = session.info.agent ?? session.info.typedAgent
        session.mirrorQueue.async { [weak self, weak session, weak client] in
            let shown = AgentAnswer.shows(question, agent: agent, on: mirror.text)
            self?.queue.async {
                guard let self, let session else { return }
                guard shown, session.info.state == state else {
                    if let client { self.send(.error(shown ? PushWords.movedOn : PermissionChoice.notShown), to: client) }
                    return
                }
                self.handleNotices(self.notices.handle(session: session.info.id, state: state, how: .answered, now: self.configuration.now()))
                for step in AgentAnswer.steps(agent: agent, state: state, text: choice.rawValue) { session.process.write(Data(step.utf8)) }
                // A refusal stops the turn, which not every agent says.
                guard choice == .deny else { return }
                session.info.state = nil
                session.info.unseen = nil
                self.broadcastSessions()
            }
        }
    }

    private func requestAgents(for client: Client, refresh: Bool) {
        if let agents, !refresh {
            send(.agents(agents), to: client)
            return
        }
        agentWaiters.append(client.id)
        guard !detecting else { return }
        detecting = true
        let detect = configuration.detectAgents
        detectionQueue.async { [weak self] in
            let found = detect()
            self?.queue.async {
                guard let self else { return }
                self.agents = found
                self.detecting = false
                for id in self.agentWaiters {
                    if let waiter = self.clients[id] { self.send(.agents(found), to: waiter) }
                }
                self.agentWaiters.removeAll()
            }
        }
    }

    // MARK: Sessions

    @discardableResult
    private func create(
        _ request: CreateRequest, for client: Client?, conversationID: String? = nil, openedBy: SessionID? = nil
    ) -> SessionID? {
        // The host's home: the user's, or a test's own, never the home of
        // the person running the tests.
        var cwd = request.cwd ?? configuration.home
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: cwd, isDirectory: &isDirectory) || !isDirectory.boolValue {
            cwd = configuration.home
        }
        let size = request.size.clamped
        let id = nextSessionID
        var command = request.command
        var environment = HostEnvironment.sessionEnvironment()
        let agent = SessionSummaries.agent(forCommand: command)
        // AgentTerm starts an agent with no arguments of its own (#129): its
        // hooks and Claude Code's status line come from its own
        // configuration, which `agenttermd setup` adds to. Every session, a shell's too, has
        // what they need to reach this host: an agent typed by hand in it
        // is heard as one started from a button.
        if let events = eventsFile(for: id) {
            try? FileManager.default.removeItem(at: events)
            environment[AppChannel.current.eventsVariable] = events.path
        }
        if let usage = usageFile(for: id) {
            try? FileManager.default.removeItem(at: usage)
            environment[AppChannel.current.usageVariable] = usage.path
        }
        if let directory = configuration.agentsDirectory, let agent = SessionSummaries.agent(forCommand: command), let text = command,
            text == agent || text.hasPrefix(agent + " ")
        {
            command = shellQuote((directory as NSString).appendingPathComponent(agent)) + text.dropFirst(agent.count)
        }
        // A shell is the program picked in Settings > Shell; a command is
        // started by the login shell, for which it is written.
        let isShell = (request.command ?? "").isEmpty
        let program = program(forCommand: request.command)
        var startup = isShell ? shellSettings.startup : nil
        if startup?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { startup = nil }
        let process: PTYProcess
        do {
            process = try PTYProcess(
                executable: program,
                arguments: HostEnvironment.shellArguments(command: command, shell: program),
                environment: environment,
                cwd: cwd,
                size: size,
                queue: queue
            )
        } catch {
            // The refusal names the launch it answers (#189).
            if let client { send(.error("\(error)", request: request.requestID), to: client) }
            return nil
        }

        nextSessionID += 1
        let fallbackTitle =
            request.command?.split(separator: " ").first.map(String.init)
            ?? (program as NSString).lastPathComponent
        let info = SessionInfo(
            id: id, title: request.title ?? fallbackTitle, cwd: cwd, size: size, createdAt: Date(),
            agent: SessionSummaries.agent(forCommand: request.command),
            // A session started with an agent's own resume command is that
            // conversation's, whoever typed the command.
            conversationID: conversationID ?? SessionSummaries.resumedConversation(inCommand: request.command),
            stateNote: agent.flatMap { AgentHooks.note(agent: $0, beforeAnyEvent: true) }
        )
        let session = Session(info: info, process: process, screenLines: configuration.screenLines, recentOutput: configuration.scrollbackLimit)
        if info.agent != nil {
            session.info.link = AgentLink()
            session.agentSince = configuration.now()
        }
        session.isShell = isShell
        if info.agent == nil { session.info.running = !isShell }
        session.info.openedBy = openedBy
        session.pendingTyped = request.typed.flatMap { $0.isEmpty ? nil : $0 }
        session.pendingStartup = startup
        sessions[id] = session

        process.onOutput = { [weak self, weak session] data in
            guard let self, let session else { return }
            self.record(data, in: session)
        }
        process.onExit = { [weak self] status in
            self?.sessionExited(id, status: status)
        }

        // The creator learns of its session with its request (#189).
        if let client { attach(client, to: session, size: size, request: request.requestID) }
        broadcastSessions()
        // An agent that was not in use until now: ask its service right away.
        refreshAccountUsage(olderThan: Self.accountInterval)
        return id
    }

    // MARK: Start at Login

    /// Start at Login as the clients were last told.
    private var startAtLoginSaid: Bool?

    /// Start at Login turned on or off outside AgentTerm, in System Settings
    /// or by removing the launch agent: every client is told.
    private func checkLoginItem() {
        guard let item = configuration.loginItem else { return }
        let on = item.isOn
        guard on != startAtLoginSaid else { return }
        let first = startAtLoginSaid == nil
        startAtLoginSaid = on
        // The first look only notes it: each client was told at its welcome.
        if first { return }
        for client in clients.values where client.authenticated { send(.startAtLogin(on), to: client) }
    }

    // MARK: Whether an agent talks to the host (#129)

    /// The shells whose hooks were heard before the agent typed in them was
    /// found, for when it is.
    private var heardEarly: Set<SessionID> = []

    /// An agent's hooks were heard, which name their agent: in a shell, one
    /// typed there. Returns whether the session changed.
    private func hooksHeard(from session: Session, agent: String) -> Bool {
        let before = session.info
        if session.info.agent == nil {
            if session.info.typedAgent == nil, SessionSummaries.agent(forCommand: agent) != nil { typedAgentFound(agent, in: session) }
            guard session.info.typedAgent != nil else {
                heardEarly.insert(session.info.id)
                return false
            }
        }
        session.info.link?.hooks = true
        return session.info != before
    }

    /// An agent typed by hand in a shell was found: the shell is its session
    /// while it runs, what was heard before it included.
    private func typedAgentFound(_ agent: String, in session: Session) {
        session.info.typedAgent = agent
        session.firstPromptAt = nil
        session.firstPromptInput = FirstPromptInput()
        session.agentSince = configuration.now()
        session.info.link = AgentLink(hooks: heardEarly.remove(session.info.id) != nil ? true : nil)
    }

    /// How late what is done now and then may be, so that the system wakes for
    /// it together with something else.
    private static func leeway(of interval: TimeInterval) -> DispatchTimeInterval { .milliseconds(Int(interval * 200)) }

    /// A program that starts or ends in a terminal writes to it, if only its
    /// command or the next prompt: looked at a moment after output, and not
    /// at all while every session is quiet.
    private func lookAtAgentLinksSoon() {
        guard !isLookingSoon else { return }
        isLookingSoon = true
        queue.asyncAfter(deadline: .now() + configuration.foregroundInterval) { [weak self] in
            guard let self else { return }
            self.isLookingSoon = false
            self.lookAtAgentLinks()
        }
    }
    private var isLookingSoon = false

    /// Looks at each session's agent: one typed in a shell is found from
    /// the program in front of its terminal, and goes when the shell is in
    /// front again; hooks not heard from within a grace of the first message
    /// are said missing.
    private func lookAtAgentLinks() {
        var changed = false
        let now = configuration.now()
        for session in sessions.values {
            // Whether closing it stops a program at work, asked first then.
            if session.info.agent == nil {
                let running = !session.isShell || session.process.runsAnotherProgram
                if running != session.info.running {
                    session.info.running = running
                    changed = true
                }
            }
            if session.info.agent == nil, let front = session.process.foregroundCommand {
                let typed = SessionSummaries.agent(forCommand: front)
                if let typed, typed != session.info.typedAgent {
                    typedAgentFound(typed, in: session)
                    changed = true
                } else if typed == nil, session.info.typedAgent != nil {
                    // It ended: a shell again, with nothing of the agent's.
                    session.info.typedAgent = nil
                    session.info.link = nil
                    session.info.state = nil
                    session.info.unseen = nil
                    session.agentSince = nil
                    heardEarly.remove(session.info.id)
                    changed = true
                }
            }
            guard var link = session.info.link, let since = session.agentSince, now.timeIntervalSince(since) >= configuration.linkGrace else { continue }
            if link.hooks == nil, let submitted = session.firstPromptAt, now.timeIntervalSince(submitted) >= configuration.linkGrace {
                link.hooks = false
            }
            if link != session.info.link {
                session.info.link = link
                changed = true
            }
        }
        if changed { broadcastSessions() }
    }

    // MARK: Setting the agents up (#129)

    /// The agents being set up or taken out now.
    private var agentSetupBusy: Set<String> = []
    /// What was last found, for a client that asks while it is looked at again.
    private var lastAgentSetup: AgentSetupReport?

    /// Asks each agent what it has of AgentTerm's, off the host's queue, and
    /// tells the client that asked, or every client.
    private func reportAgentSetup(to client: Client?) {
        guard let setup = configuration.agentSetup else { return }
        workQueue.async { [weak self] in
            let found = setup.report()
            self?.queue.async {
                guard let self else { return }
                var report = found
                report.busy = self.agentSetupBusy.sorted()
                self.lastAgentSetup = report
                if let client {
                    self.send(.agentSetup(report), to: client)
                } else {
                    for client in self.clients.values where client.authenticated { self.send(.agentSetup(report), to: client) }
                }
            }
        }
    }

    /// Adds AgentTerm's hooks to an agent's own
    /// configuration, or every installed one's, or takes them out; every
    /// client is told when it starts and when it is done.
    private func runAgentSetup(agent: String?, remove: Bool) {
        guard let setup = configuration.agentSetup else { return }
        let agents = agent.map { [$0] } ?? (lastAgentSetup?.agents.filter(\.installed).map(\.agent) ?? AgentDetector.known.map(\.id))
        agentSetupBusy.formUnion(agents)
        if var report = lastAgentSetup {
            report.busy = agentSetupBusy.sorted()
            for client in clients.values where client.authenticated { send(.agentSetup(report), to: client) }
        }
        workQueue.async { [weak self] in
            for agent in agents {
                if remove { setup.remove(agent) } else { setup.install(agent) }
            }
            self?.queue.async {
                guard let self else { return }
                self.agentSetupBusy.subtract(agents)
                self.reportAgentSetup(to: nil)
            }
        }
    }

    // MARK: Attaching

    /// `request`: the `CreateRequest.requestID` of the `create` that made
    /// the session, for its creator (#189).
    private func attach(_ client: Client, to session: Session, size: TermSize, have: Int? = nil, history: Int? = nil, request: Int? = nil) {
        client.attached.insert(session.info.id)
        client.behind[session.info.id] = nil
        // Watching is not using: this only sets the size if nobody else is attached.
        let changed = session.arbiter.update(client.id, size: size)
        if changed {
            session.info.size = session.arbiter.currentSize
            session.process.resize(session.info.size)
            let size = session.info.size, mirror = session.mirror
            session.mirrorQueue.async {
                mirror.resize(size)
                session.packLinesLater()
            }
        }
        send(.attached(session.info, request: request), to: client)
        let id = session.info.id
        // A count out of range is no count (#271): `written - have` would
        // stop the host.
        if let have, have >= 0, have <= session.written, session.written - have <= session.scrollback.count {
            // A client that was here before, a phone after its network
            // changed: its terminal has all up to `have`, so only what came
            // since is sent, not a screen it would only draw again.
            client.awaitingScreen[id] = nil
            sendReplay(session.scrollback.suffix(session.written - have), of: session, from: have, above: nil, to: client)
            return
        }
        sendScreen(of: session, history: history, to: client)
    }

    /// The screen as it is now, with the lines above it, written out for the
    /// size the session has, on the session's own queue. To the client it is
    /// output like any other, and it counts on from the end of it as it
    /// would after the session's own; what the session writes meanwhile
    /// follows it.
    private func sendScreen(of session: Session, history: Int?, to client: Client) {
        let id = session.info.id
        attachments += 1
        let attachment = attachments
        client.awaitingScreen[id] = (attachment, [])
        let written = session.written
        let mirror = session.mirror
        session.mirrorQueue.async { [weak self] in
            let replay = mirror.snapshot(linesAbove: history)
            let above = mirror.linesAbove
            session.packLinesLater()
            self?.queue.async {
                guard let self, let session = self.sessions[id], let waiting = client.awaitingScreen[id], waiting.attach == attachment,
                    client.attached.contains(id)
                else { return }
                client.awaitingScreen[id] = nil
                self.sendReplay(replay, of: session, from: written - replay.count, above: above, to: client)
                for frame in waiting.output { self.send(frame, to: client) }
            }
        }
    }

    /// Counts attaches, to tell a screen still on its way from a newer one.
    private var attachments = 0

    private func sendReplay(_ replay: Data, of session: Session, from: Int, above: Int?, to client: Client) {
        send(.replaying(session: session.info.id, from: from, above: above), to: client)
        // In pieces: the whole of it may be larger than one message may be.
        var start = replay.startIndex
        while start < replay.endIndex {
            let end = replay.index(start, offsetBy: Self.replayPiece, limitedBy: replay.endIndex) ?? replay.endIndex
            send(DataFrame(kind: .output, session: session.info.id, payload: Data(replay[start..<end])), to: client)
            start = end
        }
        // The replay holds the questions the program once asked its terminal
        // (which terminal are you, where is the cursor). The client must not
        // answer those again: the answers would reach the program as if they
        // were typed. This marks where the replay ends.
        send(.replayed(session: session.info.id), to: client)
        announceSize(of: session)
    }

    /// How much of a replay goes in one message. Well under what a message
    /// may hold, and small enough that live output is not kept waiting.
    private static let replayPiece = 256 * 1024

    private func record(_ data: Data, in session: Session) {
        var typedAfter = 0.3
        if let startup = session.pendingStartup {
            // Run first, a line at a time with Return, as a person types
            // them; what is to be typed after it waits a little longer.
            session.pendingStartup = nil
            typedAfter = 0.6
            let lines = startup.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r") + "\r"
            queue.asyncAfter(deadline: .now() + 0.3) { [weak session] in session?.process.write(Data(lines.utf8)) }
        }
        if let typed = session.pendingTyped {
            // The shell has started to write its prompt: typed a moment
            // later, once the prompt is out, and never with Return.
            session.pendingTyped = nil
            let text = typed.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            queue.asyncAfter(deadline: .now() + typedAfter) { [weak session] in session?.process.write(Data(text.utf8)) }
        }
        let mirror = session.mirror
        let count = data.count
        session.mirrorBacklog += count
        mostEverBehind = max(mostEverBehind, session.mirrorBacklog)
        // The emulator is slower than a program that prints without end:
        // past the bound the program waits for it, as a terminal that cannot
        // keep up makes it wait, rather than the host keeping all (#327).
        if session.mirrorBacklog > Self.mirrorMostBehind { session.process.pauseReading() }
        session.mirrorQueue.async { [weak self, weak session] in
            mirror.feed(data)
            session?.packLinesLater()
            self?.queue.async {
                guard let session else { return }
                session.mirrorBacklog -= count
                if session.mirrorBacklog <= Self.mirrorMostBehind / 2 { session.process.resumeReading() }
            }
        }
        session.scrollback.append(data)
        session.written += data.count
        lookAtAgentLinksSoon()
        let frame = DataFrame(kind: .output, session: session.info.id, payload: data)
        for id in session.arbiter.clients {
            guard let client = clients[id] else { continue }
            // A client that does not read is not sent more of it, and is
            // caught up from here once it reads again (#270).
            if client.behind[session.info.id] != nil { continue }
            if client.unsent > Self.mostUnsent, client.awaitingScreen[session.info.id] == nil {
                client.behind[session.info.id] = session.written - data.count
                continue
            }
            // After its screen, which is still being written out.
            if client.awaitingScreen[session.info.id] != nil {
                client.awaitingScreen[session.info.id]?.output.append(frame)
            } else {
                send(frame, to: client)
            }
        }
    }

    /// Resizes the PTY to the arbiter's size and tells every attached client.
    private func applySize(of session: Session) {
        session.info.size = session.arbiter.currentSize
        session.process.resize(session.info.size)
        let size = session.info.size, mirror = session.mirror
        session.mirrorQueue.async {
            mirror.resize(size)
            session.packLinesLater()
        }
        announceSize(of: session)
    }

    private func announceSize(of session: Session) {
        let driver = session.arbiter.driver
        let by = driver.flatMap { clients[$0] }.map(sizeDriver)
        for id in session.arbiter.clients {
            guard let client = clients[id] else { continue }
            let drives = driver == id
            send(.resized(session: session.info.id, size: session.info.size, driver: drives, by: drives ? nil : by), to: client)
        }
    }

    /// Who a client is, for the others' banners (#120): the Mac's own app
    /// by the Mac's name, a device by the name it gave and what it said it
    /// is (#157).
    private func sizeDriver(_ client: Client) -> SizeDriver {
        if client.identity == .local, client.name == "Mac" { return SizeDriver(name: Host.current().localizedName ?? "Mac", kind: .mac) }
        return SizeDriver(name: client.name.isEmpty ? "another device" : client.name, kind: client.kind)
    }

    /// Ends a session the user asked to end, and with an agent's the shells
    /// beside it (#145): its tab holds them, and closing it closes
    /// all it holds, on the Mac and on the iPhone alike. An agent that ends
    /// by itself still leaves them to the user.
    private func endWithWhatItOpened(_ session: Session) {
        let id = session.info.id
        for shell in sessions.values where shell.info.openedBy == id { end(shell) }
        end(session)
    }

    /// Ends a session as closing its window does, and kills what is left of
    /// it three seconds on: a program may take no notice of the hang-up.
    private func end(_ session: Session) {
        session.endAsked = true
        session.process.hangUp()
        queue.asyncAfter(deadline: .now() + 3) { [weak session] in session?.process.forceKill() }
    }

    private func sessionExited(_ id: SessionID, status: Int32) {
        guard let session = sessions.removeValue(forKey: id) else { return }
        if let file = usageFile(for: id) {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(atPath: StatusLineRelay.failureFile(for: file.path))
        }
        if let file = eventsFile(for: id) { try? FileManager.default.removeItem(at: file) }
        if !session.endAsked, let reason = Self.unexpectedEnd(code: status) {
            report(
                PartFailure(
                    part: .session, name: session.info.displayName, at: Date(), ended: [EndedSession(session.info)], restarted: false,
                    reason: reason))
        }
        for clientID in session.arbiter.clients {
            guard let client = clients[clientID] else { continue }
            client.attached.remove(id)
            send(.exited(session: id, status: status), to: client)
        }
        broadcastSessions()
    }
}
#endif

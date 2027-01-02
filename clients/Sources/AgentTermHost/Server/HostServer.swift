#if os(macOS)
import AgentTermProtocol
import Foundation
import Network

/// Owns every terminal session and serves them to clients over WebSocket.
///
/// All state is confined to one serial queue.
public final class HostServer {
    let configuration: Configuration
    let queue = DispatchQueue(label: "agentterm.host")
    let detectionQueue = DispatchQueue(label: "agentterm.host.detect")
    /// File reading for clients, kept off the queue that moves terminal bytes.
    let workQueue = DispatchQueue(label: "agentterm.host.work", qos: .userInitiated, attributes: .concurrent)

    /// This Mac's own app connects to it.
    private var loopback: NWListener?
    let remote: RemoteListeners
    private var summaryTimer: DispatchSourceTimer?
    /// Files of the host's that could not be read and were set aside, told
    /// of once it runs (#273).
    private var setAsideAtStart: [(what: String, at: URL)] = []
    var summarizing = false
    let accounts: AccountUsageKeeper
    var clients: [ClientID: Client] = [:]
    var sessions: [SessionID: Session] = [:]
    var nextClientID: ClientID = 1
    var nextSessionID: SessionID = 1
    var agents: [AgentInfo]?
    var agentWaiters: [ClientID] = []
    var detecting = false
    var folders: [String] = []
    let registry: DeviceRegistry
    /// Parts that stopped without being asked to, until the user has seen
    /// them on one of the clients.
    var failures: [PartFailure] = []

    /// What a session's agent said or asks that the user has seen on one
    /// device (#60), for the devices that connect later.
    var noticesSeen: [SessionID: AgentState] = [:]
    /// The devices told through Apple while they are away (#66).
    let push: PushCenter
    let activity: ActivityFeed
    /// What agents asked and finished, and what stopped work (#66).
    let notices: NoticeCenter
    /// What this host notes about itself in the state folder while it runs.
    var marker: HostMarker?
    var markerFile: URL?

    public init(configuration: Configuration) {
        self.configuration = configuration
        registry = DeviceRegistry(localToken: configuration.token, file: configuration.devicesFile)
        push = PushCenter(relay: configuration.pushRelay, file: configuration.pushesFile, transport: configuration.pushTransport, queue: queue)
        notices = NoticeCenter(file: configuration.noticesFile)
        remote = RemoteListeners(configuration: configuration, queue: queue)
        awake = AwakeKeeper(configuration: configuration, queue: queue)
        accounts = AccountUsageKeeper(fetch: configuration.fetchAccountUsage, queue: queue, workQueue: workQueue)
        activity = ActivityFeed(configuration: configuration, queue: queue, push: push)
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
            awake.restore(isOn: saved.keepAwake ?? false, options: saved.keepAwakeOptions ?? KeepAwakeOptions())
            startAtLoginChosen = saved.startAtLoginChosen ?? false
            shellSettings = saved.shell ?? ShellSettings()
        }
        if let file = tabLayoutFile, let data = try? Data(contentsOf: file),
            let saved = try? JSONDecoder().decode(TabLayout.self, from: data)
        {
            tabLayout = saved
        }
        connectParts()
    }

    /// Tells the parts what they need to know, and what to do with what
    /// they have to say.
    private func connectParts() {
        remote.accept = { [weak self] in self?.accept($0, way: $1) }
        remote.turnedOff = { [weak self] way in
            guard let self else { return }
            for client in self.clients.values where client.way == way { self.close(client) }
        }
        remote.told = { [weak self] states, routes in
            guard let self else { return }
            for client in self.clients.values {
                if client.isAdmin { self.send(.remoteWays(states), to: client) }
                guard client.asksForRoutes, client.routesTold != routes else { continue }
                client.routesTold = routes
                self.send(.routes(routes), to: client)
            }
        }
        remote.failed = { [weak self] in self?.report($0) }
        remote.recovered = { [weak self] in self?.takeBack(failure: $0) }
        awake.sessions = { [weak self] in self?.sessions.values.map(\.info) ?? [] }
        awake.changed = { [weak self] in
            self?.saveSettings()
            self?.broadcastKeepAwake()
        }
        awake.refused = { [weak self] in self?.report($0) }
        awake.heldAgain = { [weak self] id in
            // Said in the report that is still there.
            guard let self, let index = self.failures.firstIndex(where: { $0.id == id }) else { return }
            self.failures[index].restarted = true
            self.saveFailures()
            self.broadcastFailures()
        }
        accounts.changed = { [weak self] list in
            guard let self else { return }
            for client in self.clients.values where client.identity != nil { self.send(.accountUsage(list), to: client) }
        }
        activity.status = { [weak self] in
            AgentsStatus.of(sessions: self?.sessions.values.map(\.info).sorted { $0.id < $1.id } ?? [], failures: self?.failures ?? [])
        }
        activity.present = { [weak self] in self?.presentDevices ?? [] }
        activity.deliver = { [weak self] in self?.sendPush($0) }
    }

    let awake: AwakeKeeper

    /// How shells are started (Settings > Shell).
    var shellSettings = ShellSettings()

    /// Whether the user has turned Start at Login on or off.
    var startAtLoginChosen = false

    /// True while the Mac is being kept awake. For tests.
    public var isKeepingAwake: Bool { queue.sync { awake.isHeld } }
    /// True while the display is being kept on too. For tests.
    public var isKeepingDisplayAwake: Bool { queue.sync { awake.holdsDisplay } }

    /// How the tabs are arranged, for every client. Kept next to the folders.
    var tabLayout = TabLayout()

    // MARK: Lifecycle

    /// Starts listening on the loopback interface and returns the bound port.
    /// The Tailscale listener is added when the interface is up, now or later.
    @discardableResult
    public func start() throws -> UInt16 {
        let port = try listen(on: "127.0.0.1", port: configuration.port)
        // Of a host that died with its sessions: this one has the port now.
        queue.sync { removePictures(of: nil) }
        queue.sync { if let aside = remote.load() { setAsideAtStart.append(("the ways to reach this Mac", aside)) } }
        // The login shell is asked once, here off every queue, so that what
        // needs its PATH or the agents' folders (#264) does not wait for it.
        DispatchQueue.global(qos: .utility).async { _ = LoginShellPath.shared.value() }
        let deaths = queue.sync {
            remote.port = port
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
            self.awake.update()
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
            awake.lookAgainWhenDue()
        }
        summaries.resume()
        guard configuration.listenOnTailscale else { return port }

        queue.sync { remote.start() }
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
            remote.stop()
            summaryTimer?.cancel()
            eventsWatch?.cancel()
            eventsWatch = nil
            summaryTimer = nil
            loopback?.cancel()
            loopback = nil
            clients.values.forEach { client in
                client.connection.cancel()
                client.tunnels.values.forEach { $0.close() }
            }
            clients.removeAll()
            sessions.values.forEach {
                $0.endAsked = true
                $0.process.hangUp()
            }
            sessions.removeAll()
            removePictures(of: nil)
            awake.letGo()
        }
    }

    public var sessionCount: Int { queue.sync { sessions.count } }

    // MARK: Whether someone is at the Mac (#22, #24)

    var macInUse = true
    /// A device, not this Mac's own app, was the last to be used: until the
    /// Mac app is used again, no one is at the Mac, whether its app is in
    /// front or its keyboard was touched for something else. A phone put
    /// away is still the one in use: what an agent says goes to it.
    var usedOnDevice = false

    /// Blocks until the listener is ready. Must not be called on `queue`.
    private func listen(on host: String, port: UInt16) throws -> UInt16 {
        let listener = try RemoteListeners.listener(on: host, port: port) { [weak self] in self?.accept($0, way: nil) }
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
        queue.sync { loopback = listener }
        return listener.port?.rawValue ?? port
    }

    // MARK: Connections

    /// The most ever waiting to go to one client, for the tests.
    var largestUnsent: Int { queue.sync { mostEverUnsent } }
    var mostEverUnsent = 0
    /// The most output ever waiting for a session's mirror, for the tests.
    var largestMirrorBacklog: Int { queue.sync { mostEverBehind } }
    var mostEverBehind = 0

    // MARK: Messages

    /// Watches the folder the hooks write in, so that a state is known when
    /// it begins rather than at the next refresh.
    var eventsWatch: DispatchSourceFileSystemObject?

    // MARK: Start at Login

    /// Start at Login as the clients were last told.
    var startAtLoginSaid: Bool?

    // MARK: Whether an agent talks to the host (#129)

    /// The shells whose hooks were heard before the agent typed in them was
    /// found, for when it is.
    var heardEarly: Set<SessionID> = []

    /// How late what is done now and then may be, so that the system wakes for
    /// it together with something else.
    static func leeway(of interval: TimeInterval) -> DispatchTimeInterval { .milliseconds(Int(interval * 200)) }
    var isLookingSoon = false

    // MARK: Setting the agents up (#129)

    /// The agents being set up or taken out now.
    var agentSetupBusy: Set<String> = []
    /// What was last found, for a client that asks while it is looked at again.
    var lastAgentSetup: AgentSetupReport?

    // MARK: Attaching

    /// Counts attaches, to tell a screen still on its way from a newer one.
    var attachments = 0
}
#endif

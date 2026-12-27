import AgentTermClient
import AgentTermHost
import AgentTermProtocol
import AgentTermTelemetry
import AgentTermTerminal
import AppKit
import Combine
import SwiftUI

struct PairingCode: Equatable {
    let code: String
    let expiresAt: Date
}

struct Folder: Identifiable, Hashable {
    let path: String
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

enum ConnectionStatus: Equatable {
    case connecting
    case connected
    case failed(String)
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var status: ConnectionStatus = .connecting
    @Published private(set) var folders: [Folder] = []
    @Published private(set) var sessions: [SessionInfo] = []
    @Published private(set) var agents: [AgentInfo] = []
    @Published private(set) var agentsLoaded = false
    @Published var selectedFolder: String?
    /// What is in front, the session and the item each group shows (`groupShown`), is told by `front` only, not by the
    /// whole model: opening or picking a tab updated every view of the
    /// window, 20 to 45 ms of the main thread, and only what shows the tab
    /// in front need be (#178, the owner's decision, 2026-11-21).
    let front = FrontState()

    var selectedSession: SessionID? {
        willSet { if newValue != selectedSession { front.objectWillChange.send() } }
        didSet {
            hideNoticeOfTheSessionInFront()
            if selectedSession != oldValue { frontChanged() }
            guard selectedSession != oldValue, let session = sessions.first(where: { $0.id == selectedSession }) else { return }
            if folders.contains(where: { $0.path == session.cwd }) { selectedFolder = session.cwd }
        }
    }
    /// Sessions currently sized by another device, with that device's grid.
    @Published private(set) var foreignSizes: [SessionID: TermSize] = [:]
    /// Who decides each of those sizes, when the host says (#120).
    @Published private(set) var sizeDrivers: [SessionID: SizeDriver] = [:]
    private var observers: Set<AnyCancellable> = []
    /// What each agent's account has used and has left, by agent.
    @Published private(set) var accountUsage: [String: AccountUsage] = [:]

    /// Asks the agents' services again.
    func refreshAccountUsage() {
        connection?.send(.accountUsage(refresh: true))
    }

    /// How the running host's version compares with this app's. A host
    /// keeps running across an update of the app, so after one it can be
    /// the old version's.
    @Published private(set) var hostMatch = ProtocolMatch.same

    /// A host that speaks this app's protocol but was built from other
    /// sources than the host this app comes with (#121): one left running
    /// when the app was updated, the release it says it is from, and how
    /// that compares with this app's. Nil when it is the same host, or when
    /// that is not known (a host before protocol 23, a build outside an app
    /// bundle). A release that changes nothing of the host is not pointed
    /// out: restarting the host ends its sessions.
    @Published private(set) var otherBuildOfHost: OtherBuildOfHost?

    struct OtherBuildOfHost: Equatable {
        let release: String?
        let match: ProtocolMatch
    }

    static func otherBuild(release: String?, revision: String?, own: String? = AppVersion.hostRevision) -> OtherBuildOfHost? {
        guard let revision, let own, revision != own else { return nil }
        return OtherBuildOfHost(release: release, match: AppVersion.match(host: release))
    }

    /// Parts of AgentTerm on the Mac on screen that stopped without being
    /// asked to, as its host reports them, until they are dismissed.
    @Published private(set) var failures: [PartFailure] = []

    /// The user has seen it: it goes here and on every other device.
    func dismiss(_ failure: PartFailure) {
        failures.removeAll { $0.id == failure.id }
        connection?.send(.dismissFailure(id: failure.id))
    }

    /// When this Mac's host died lately, as the app saw it go. A host that
    /// dies this often within a minute is not started again by itself.
    private var hostDeaths: [Date] = []
    /// Three times in sixty seconds, as the host counts too.
    static let deathsThatBreak = HostMarker.deathsThatBreak
    static let deathWindow = HostMarker.deathWindow
    /// True when the host died too often to be started again by itself.
    @Published private(set) var hostBroken = false
    /// How often it died within the minute, for saying so.
    @Published private(set) var recentDeaths = 0
    /// How the last host this app started ended, in words, once it has.
    @Published private(set) var lastHostExit: String?
    /// The host this app started last, and whether it ever answered.
    private var launchedHost: pid_t?
    private var launchedHostAnswered = false
    /// Counts the starts, so that what is learnt of one that is over is dropped.
    private var launchCount = 0
    /// Why the host this app started could not be started: it ended
    /// before it ever answered.
    private var launchFailure: String?

    /// What the launch screen says when the host keeps dying.
    var brokenReason: String {
        var text = "It stopped unexpectedly \(recentDeaths) times within a minute, so it is not started again by itself."
        if let lastHostExit { text += " The last time, \(lastHostExit)." }
        text += " Try Again starts it; its log is \((DaemonLauncher.logFile.path as NSString).abbreviatingWithTildeInPath)."
        return text
    }

    /// Stops the host that is running and starts this app's own in its
    /// place. Its sessions end with it.
    func restartHost() {
        let port = port
        hostMatch = .same
        otherBuildOfHost = nil
        otherHost = nil
        otherHostPID = nil
        launchedDaemon = false
        connectAttempts = 0
        DispatchQueue.global(qos: .userInitiated).async {
            let listener = DaemonLauncher.listener(onPort: port)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // Never a program that is not a host (#204); and nothing
                // stopped is said, and not counted as stopping (#306): the
                // next time the host dies is a death.
                let restart = DaemonLauncher.restart(of: listener)
                guard case .stop(let pid) = restart else {
                    self.notice = restart.refusal(port: port)
                    return
                }
                self.stoppingHost = true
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
    @Published private(set) var otherHost: PortHolder?
    /// The other copy's host, which Use This App's Host stops; never set
    /// for a program that is not a host.
    private var otherHostPID: pid_t?

    /// Looks at which program is the host, off the main thread.
    private func checkWhoseHost() {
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
                self?.otherHost = holder
                self?.otherHostPID = foreign.flatMap { DaemonLauncher.isAHost($0.path) ? $0.pid : nil }
            }
        }
    }

    /// Stops the other copy's host and starts this app's own in its place.
    /// The sessions the other host holds end with it.
    func replaceOtherHost() {
        guard let pid = otherHostPID else { return }
        stoppingHost = true
        otherHost = nil
        otherHostPID = nil
        // The connection closes when the host goes; reconnecting then
        // starts the bundled one.
        launchedDaemon = false
        connectAttempts = 0
        DaemonLauncher.stop(pid)
    }

    /// How the tabs of the middle pane are arranged: order, pins and groups.
    /// The host keeps it, so the phones show the same pins and groups.
    @Published var tabLayout = AppModel.savedTabLayout() {
        didSet {
            guard tabLayout != oldValue else { return }
            saveTabLayout()
            if tabLayoutKnown, !applyingHostLayout { connection?.send(.setTabLayout(tabLayout)) }
        }
    }
    /// True once the host has sent the arrangement it keeps.
    var tabLayoutKnown = false
    private var applyingHostLayout = false

    /// The panes of each project's place in the middle of the window
    /// (#69), by the project's folder; "" for the sessions of no folder in
    /// the list. Kept by this app, for each Mac it shows.
    @Published var workspaces: [String: PaneLayout] = AppModel.savedWorkspaces(for: nil) {
        didSet { if workspaces != oldValue { saveWorkspaces() } }
    }
    /// The project whose panes are on show.
    @Published var shownProject = ""
    /// How each agent's own shells are laid out beside it in its tab, by the
    /// tab id of its session.
    @Published var agentAreas: [String: AgentArea] = AppModel.savedAgentAreas(for: nil) {
        didSet { if agentAreas != oldValue { saveAgentAreas() } }
    }
    /// The part of an agent's area the keyboard is in, by the agent's tab.
    @Published var agentAreaFocus: [String: AgentAreaPart] = [:]
    /// The part of an agent's area shown alone for a while, filling it
    /// (#69); not kept when the app quits.
    @Published var agentAreaAlone: [String: AgentAreaPart] = [:]
    /// The user's Shells tabs split as an agent's area is, by the group's
    /// tab: a shell on the right and one below (the owner's request,
    /// 2026-11-21), and the parts waiting for a new shell; not kept when
    /// the app quits.
    @Published var shellSplits: [String: ShellSplit] = [:]
    /// The part of a split Shells tab the keyboard is in.
    @Published var shellSplitFocus: [String: ShellPart] = [:]
    /// The number of the last shell launched for a part of a Shells tab
    /// (`CreateRequest.requestID`, #189): the host gives it back with the
    /// session it made, or with its refusal.
    var lastShellPartLaunch = 0
    /// A shell of a Shells tab's row being dragged to a part of it.
    @Published var draggedShell: String?

    /// The item each of the user's groups of the strip shows, by the
    /// group's id (#127): a shell. What an agent's tab
    /// shows is its area's (`agentAreas`).
    /// Told by `front` only, as what is in front is (#178).
    var groupShown: [String: String] = [:] { willSet { if newValue != groupShown { front.objectWillChange.send() } } }
    /// Where each pane, and each part of an agent's area, is in the window,
    /// in its coordinates from the top left: a click finds its place here.
    var paneFrames: [PanePlace: CGRect] = [:]
    /// The reader that wrote each frame (`PaneFrameReader`).
    private var paneFrameWriters: [PanePlace: UUID] = [:]

    /// A place's frame, from its reader; nil when the reader goes, unless
    /// another has written it since.
    func setPaneFrame(_ frame: CGRect?, for place: PanePlace, by writer: UUID) {
        if let frame {
            paneFrames[place] = frame
            paneFrameWriters[place] = writer
        } else if paneFrameWriters[place] == writer {
            paneFrames[place] = nil
            paneFrameWriters[place] = nil
        }
        // For a test, which cannot click: the places a click finds.
        if let path = ProcessInfo.processInfo.environment["AGENTTERM_PANE_PLACES"] {
            try? paneFrames.keys.map { "\($0)" }.sorted().joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
    /// The user's Shells tab whose closing, with all it holds, waits for the user's answer (#145).
    @Published var pendingGroupClose: String?
    /// The row picked in the list itself (#152): a folder, by its path, or a
    /// folder's Shells, by its id;
    /// until something else is picked. That row is marked, not the item
    /// the panes show in front.
    @Published var listPicked: String?
    /// How the host starts shells (Settings > Shell), its login shell and
    /// the shells it has. Nil until the host has said.
    @Published private(set) var shellSettings: ShellSettings?
    @Published private(set) var loginShell = ""
    @Published private(set) var availableShells: [String] = []

    func setShellSettings(_ settings: ShellSettings) {
        connection?.send(.setShellSettings(settings))
    }

    /// Whether the Mac is kept awake while sessions run. Nil until the host
    /// has said, which an older host never does.
    @Published private(set) var keepAwake: Bool?

    /// Whether the host starts when the user logs in. Nil from a host that
    /// cannot be started that way, or that has not said yet.
    @Published private(set) var startAtLogin: Bool?
    /// The pane of Settings: General each time Settings is opened.
    @Published var settingsTab = "general"

    /// The window's places, chosen in the bar at its left edge, as the
    /// iPhone's tabs are.
    enum Place: String { case sessions, settings }
    @Published private(set) var place = Place.sessions

    /// Goes to a place, with its list shown. The place already shown hides
    /// its list, or shows it again.
    func show(_ place: Place, toggling: Bool = true) {
        if place == self.place {
            if toggling { showSidebar.toggle() } else { showSidebar = true }
            return
        }
        if place != .sessions {
            // What is typed there is not the terminal's.
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        if place == .settings { settingsTab = "general" }
        self.place = place
        showSidebar = true
        hideNoticeOfTheSessionInFront()
    }

    /// An agent's name for the user, its id when it is not known here.
    func agentName(_ id: String) -> String { agents.first { $0.id == id }?.name ?? AgentDetector.known.first { $0.id == id }?.name ?? id }

    /// The agents that finished, or wait for the user (#22), floating over
    /// the middle of the window (#225): a stack of ten at most, each under
    /// the host's number for it, to take it away when it is handled. One of
    /// an agent that is done goes by itself after its time; one that waits
    /// stays until it is opened, answered or dismissed. Told by the host
    /// since #66, which makes each notice for every device.
    @Published private(set) var floatingNotices = FloatingNotices(stays: FloatingNotices.stays(in: ProcessInfo.processInfo.environment)) {
        didSet { if floatingNotices.nextGoes != oldValue.nextGoes { waitForTheNextNoticeToGo() } }
    }

    /// Changes the stack, and tells the window only when it is another: the
    /// sessions are told often, and most of the time nothing goes.
    private func changeNotices(_ change: (inout FloatingNotices) -> Void) {
        var next = floatingNotices
        change(&next)
        if next != floatingNotices { floatingNotices = next }
    }

    /// Wakes when the next notice is due to go by itself.
    private var noticesTimer: Timer?

    private func waitForTheNextNoticeToGo() {
        noticesTimer?.invalidate()
        noticesTimer = nil
        guard let next = floatingNotices.nextGoes else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.letNoticesGo() }
        }
        // While a menu is open or the window is resized too.
        RunLoop.main.add(timer, forMode: .common)
        noticesTimer = timer
    }

    /// Those whose time has come go from the stack; no device is told
    /// anything.
    private func letNoticesGo() {
        noticesTimer = nil
        changeNotices { $0.expire(at: Date()) }
        // One that is due a moment later than the timer fired.
        if noticesTimer == nil { waitForTheNextNoticeToGo() }
    }

    /// The pointer came over a floating notice, or left it.
    func hover(notice id: UInt64, _ over: Bool) { changeNotices { $0.hover(id, over, at: Date()) } }

    /// What the host told and is not handled yet, by its number: a macOS
    /// notification of one is posted when the host says its time has come.
    private var noticesTold: [UInt64: Notice] = [:]
    let macNotifications = MacNotifications()

    /// What the host told: floating over the window. A macOS notification
    /// once the host says its time has come (`alerted`). The session in
    /// front is no exception (the owner's decision, 2026-11-20): it is seen
    /// when the user does something, not by being in front.
    private func told(_ notice: Notice) {
        guard notice.handled == nil, notice.alerts else { return }
        noticesTold[notice.id] = notice
        guard let agent = notice.agentNotice else { return }
        changeNotices { $0.show(agent, id: notice.id, at: Date()) }
        announce(agent)
    }

    /// Read out by VoiceOver when it appears: a notice that floats is not
    /// where its cursor is.
    private func announce(_ notice: AgentNotice) {
        guard NSWorkspace.shared.isVoiceOverEnabled, let window = NSApp.mainWindow else { return }
        NSAccessibility.post(
            element: window, notification: .announcementRequested,
            userInfo: [.announcement: "\(notice.name) \(notice.why)", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// Time to show it as a macOS notification, in front or not, as on the
    /// iPhone at the same moment.
    private func alerted(_ id: UInt64, _ notice: Notice?) {
        guard notifyOnMac, let notice = notice ?? noticesTold[id] else { return }
        macNotifications.post(notice, host: remote?.name ?? "this Mac")
    }

    /// Handled, here or on another device: gone from every place it shows.
    private func noticeHandled(_ id: UInt64) {
        noticesTold[id] = nil
        changeNotices { $0.remove(ids: [id]) }
        macNotifications.remove([id])
    }

    /// A macOS notification, in front or not (#66): a switch in Settings,
    /// on by default.
    @Published var notifyOnMac: Bool = UserDefaults.standard.object(forKey: "notifyOnMac") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(notifyOnMac, forKey: "notifyOnMac")
            if notifyOnMac { macNotifications.askOnce() }
        }
    }

    /// A reply from a macOS notification, typed by the host only while the
    /// agent still asks what it answers.
    func answerNotice(session: SessionID, state: AgentState, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        connection?.send(.answer(session: session, to: state, text: text))
    }

    /// Dismissed from a macOS notification: handled on every device.
    func dismissNotice(_ id: UInt64) {
        connection?.send(.handleNotice(id: id, how: .dismissed))
    }

    /// Opens the session a notice is about.
    func open(_ notice: AgentNotice) {
        changeNotices { $0.remove(session: notice.session) }
        guard let session = sessions.first(where: { $0.id == notice.session }) else { return }
        // The session is in Sessions, wherever the window was.
        show(.sessions, toggling: false)
        select(session: session)
    }

    /// Dismissed on this Mac: handled on every device (#66).
    func dismissFloatingNotice(_ id: UInt64) {
        dismissNotice(id)
        changeNotices { $0.remove(ids: [id]) }
    }

    /// A notice hides by itself once its session is the one in front,
    /// however the user got there: its row, its tab, a shortcut (#60). In
    /// front means before the user's eyes: a session chosen in a window
    /// that is behind another app's counts once the app is used again. The
    /// host is told, so that the other devices hide theirs.
    private func hideNoticeOfTheSessionInFront() {
        guard place == .sessions, NSApp.isActive, let front = selectedSession else { return }
        changeNotices { $0.remove(session: front) }
        // Told again while the host still has it unseen: the same
        // words said twice are two turns.
        guard let info = sessions.first(where: { $0.id == front }), let state = info.state, !state.isWorking,
            info.unseen == true || noticeSeenTold?.session != front || noticeSeenTold?.state != state
        else { return }
        noticeSeenTold = (front, state)
        connection?.send(.noticeSeen(session: front, state: state))
    }

    /// The last notice the host was told is seen, so it is told once.
    private var noticeSeenTold: (session: SessionID, state: AgentState)?

    /// The host of this Mac learns from it whether someone is at the Mac:
    /// another Mac's host is not told, since this Mac is not that one.
    private func tellWhetherInFront() {
        guard !isRemote else { return }
        connection?.send(.appInFront(NSApp.isActive))
    }

    func setStartAtLogin(_ on: Bool) {
        startAtLogin = on
        connection?.send(.setStartAtLogin(on))
    }

    func setKeepAwake(_ on: Bool) {
        keepAwake = on
        connection?.send(.setKeepAwake(on))
    }

    /// The display too, only on power, and for how long. The host keeps
    /// them, so the iPhone shows the same.
    @Published private(set) var keepAwakeOptions = KeepAwakeOptions()

    func setKeepAwakeOptions(_ options: KeepAwakeOptions) {
        keepAwakeOptions = options
        connection?.send(.setKeepAwakeOptions(options))
    }

    // MARK: The agents' hooks (#129)

    /// What each agent has of AgentTerm's in its own configuration, as the
    /// host found it; nil until it has said.
    @Published private(set) var agentSetup: AgentSetupReport?
    /// The onboarding, shown over the window: at once while what may be
    /// sent to the developer is not answered, whose question is one of its
    /// steps (#48, the owner's decision, 2026-11-21), whatever else.
    @Published var showOnboarding = Telemetry.shared.shouldAskAboutCrashReports
    /// Whether the onboarding was looked at in this run of the app: it is
    /// shown at most once a run, when an installed agent is not set up.
    private var onboardingChecked = false
    /// The user asked not to be shown the onboarding again.
    static let onboardingHiddenKey = "onboarding.hidden"
    var onboardingHidden: Bool {
        get { UserDefaults.standard.bool(forKey: Self.onboardingHiddenKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.onboardingHiddenKey) }
    }

    /// Asks the host again what each agent has.
    func refreshAgentSetup() {
        connection?.send(.agentSetupStatus)
    }

    /// Adds AgentTerm's hooks to an agent's configuration,
    /// or every installed one's (nil), or takes them out: on this Mac's host
    /// only, which does it with the agents' own commands.
    /// On this Mac's host, or another Mac's, which runs the same (#155).
    func runAgentSetup(agent: String?, remove: Bool = false) {
        guard status == .connected else { return }
        connection?.send(.runAgentSetup(agent: agent, remove: remove))
    }

    /// The setup the host said: the onboarding is shown, once a run of the
    /// app, when an agent installed on this Mac misses something of
    /// AgentTerm's and the user did not ask not to be shown it.
    private func agentSetupSaid(_ report: AgentSetupReport) {
        agentSetup = report
        guard !onboardingChecked, !isRemote, report.busy.isEmpty else { return }
        onboardingChecked = true
        if report.needsSetup, !onboardingHidden, ProcessInfo.processInfo.environment["AGENTTERM_NO_ONBOARDING"] == nil { showOnboarding = true }
    }

    /// The protocol version the running host speaks. Zero until it has said.
    private(set) var hostVersion = 0

    /// True once the host has listed its sessions.
    var sessionsKnown = false
    /// The sessions whose earlier output is being sent, until all of it is here.
    @Published private(set) var replaying: Set<SessionID> = []

    /// True between the host's welcome and the connection closing.
    private var wasConnected = false
    /// True while the host is being stopped on purpose.
    private var stoppingHost = false

    /// The tab being dragged in the strip, from the moment it is picked up.
    var draggedTab: String?
    /// The folder being dragged in the list.
    var draggedFolder: String?

    /// A request to close many tabs that would end running sessions, and so
    /// waits to be confirmed.
    @Published var pendingCloseRequest: CloseRequest?

    /// Closing every tab but the one named. Nothing named closes them all.
    struct CloseRequest: Identifiable {
        /// The tab of the strip that stays, with all it holds (#127).
        var keepGroup: String?
        /// The pane whose strip it was asked from: only its tabs are closed
        /// (#69), what the user sees there. Nil for every tab of every pane.
        var pane: String?
        let id = UUID()
    }
    /// The folder list on the left.
    @Published var showSidebar = UserDefaults.standard.object(forKey: "showSidebar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showSidebar, forKey: "showSidebar") }
    }
    @Published var showPairing = false
    @Published private(set) var lastError: String?
    /// Shown in an alert, for problems that are not tied to the launch screen.
    @Published var notice: String?
    /// Point size of the terminal text, for every session.
    @Published private(set) var terminalFontSize: Double = {
        let saved = UserDefaults.standard.double(forKey: "terminalFontSize")
        return AppModel.fontSizes.contains(saved) ? saved : AppModel.defaultFontSize
    }()
    static let fontSizes: ClosedRange<Double> = 9...24
    static let defaultFontSize: Double = 13

    /// The room the terminal has in the window, measured by the view.
    var terminalArea: CGSize = .zero
    /// The strip of tabs' height, as last shown: it is not there before the
    /// first session, which has less room than the launch screen once it is.
    var tabStripHeight: CGFloat = 37

    /// The grid a new session should start with: what fits the terminal's
    /// place in the window, so its first output is drawn for the right width.
    private var startingSize: TermSize {
        TerminalMetrics.grid(for: terminalArea, fontSize: terminalFontSize)
            ?? currentController?.naturalSize
            ?? TermSize(cols: 100, rows: 30)
    }

    /// Devices that were paired with this Mac.
    @Published private(set) var devices: [DeviceInfo] = []
    /// The ways a device may reach this Mac, as its host last said.
    @Published private(set) var remoteWays: [RemoteWayState] = []
    /// The pairing code on show, while the pairing sheet is open.
    @Published private(set) var pairingCode: PairingCode?
    /// The device that used the code on show, to confirm it in the sheet.
    @Published private(set) var justPaired: DeviceInfo?
    /// The connection to the host of the Mac on screen.
    private(set) var connection: AgentTermConnection?
    private var controllers: [SessionID: TerminalController] = [:]
    private var port = agenttermDefaultPort
    private var connectAttempts = 0
    private var launchedDaemon = false
    private var selectNextAttached = false
    private let foldersKey = "folders"
    private var pendingFolderSelection: String?

    init() {
        if let value = ProcessInfo.processInfo.environment["AGENTTERM_PORT"].flatMap(UInt16.init) { port = value }
        // The Mac that was on screen last time is the one to come back to.
        if let last = UserDefaults.standard.string(forKey: Self.currentMacKey), let mac = remoteMacs.first(where: { $0.id == last }) {
            remote = mac
            // The tabs saved here are this Mac's.
            tabLayout = TabLayout()
            startOwnHost()
        }
        macNotifications.model = self
        connect()
        // The arrangement of the tabs follows the tabs that exist.
        $sessions
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncTabs() }
            .store(in: &observers)
        // A key or a click in the app: someone is at the Mac again, after a
        // device was used. A click in a terminal another device sized
        // takes it back for this Mac.
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            self?.used(by: event)
            return event
        }
        // The window is there and its first picture not drawn yet: it is drawn
        // with the session's lines, when they came while it was put together.
        NotificationCenter.default.publisher(for: NSApplication.didFinishLaunchingNotification)
            .sink { [weak self] _ in self?.connection?.deliverWaiting() }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.tellWhetherInFront()
                self?.hideNoticeOfTheSessionInFront()
            }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in self?.tellWhetherInFront() }
            .store(in: &observers)
    }

    // MARK: Derived state

    var installedAgents: [AgentInfo] { agents.filter(\.isInstalled) }

    var currentController: TerminalController? { selectedSession.flatMap { controllers[$0] } }

    /// A session's terminal, shown in whichever pane holds it (#69).
    func controller(for id: SessionID) -> TerminalController? { controllers[id] }

    /// What the host last said of whether someone is at the Mac: false once
    /// a device was used, until this app is.
    private var hostSaysMacInUse = true
    // periphery:ignore - kept for as long as the app watches its keys
    private var eventMonitor: Any?

    private func used(by event: NSEvent) {
        if !hostSaysMacInUse {
            // Said once: the host answers that the Mac is in use again.
            hostSaysMacInUse = true
            connection?.send(.used)
        }
        // A click in a pane puts the keyboard there (#69).
        if event.type == .leftMouseDown, let window = event.window, window.canBecomeMain, let content = window.contentView {
            var point = content.convert(event.locationInWindow, from: nil)
            if !content.isFlipped { point.y = content.bounds.height - point.y }
            paneClicked(at: point)
        }
        guard event.type == .leftMouseDown, let controller = currentController, foreignSizes[controller.session] != nil else { return }
        let terminal = controller.view
        guard event.window === terminal.window, terminal.bounds.contains(terminal.convert(event.locationInWindow, from: nil)) else { return }
        // Clicking in it is using it, as typing is.
        controller.claimSize()
    }

    /// A folder's sessions in the order of the tabs, so the list on the
    /// left and the strip of tabs agree, and arranging one arranges both.
    func sessions(in folder: Folder) -> [SessionInfo] { inTabOrder(sessions.filter { $0.cwd == folder.path }) }

    func inTabOrder(_ list: [SessionInfo]) -> [SessionInfo] {
        let place = Dictionary(tabLayout.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return list.enumerated().sorted { a, b in
            let pa = place[TabID.session(a.element)] ?? Int.max, pb = place[TabID.session(b.element)] ?? Int.max
            return pa != pb ? pa < pb : a.offset < b.offset
        }.map(\.element)
    }

    /// Sessions started somewhere that is not one of the listed folders.
    var looseSessions: [SessionInfo] {
        let known = Set(folders.map(\.path))
        return sessions.filter { !known.contains($0.cwd) }
    }

    /// Where a new session starts. Nil on another Mac with no folder picked:
    /// that Mac's host then starts it in its own home folder.
    var startingDirectory: String? { selectedFolder ?? (isRemote ? nil : HostEnvironment.homeDirectory) }
    var workingDirectory: String { startingDirectory ?? "the home folder" }

    // MARK: Connection

    /// Starts this Mac's host when the app opens on another Mac. Nothing
    /// else would: connecting to it is what starts it otherwise, and its
    /// phones and the other Macs reach this Mac through it all the same.
    private func startOwnHost() {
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
    private func launchHost(_ executable: String) {
        launchFailure = nil
        launchedHostAnswered = false
        launchedHost = nil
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
                    if let lastExit { self.lastHostExit = DaemonLauncher.describe(exitStatus: lastExit, log: item?.log) }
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
        launchedHost = pid
        DaemonLauncher.watch(pid) { [weak self] status in
            MainActor.assumeIsolated {
                guard let self, self.launchedHost == pid else { return }
                let how = DaemonLauncher.describe(exitStatus: status)
                self.lastHostExit = how
                // One that ended before it ever answered could not be
                // started: that is said at once, with its reason.
                if !self.launchedHostAnswered { self.launchFailure = how }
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
                    guard let self, self.launchCount == count, !self.launchedHostAnswered else { return }
                    // Gone, and long enough after the start that launchd has
                    // run it: it ended. Status 0 too: a host that keeps
                    // dying does not run, and exits cleanly so launchd leaves it.
                    if let executable, state?.pid == nil {
                        self.launchHost(executable)
                        return
                    }
                    if let state, state.pid == nil, state.lastExitStatus != 0 || look >= 3 {
                        let how = DaemonLauncher.describe(exitStatus: state.lastExitStatus, log: item.log)
                        self.lastHostExit = how
                        self.launchFailure = how
                        DispatchQueue.global(qos: .utility).async { item.unload() }
                        return
                    }
                    self.watchLaunchd(item, count: count, look: look + 1, startIfGone: executable)
                }
            }
        }
    }

    private func connect() {
        let connection: AgentTermConnection
        if let remote {
            connection = AgentTermConnection(host: remote.host, port: remote.port, credential: .token(remote.token), clientName: Self.ownName, kind: .mac, security: .init(way: remote.way))
        } else {
            guard let token = try? HostEnvironment.loadOrCreateToken() else {
                status = .failed("Could not read the pairing token.")
                return
            }
            connection = AgentTermConnection(host: "127.0.0.1", port: port, token: token, clientName: "Mac", kind: .mac)
        }
        self.connection = connection
        connection.onState = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connection === connection else { return }
                self.connectionChanged(state)
            }
        }
        // Only from the connection in use: one that was left for another
        // Mac may still have something on its way.
        connection.onMessage = { [weak self, weak connection] message in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connection === connection else { return }
                self.handle(message)
            }
        }
        connection.onOutput = { [weak self, weak connection] session, data in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connection === connection else { return }
                self.controllers[session]?.feed(data)
            }
        }
        connection.connect()
    }

    // MARK: Handoff

    /// The session in front, for the iPhone to go on with.
    var handoff: SessionHandoff? {
        guard place == .sessions, let session = sessions.first(where: { $0.id == selectedSession }) else { return nil }
        return SessionHandoff(mac: remote?.name ?? Self.ownName, session: session)
    }

    /// One the iPhone had in front, until its Mac has said its sessions.
    private var pendingHandoff: SessionHandoff?

    /// Goes on with the session the iPhone had in front.
    func open(_ handoff: SessionHandoff) {
        pendingHandoff = handoff
        if handoff.mac != (remote?.name ?? Self.ownName) {
            if handoff.mac == Self.ownName {
                switchTo(nil)
            } else if let mac = remoteMacs.first(where: { $0.name == handoff.mac }) {
                switchTo(mac)
            }
        }
        if sessionsKnown { openPendingHandoff() }
    }

    private func openPendingHandoff() {
        guard let handoff = pendingHandoff else { return }
        pendingHandoff = nil
        guard let session = handoff.session(in: sessions) else {
            notice = PushWords.sessionEnded
            return
        }
        if place != .sessions { show(.sessions) }
        select(session: session)
    }

    // MARK: Other Macs

    /// The Macs this one is paired with, to be used from here.
    @Published private(set) var remoteMacs: [RemoteMac] = RemoteMacStore.load()
    /// The Mac whose sessions and folders are on screen. Nil: this one.
    @Published private(set) var remote: RemoteMac?
    var isRemote: Bool { remote != nil }
    /// The name of the Mac on screen, for where "this Mac" would be wrong.
    var macName: String { remote?.name ?? "this Mac" }
    /// The sheet that pairs with another Mac, while it is open.
    @Published var showPairMac = false
    @Published private(set) var isPairingMac = false
    @Published var pairMacError: String?
    private var pairingConnection: AgentTermConnection?
    private static let currentMacKey = "currentMac"
    /// Asked of the system once: it takes a while, and is asked for with
    /// every change of the window (`handoff`).
    private static let ownName = Host.current().localizedName ?? "Mac"

    /// Shows another Mac, or this one again (nil). What was on screen
    /// belongs to the Mac that is left and goes with it.
    func switchTo(_ mac: RemoteMac?) {
        guard mac != remote else { return }
        let old = connection
        connection = nil
        old?.close()
        // The left Mac's notifications can no longer be answered from here (#301).
        macNotifications.removeAll(of: remote?.id ?? MacNotifications.thisMac)
        remote = mac
        UserDefaults.standard.set(mac?.id, forKey: Self.currentMacKey)
        forgetHostState()
        // Each Mac's tabs are its own: this Mac's are the ones saved here,
        // another Mac's come from its host. Not sent on, and not saved
        // over this Mac's.
        applyingHostLayout = true
        tabLayout = mac == nil ? Self.savedTabLayout() : TabLayout()
        applyingHostLayout = false
        // Each Mac's panes are kept here, apart (#69).
        workspaces = Self.savedWorkspaces(for: mac?.id)
        agentAreas = Self.savedAgentAreas(for: mac?.id)
        agentAreaFocus = [:]
        agentAreaAlone = [:]
        shownProject = ""
        folders = []
        selectedFolder = nil
        agents = []
        agentsLoaded = false
        accountUsage = [:]
        devices = []
        remoteWays = []
        otherHost = nil
        otherHostPID = nil
        lastError = nil
        browseListing = nil
        connectAttempts = 0
        launchedDaemon = false
        status = .connecting
        connect()
    }

    /// Pairs with another Mac from the link its pairing window shows, and
    /// goes to it. The link holds a code that is traded for a token of
    /// this Mac's own.
    func pairMac(link: String) {
        guard !isPairingMac else { return }
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)), let info = PairingInfo(url: url) else {
            pairMacError = "That is not a pairing link. On the other Mac, open Pair Device and copy the link under the code."
            return
        }
        pairMacError = nil
        isPairingMac = true
        let connection = AgentTermConnection(host: info.host, port: info.port, credential: .pairingCode(info.code), clientName: Self.ownName, kind: .mac, security: .init(way: info.way))
        pairingConnection = connection
        connection.onMessage = { [weak self, weak connection] message in
            MainActor.assumeIsolated {
                guard let self, let connection, self.pairingConnection === connection else { return }
                switch message {
                case .paired(_, let token):
                    self.pairingConnection = nil
                    connection.close()
                    self.isPairingMac = false
                    let mac = RemoteMac(id: UUID().uuidString, name: info.name, host: info.host, port: info.port, token: token, way: info.way)
                    // Pairing again with a Mac replaces what was kept for it.
                    self.remoteMacs.removeAll { $0.host == mac.host && $0.port == mac.port }
                    self.remoteMacs.append(mac)
                    RemoteMacStore.save(self.remoteMacs)
                    self.showPairMac = false
                    self.switchTo(mac)
                case .error(let text, _):
                    self.pairMacError =
                        text == "invalid pairing code" ? "That link has expired or was already used. Show a new one on the other Mac and try again." : text
                default:
                    break
                }
            }
        }
        connection.onState = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, self.pairingConnection === connection, case .closed = state else { return }
                self.pairingConnection = nil
                self.isPairingMac = false
                if self.pairMacError == nil {
                    self.pairMacError = "Could not reach \(info.name). \(info.way.advice(device: "this Mac", mac: info.name))"
                }
            }
        }
        connection.connect()
    }

    func cancelPairingMac() {
        let connection = pairingConnection
        pairingConnection = nil
        connection?.close()
        isPairingMac = false
        pairMacError = nil
    }

    /// Forgets a paired Mac: its token is thrown away, and pairing again
    /// is the only way back to it.
    func forget(_ mac: RemoteMac) {
        remoteMacs.removeAll { $0.id == mac.id }
        RemoteMacStore.save(remoteMacs)
        if remote?.id == mac.id { switchTo(nil) }
    }

    /// What is known about the host that was connected, which the next
    /// one says again for itself.
    private func forgetHostState() {
        controllers.removeAll()
        replaying = []
        sessionsKnown = false
        keepAwake = nil
        startAtLogin = nil
        // The next host says its own; until then none of this one's shows.
        keepAwakeOptions = KeepAwakeOptions()
        hostVersion = 0
        hostMatch = .same
        otherBuildOfHost = nil
        failures = []
        noticesTold = [:]
        changeNotices { $0.keep { _ in false } }
        tabLayoutKnown = false
        sessions = []
        stopShellPartWaits()
        foreignSizes = [:]
        attachedInFull = []
        selectedSession = nil
    }

    private func connectionChanged(_ state: AgentTermConnection.State) {
        switch state {
        case .connecting:
            break
        case .connected:
            connectAttempts = 0
            status = .connected
            connection?.send(.agents(refresh: false))
            // Which program the host is can only be looked at on this Mac.
            if !isRemote { checkWhoseHost() }
        case .closed(let reason):
            // The host went away under a working connection, and not because
            // anyone asked it to stop: a host that stops as asked removes
            // its marker first, one that was killed or crashed cannot.
            // Another Mac going out of reach is not that.
            if wasConnected, !stoppingHost, !isRemote, HostMarker.exists(in: HostEnvironment.supportDirectory, port: port) {
                Telemetry.shared.recordProblem(.hostExitedUnexpectedly)
                let now = Date()
                hostDeaths = hostDeaths.filter { now.timeIntervalSince($0) < Self.deathWindow } + [now]
            }
            wasConnected = false
            stoppingHost = false
            connection = nil
            forgetHostState()
            retryConnection(reason: reason)
        }
    }

    /// The daemon may simply not be running yet: start it, then keep trying
    /// for a few seconds before giving up.
    private func retryConnection(reason: String?) {
        if let remote {
            // Another Mac's host is not this app's to start. A few tries,
            // since most drops are over at once, then it is said.
            connectAttempts += 1
            guard connectAttempts <= 5 else {
                status = .failed(
                    "\(remote.name) cannot be reached\(reason.map { ": \($0)" } ?? ".") \((remote.way ?? .tailscale).advice(device: "this Mac", mac: remote.name)) AgentTerm has to be open there.")
                return
            }
            status = .connecting
            DispatchQueue.main.asyncAfter(deadline: .now() + (connectAttempts == 1 ? 0.5 : 2)) { [weak self] in
                guard let self, self.connection == nil, self.remote == remote else { return }
                self.connect()
            }
            return
        }
        // Broken means three times in sixty seconds: then it is not started
        // again by itself, and the user is told why, with Try Again.
        if hostDeaths.count >= Self.deathsThatBreak {
            recentDeaths = hostDeaths.count
            hostBroken = true
            status = .failed(brokenReason)
            // Nor by launchd, which would start it again ten seconds later.
            if let item = DaemonLauncher.bundledExecutable.flatMap(loginItem) {
                DispatchQueue.global(qos: .utility).async { if item.jobState()?.pid == nil { item.unload() } }
            }
            return
        }
        if !launchedDaemon, let executable = DaemonLauncher.bundledExecutable {
            launchedDaemon = true
            launchHost(executable)
        }
        if let launchFailure {
            // It ended before it ever answered: waiting longer will not help.
            status = .failed("The AgentTerm host could not be started: \(launchFailure).")
            return
        }
        connectAttempts += 1
        guard connectAttempts <= 20 else {
            status = .failed(
                DaemonLauncher.bundledExecutable == nil
                    ? "This copy of AgentTerm has no host program (agenttermd) next to it to start."
                    : "The AgentTerm host does not answer on port \(port)\(reason.map { ": \($0)" } ?? ".")")
            return
        }
        status = .connecting
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.connection == nil else { return }
            self.connect()
        }
    }

    func reconnect() {
        connectAttempts = 0
        launchedDaemon = false
        // The user asked: whatever happened before starts over, also for
        // the host, which counts the deaths it is told of too.
        hostDeaths = []
        if !isRemote { HostMarker.forgetDeaths(in: HostEnvironment.supportDirectory, port: port) }
        hostBroken = false
        launchFailure = nil
        status = .connecting
        connect()
    }

    private func handle(_ message: ServerMessage) {
        switch message {
        case .welcome(let version, _, let release, let revision):
            hostVersion = version
            tellWhetherInFront()
            refreshAgentSetup()
            hostMatch = ProtocolMatch(host: version)
            otherBuildOfHost = hostMatch == .same ? Self.otherBuild(release: release, revision: revision) : nil
            if hostMatch != .same { Telemetry.shared.record(.versionMismatch(hostIsOlder: hostMatch == .hostOlder)) }
            // Said of the host that was there before, an older one: over
            // once a host of this release answers (#214, principle 3).
            if hostMatch == .same, notice == HostErrorWords.olderHost { notice = nil }
            wasConnected = true
            hostBroken = false
            // The host the app started, itself or through launchd, is the
            // one that answers.
            launchedHostAnswered = true
            // A host that is lost later is started again: until 0.6.0 this
            // stayed set, and only the first host that was lost ever was.
            launchedDaemon = false
        case .sessions(let list):
            sessionsKnown = true
            sessions = list
            changeNotices { $0.keep { shown in list.contains { $0.id == shown.session && $0.state == shown.state } } }
            // Pick up sessions that were already running before this window opened.
            let first = selectedSession ?? list.first?.id
            for info in list where controllers[info.id] == nil {
                // Its last lines only, until it is looked at (PERF-15). The
                // one that is put on show has all of them at once.
                if info.id == first { attachedInFull.insert(info.id) }
                connection?.send(.attach(session: info.id, size: info.size, history: info.id == first ? nil : TerminalController.linesOutOfSight))
            }
            openPendingHandoff()
        case .agents(let list):
            agents = list
            agentsLoaded = true
        case .startAtLogin(let on):
            startAtLogin = on
        case .noticeSeen:
            // Seen on another device: its notice is handled, which the host
            // says on its own (`noticeHandled`).
            break
        case .macInUse(let inUse):
            hostSaysMacInUse = inUse
        case .pushState:
            // For the iPhone (#66): a Mac is not told through Apple.
            break
        case .notice(let notice):
            told(notice)
        case .noticeAlert(let id, let notice):
            alerted(id, notice)
        case .noticeHandled(let id, _):
            noticeHandled(id)
        case .shellSettings(let settings, let login, let shells):
            shellSettings = settings
            loginShell = login
            availableShells = shells
        case .keepAwake(let on):
            keepAwake = on
        case .keepAwakeOptions(let options):
            keepAwakeOptions = options
        case .agentSetup(let report):
            agentSetupSaid(report)
        case .tabLayout(let layout):
            let first = !tabLayoutKnown
            tabLayoutKnown = true
            if first, layout.order.isEmpty, !tabLayout.order.isEmpty {
                // A host that has none yet takes the one saved here.
                connection?.send(.setTabLayout(tabLayout))
            } else {
                applyingHostLayout = true
                tabLayout = layout
                applyingHostLayout = false
            }
            if first { showFirstSession() }
            // Outside the guard: what this window adds or drops is sent on.
            syncTabs()
        case .folders(let list):
            folders = list.map(Folder.init)
            if selectedFolder == nil || !list.contains(selectedFolder ?? "") { selectedFolder = list.first }
            migrateLocalFolders(known: list)
        case .attached(let info, let request):
            if controllers[info.id] == nil { controllers[info.id] = makeController(for: info.id) }
            // What follows is the session's earlier output, until `replayed`.
            controllers[info.id]?.beginReplay(size: info.size)
            replaying.insert(info.id)
            if !sessions.contains(where: { $0.id == info.id }) { sessions.append(info) }
            // The shell launched for a part of a Shells tab, known by its
            // request, before it is put in front below (#189).
            if let request { shellPartLaunched(request: request, session: info) }
            if selectNextAttached || selectedSession == nil {
                // Started from the header or a menu: the session is looked at
                // in Sessions, wherever the window was.
                if selectNextAttached { show(.sessions, toggling: false) }
                selectNextAttached = false
                selectedSession = info.id
            }
        case .replayed(let id):
            replaying.remove(id)
            controllers[id]?.endReplay()
        case .resized(let id, let size, let driver, let by):
            if let index = sessions.firstIndex(where: { $0.id == id }) { sessions[index].size = size }
            guard let controller = controllers[id] else { return }
            controller.hostResized(to: size, driver: driver)
            foreignSizes[id] = controller.foreignSize
            sizeDrivers[id] = driver ? nil : by
        case .exited(let id, _):
            controllers[id] = nil
            foreignSizes[id] = nil
            sessions.removeAll { $0.id == id }
            if selectedSession == id {
                // What its pane shows next, the tab before it, comes to the
                // front: not a session of another pane or project (#69).
                syncTabs()
                adoptFocusedFront()
            }
        case .error(let text, let request):
            // A launch refused brings nothing in front: the next session
            // someone else starts (a device)
            // is not taken for it, and takes neither the front nor the
            // keyboard (#299).
            selectNextAttached = false
            // The part waiting for the launch this refuses waits no more, and
            // what failed is said below; the other parts still wait (#189).
            if let request { stopShellPartWait(request: request) }
            if isRemote, text == "invalid token", let mac = remote {
                // The other Mac took this one off its paired devices.
                forget(mac)
                notice = "\(mac.name) removed this Mac from its paired devices. Pair with it again to use it from here."
                return
            }
            lastError = text
            // A host of an earlier release that could not read something:
            // the banner already says it is one, with Restart Host, and
            // stays for as long as that is so (#214). Not said twice.
            if text == "malformed message", hostMatch == .hostOlder { return }
            // Always said, where the user is looking (#66): never only kept.
            notice = HostErrorWords.words(for: text)
        case .pairingCode(let code, let expiresAt):
            pairingCode = PairingCode(code: code, expiresAt: expiresAt)
        case .remoteWays(let ways):
            remoteWays = ways
        case .devices(let list):
            // A device that appears while a code is on show used that code.
            if pairingCode != nil, let new = list.first(where: { device in !devices.contains { $0.id == device.id } }) {
                justPaired = new
                pairingCode = nil
            }
            devices = list
        case .accountUsage(let list):
            accountUsage = Dictionary(list.map { ($0.agent, $0) }, uniquingKeysWith: { $1 })
        case .directory(let listing):
            browseListing = listing
        case .failures(let list):
            failures = list
        case .paired, .replaying:
            break
        }
    }

    /// Puts the session that was asked for in full on show before its lines
    /// come, so that the window is built once, with its terminal in it. Not
    /// before the folders and the tabs are known: they say which project it
    /// is in.
    private func showFirstSession() {
        guard selectedSession == nil, !folders.isEmpty, let info = sessions.first(where: { attachedInFull.contains($0.id) }) else { return }
        if controllers[info.id] == nil { controllers[info.id] = makeController(for: info.id) }
        selectedSession = info.id
    }

    /// Keys typed in a terminal go only into a connection that is up: one
    /// still connecting would keep them and send them later, out of turn.
    /// They are dropped, and that is said once until it is up again (#280).
    private func type(_ data: Data, to id: SessionID) {
        guard status == .connected, let connection else {
            if !saidKeysDropped {
                saidKeysDropped = true
                notice = ComposeWords.keysNotSent(remote?.name ?? "The host")
            }
            return
        }
        saidKeysDropped = false
        connection.sendInput(data, to: id)
    }
    private var saidKeysDropped = false

    private func makeController(for id: SessionID) -> TerminalController {
        let controller = TerminalController(session: id, fontSize: terminalFontSize)
        controller.setLooks(cursor: terminalCursor, blinks: cursorBlinks, scrollback: scrollbackLines)
        controller.onInput = { [weak self] data in self?.type(data, to: id) }
        controller.onResize = { [weak self] size in self?.connection?.send(.resize(session: id, size: size)) }
        controller.onClaim = { [weak self] size in self?.connection?.send(.takeControl(session: id, size: size)) }
        if attachedInFull.remove(id) == nil { controller.keepFewLines() }
        controller.onShown = { [weak self, weak controller] in
            guard let self, let controller else { return }
            // While its last lines are still coming, once they are here.
            if !controller.isReplaying { self.fill(controller) }
            self.thinOutLater()
        }
        controller.onReplayed = { [weak self, weak controller] in
            guard let self, let controller, controller.view.window != nil else { return }
            self.fill(controller)
        }
        // Files dropped or pasted on it, a picture's ⌘V sent as Control V
        // (#160); this Mac's sessions only.
        controller.view.takesFiles = !isRemote
        controller.view.refused = { [weak self] why in self?.notice = why }
        return controller
    }

    // MARK: Terminals out of sight (PERF-15)

    /// A terminal that is looked at has all of its session's lines: those it
    /// does not have are asked of the host, over the screen it shows.
    private func fill(_ controller: TerminalController) {
        guard controller.keepAllLines(), let session = sessions.first(where: { $0.id == controller.session }) else { return }
        connection?.send(.attach(session: session.id, size: controller.sizeThatFits ?? session.size))
    }

    /// How long a terminal is out of sight before only its last lines are
    /// kept: going back and forth between a few does not ask for them again.
    private static let keptOutOfSight: TimeInterval = ProcessInfo.processInfo.environment["AGENTTERM_KEPT_OUT_OF_SIGHT"].flatMap(TimeInterval.init) ?? 300
    private var lastSeen: [SessionID: Date] = [:]
    /// Attached to with all of their lines, their terminals not made yet.
    private var attachedInFull: Set<SessionID> = []
    private var thinOutPending = false

    /// Looks once, a while from now, and again only while a terminal out of
    /// sight still has all of its lines: nothing runs otherwise.
    private func thinOutLater() {
        guard !thinOutPending else { return }
        thinOutPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.keptOutOfSight / 2) { [weak self] in
            guard let self else { return }
            self.thinOutPending = false
            self.thinOut()
        }
    }

    private func thinOut() {
        let now = Date()
        var waiting = false
        for (id, controller) in controllers where !controller.keepsFewLines {
            guard controller.view.window == nil else {
                lastSeen[id] = nil
                continue
            }
            // One left scrolled up is left where it was being read; and one
            // that may have lines the host no longer keeps has them still.
            if controller.isScrolledUp || replaying.contains(id) || (controller.linesAbove ?? 0) > HostServer.Configuration.screenLinesKept { continue }
            let since = lastSeen[id] ?? now
            lastSeen[id] = since
            if now.timeIntervalSince(since) >= Self.keptOutOfSight / 2 {
                controller.keepFewLines()
                lastSeen[id] = nil
            } else {
                waiting = true
            }
        }
        if waiting { thinOutLater() }
    }

    // MARK: Actions

    /// Whether a session can be started now. While the app is not
    /// connected to the host it cannot: the user is told at once why, and
    /// nothing waits for a session that will not come (#202, principle 3).
    /// Every way of starting one asks this first: File > New Shell and New
    /// <agent>, the menu bar's, a Shells tab's part.
    func canStartSessions() -> Bool {
        guard status == .connected else {
            notice = StateWords.notStarted(macName)
            return false
        }
        return true
    }

    /// Starts an agent, or a plain shell when `agent` is nil, in the selected
    /// folder. `request`, for a shell launched for a part of a Shells tab,
    /// comes back with the session or the host's refusal (#189).
    func launch(_ agent: AgentInfo?, request: Int? = nil) {
        guard canStartSessions() else { return }
        lastError = nil
        selectNextAttached = true
        let size = startingSize
        Telemetry.shared.record(.sessionStart(agent: .init(id: agent?.id)))
        connection?.send(.create(CreateRequest(command: agent?.id, cwd: startingDirectory, title: agent?.name, size: size, requestID: request)))
    }

    /// Starts a shell for an agent (#127), from its group's row: in its
    /// folder, under it.
    func newShell(besideAgent agentTab: String) {
        guard canStartSessions(), let agent = session(forTab: agentTab), agent.agent != nil else { return }
        lastError = nil
        selectNextAttached = true
        Telemetry.shared.record(.sessionStart(agent: .init(id: nil)))
        connection?.send(.create(CreateRequest(cwd: agent.cwd, size: startingSize, openedBy: agent.id)))
    }

    // MARK: An agent that is not installed (#50)

    /// How to install the agent whose button in the header was pressed,
    /// while it is not installed: shown in a sheet.
    @Published var installGuide: AgentInstallGuide?
    /// The agents were looked for again from the guide: what was found is said there.
    @Published private(set) var lookedForAgentsAgain = false

    func showInstallGuide(for agent: AgentInfo) {
        lookedForAgentsAgain = false
        installGuide = AgentInstallGuide.forAgent(agent.id, name: agent.name)
    }

    /// A shell in the home folder with the install command typed in and not
    /// run: the user reads it there and presses Return, or does not. The
    /// app runs nothing it fetched by itself (CLAUDE.md, principle 2).
    func installInNewShell(_ guide: AgentInstallGuide) {
        guard canStartSessions() else { return }
        lastError = nil
        selectNextAttached = true
        installGuide = nil
        connection?.send(.create(CreateRequest(command: nil, cwd: isRemote ? nil : HostEnvironment.homeDirectory, title: guide.title, size: startingSize, typed: guide.command)))
    }

    /// Has the host look for the agents again, once one may have been installed.
    func lookForAgentsAgain() {
        lookedForAgentsAgain = true
        refreshAgents()
    }

    /// Makes the terminal text larger or smaller, or default when `delta` is nil.
    func changeFontSize(by delta: Double?) {
        let wanted = delta.map { terminalFontSize + $0 } ?? Self.defaultFontSize
        let size = min(max(wanted, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
        guard size != terminalFontSize else { return }
        terminalFontSize = size
        UserDefaults.standard.set(size, forKey: "terminalFontSize")
        controllers.values.forEach { $0.setFontSize(size) }
    }

    // MARK: How the terminals look (Settings > Shell, this Mac's)

    /// The font picked, by its PostScript name; nil for the system's
    /// monospaced font.
    @Published private(set) var terminalFontName: String? = {
        let name = UserDefaults.standard.string(forKey: "terminalFontName")
        TerminalStyle.fontName = name
        return name
    }()
    @Published private(set) var terminalCursor = UserDefaults.standard.string(forKey: "terminalCursor").flatMap(TerminalCursor.init) ?? .block
    @Published private(set) var cursorBlinks = UserDefaults.standard.object(forKey: "cursorBlinks") as? Bool ?? true
    /// How far back a terminal scrolls, in lines.
    @Published private(set) var scrollbackLines = UserDefaults.standard.object(forKey: "scrollbackLines") as? Int ?? TerminalController.scrollbackLines
    static let scrollbackChoices = [5_000, 10_000, 20_000, 50_000, 100_000]

    /// The monospaced fonts of the Mac, by PostScript name and the name
    /// shown, those of their families' regular weight.
    static var monospacedFonts: [(name: String, shown: String)] {
        let manager = NSFontManager.shared
        return manager.availableFontFamilies.compactMap { family in
            guard let members = manager.availableMembers(ofFontFamily: family),
                let regular = members.first(where: { ($0[1] as? String) == "Regular" }) ?? members.first,
                let name = regular[0] as? String, let font = NSFont(name: name, size: 13), font.isFixedPitch
            else { return nil }
            return (name, family)
        }
    }

    func setTerminalFont(_ name: String?) {
        terminalFontName = name
        UserDefaults.standard.set(name, forKey: "terminalFontName")
        TerminalStyle.fontName = name
        // The cells change size: each terminal gets the font again, and so
        // the grid that fits.
        controllers.values.forEach { $0.setFontSize(terminalFontSize) }
    }

    func setTerminalLooks(cursor: TerminalCursor? = nil, blinks: Bool? = nil, scrollback: Int? = nil) {
        if let cursor { terminalCursor = cursor }
        if let blinks { cursorBlinks = blinks }
        if let scrollback { scrollbackLines = scrollback }
        UserDefaults.standard.set(terminalCursor.rawValue, forKey: "terminalCursor")
        UserDefaults.standard.set(cursorBlinks, forKey: "cursorBlinks")
        UserDefaults.standard.set(scrollbackLines, forKey: "scrollbackLines")
        controllers.values.forEach { $0.setLooks(cursor: terminalCursor, blinks: cursorBlinks, scrollback: scrollbackLines) }
    }

    func close(_ session: SessionID) {
        connection?.send(.kill(session: session))
    }

    /// A session the user asked to end, until that is confirmed. Only one
    /// at work is asked about (`SessionInfo.isBusy`): ending it stops an
    /// agent in the middle of its turn, or a command; a shell at its prompt
    /// or a done agent ends at once.
    @Published var pendingEnd: SessionInfo?

    func requestEnd(_ session: SessionID) {
        guard let info = sessions.first(where: { $0.id == session }) else { return }
        if info.isBusy { pendingEnd = info } else { close(session) }
    }

    func refreshAgents() {
        agentsLoaded = false
        connection?.send(.agents(refresh: true))
    }

    func select(session: SessionInfo) {
        listPicked = nil
        // Already the one in front, as the rest of the app sees it, while
        // its pane is not: it comes to the front there all the same (#69).
        if selectedSession == session.id { frontChanged() }
        selectedSession = session.id
        if folders.contains(where: { $0.path == session.cwd }) { selectedFolder = session.cwd }
    }

    func addFolder() {
        if isRemote {
            browseListing = nil
            showBrowseFolders = true
            browse(nil)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose project folders to work in"
        guard panel.runModal() == .OK else { return }
        // The host owns the list, so other devices see the same folders.
        for url in panel.urls { connection?.send(.addFolder(path: url.path)) }
        if let first = panel.urls.first { pendingFolderSelection = first.standardizedFileURL.path }
    }

    func remove(_ folder: Folder) {
        connection?.send(.removeFolder(path: folder.path))
    }

    /// Adds folders dropped on the list, from the Finder for one.
    func addFolders(_ urls: [URL]) {
        // What is dropped is on this Mac's disk, not on the one on screen.
        guard !isRemote else { return }
        let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        for url in folders { connection?.send(.addFolder(path: url.path)) }
        if let first = folders.first { pendingFolderSelection = first.standardizedFileURL.path }
    }

    /// Puts a folder just before another in the list, or last. The host
    /// owns the list, so the phones show the same order.
    func moveFolder(_ path: String, before target: String?) {
        guard path != target else { return }
        connection?.send(.moveFolder(path: path, before: target))
    }

    /// Moves a folder one place up (-1) or down (+1).
    func moveFolder(_ folder: Folder, by offset: Int) {
        guard let index = folders.firstIndex(of: folder), folders.indices.contains(index + offset) else { return }
        // Down: before the one after the next, or last.
        let target = offset < 0 ? folders[index - 1].path : (folders.indices.contains(index + 2) ? folders[index + 2].path : nil)
        moveFolder(folder.path, before: target)
    }

    /// Earlier builds kept the folder list in this app's preferences. Hand
    /// those folders to the host once.
    private func migrateLocalFolders(known: [String]) {
        if let pending = pendingFolderSelection, known.contains(pending) {
            pendingFolderSelection = nil
            selectedFolder = pending
        }
        guard let saved = UserDefaults.standard.stringArray(forKey: foldersKey) else { return }
        UserDefaults.standard.removeObject(forKey: foldersKey)
        for path in saved where !known.contains(path) { connection?.send(.addFolder(path: path)) }
    }

    // MARK: Tabs

    /// How many tabs the strip shows.
    var tabCount: Int { visibleTabs.count }

    /// Shows the tab in the given place of the strip, counted from 1.
    func selectTab(number: Int) {
        let tabs = visibleTabs
        if tabs.indices.contains(number - 1) { selectStripTab(tabs[number - 1]) }
    }

    /// Shows the tab `offset` places after the one in front, wrapping.
    func selectTab(offset: Int) {
        let tabs = visibleTabs
        guard !tabs.isEmpty else { return }
        let current = frontStripTab.flatMap { tabs.firstIndex(of: $0) } ?? (offset > 0 ? -1 : 0)
        selectStripTab(tabs[(current + offset + tabs.count) % tabs.count])
    }

    /// Whether a request closes a tab of the strip: one it does not keep,
    /// not pinned, in its pane.
    private func closes(_ group: String, by request: CloseRequest) -> Bool {
        let inPane = request.pane.flatMap { paneLayout.pane($0) }.map { Set($0.tabs) }
        return group != request.keepGroup && !tabLayout.isPinned(group) && (inPane?.contains(group) ?? true)
    }

    /// The sessions a request would end: what the tabs it closes hold, an
    /// agent with its shells.
    func sessionsEnded(by request: CloseRequest) -> [SessionInfo] {
        sessions.filter { closes(stripTab(of: TabID.session($0)), by: request) }
    }

    /// Closes every tab but the one the request keeps. Ending a session at
    /// work is asked about first; shells at their prompt and done agents
    /// end with the tabs.
    func closeTabs(_ request: CloseRequest = CloseRequest()) {
        if asksToClose(request) { pendingCloseRequest = request } else { closeTabsConfirmed(request) }
    }

    /// Whether a request is asked about first: a session it ends is at work.
    func asksToClose(_ request: CloseRequest) -> Bool {
        sessionsEnded(by: request).contains(where: \.isBusy)
    }

    func closeTabsConfirmed(_ request: CloseRequest) {
        for session in sessionsEnded(by: request) { close(session.id) }
        // What was kept comes to the front.
        if let kept = request.keepGroup { selectStripTab(kept) }
    }

    /// Ends the session in front.
    func closeFrontTab() {
        if let id = selectedSession { requestEnd(id) }
    }

    // MARK: Folders of another Mac

    /// A folder of the other Mac, while one is being picked to add: an
    /// open panel shows this Mac's disk, which is the wrong one.
    @Published private(set) var browseListing: DirectoryListing?
    @Published var showBrowseFolders = false

    func browse(_ path: String?) {
        connection?.send(.listDirectory(path: path))
    }

    func addRemoteFolder(_ path: String) {
        connection?.send(.addFolder(path: path))
        pendingFolderSelection = path
        showBrowseFolders = false
    }

    // MARK: Pairing

    /// Asks the host for a fresh pairing code. Earlier codes stop working.
    func requestPairingCode() {
        justPaired = nil
        pairingCode = nil
        connection?.send(.createPairingCode)
    }

    /// Asks the host what each way is like now.
    func checkRemoteWays() {
        connection?.send(.checkRemoteWays)
    }

    func setRemoteWay(_ way: RemoteWay, on: Bool) {
        connection?.send(.setRemoteWay(way, on: on))
    }

    /// Called when the pairing sheet closes: a code nobody is looking at
    /// should not keep working.
    func cancelPairingCode() {
        pairingCode = nil
        justPaired = nil
        connection?.send(.cancelPairingCode)
    }

    /// Takes a device's access away. It has to be paired again to come back.
    func revoke(_ device: DeviceInfo) {
        connection?.send(.revokeDevice(id: device.id))
    }

    var hostPort: UInt16 { port }
}

/// What is in front (#178): the session, the item each group shows. Kept by `AppModel`, told by this object, which only what
/// shows them observes.
@MainActor
final class FrontState: ObservableObject {}

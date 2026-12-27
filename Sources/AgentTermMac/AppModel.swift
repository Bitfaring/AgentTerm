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
    @Published var status: ConnectionStatus = .connecting
    @Published var folders: [Folder] = []
    @Published var sessions: [SessionInfo] = []
    @Published var agents: [AgentInfo] = []
    @Published var agentsLoaded = false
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
    @Published var foreignSizes: [SessionID: TermSize] = [:]
    /// Who decides each of those sizes, when the host says (#120).
    @Published var sizeDrivers: [SessionID: SizeDriver] = [:]
    private var observers: Set<AnyCancellable> = []
    /// What each agent's account has used and has left, by agent.
    @Published var accountUsage: [String: AccountUsage] = [:]

    /// How the running host's version compares with this app's. A host
    /// keeps running across an update of the app, so after one it can be
    /// the old version's.
    @Published var hostMatch = ProtocolMatch.same

    /// A host that speaks this app's protocol but was built from other
    /// sources than the host this app comes with (#121): one left running
    /// when the app was updated, the release it says it is from, and how
    /// that compares with this app's. Nil when it is the same host, or when
    /// that is not known (a host before protocol 23, a build outside an app
    /// bundle). A release that changes nothing of the host is not pointed
    /// out: restarting the host ends its sessions.
    @Published var otherBuildOfHost: OtherBuildOfHost?

    /// Parts of AgentTerm on the Mac on screen that stopped without being
    /// asked to, as its host reports them, until they are dismissed.
    @Published var failures: [PartFailure] = []

    /// This Mac's own host, as a program.
    let host = HostKeeper()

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
    var applyingHostLayout = false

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
    @Published var shellSettings: ShellSettings?
    @Published var loginShell = ""
    @Published var availableShells: [String] = []

    /// Whether the Mac is kept awake while sessions run. Nil until the host
    /// has said, which an older host never does.
    @Published var keepAwake: Bool?

    /// Whether the host starts when the user logs in. Nil from a host that
    /// cannot be started that way, or that has not said yet.
    @Published var startAtLogin: Bool?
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

    /// The notices that float over the window.
    let notices = NoticeStack()
    let macNotifications = MacNotifications()

    /// A macOS notification, in front or not (#66): a switch in Settings,
    /// on by default.
    @Published var notifyOnMac: Bool = UserDefaults.standard.object(forKey: "notifyOnMac") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(notifyOnMac, forKey: "notifyOnMac")
            if notifyOnMac { macNotifications.askOnce() }
        }
    }

    /// The last notice the host was told is seen, so it is told once.
    var noticeSeenTold: (session: SessionID, state: AgentState)?

    /// The display too, only on power, and for how long. The host keeps
    /// them, so the iPhone shows the same.
    @Published var keepAwakeOptions = KeepAwakeOptions()

    // MARK: The agents' hooks (#129)

    /// What each agent has of AgentTerm's in its own configuration, as the
    /// host found it; nil until it has said.
    @Published var agentSetup: AgentSetupReport?
    /// The onboarding, shown over the window: at once while what may be
    /// sent to the developer is not answered, whose question is one of its
    /// steps (#48, the owner's decision, 2026-11-21), whatever else.
    @Published var showOnboarding = Telemetry.shared.shouldAskAboutCrashReports
    /// Whether the onboarding was looked at in this run of the app: it is
    /// shown at most once a run, when an installed agent is not set up.
    var onboardingChecked = false

    /// The protocol version the running host speaks. Zero until it has said.
    var hostVersion = 0

    /// True once the host has listed its sessions.
    var sessionsKnown = false
    /// The sessions whose earlier output is being sent, until all of it is here.
    @Published var replaying: Set<SessionID> = []

    /// True between the host's welcome and the connection closing.
    var wasConnected = false
    /// True while the host is being stopped on purpose.

    /// The tab being dragged in the strip, from the moment it is picked up.
    var draggedTab: String?
    /// The folder being dragged in the list.
    var draggedFolder: String?

    /// A request to close many tabs that would end running sessions, and so
    /// waits to be confirmed.
    @Published var pendingCloseRequest: CloseRequest?
    /// The folder list on the left.
    @Published var showSidebar = UserDefaults.standard.object(forKey: "showSidebar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showSidebar, forKey: "showSidebar") }
    }
    @Published var showPairing = false
    @Published var lastError: String?
    /// Shown in an alert, for problems that are not tied to the launch screen.
    @Published var notice: String?
    let looks = TerminalLooks()

    /// The room the terminal has in the window, measured by the view.
    var terminalArea: CGSize = .zero
    /// The strip of tabs' height, as last shown: it is not there before the
    /// first session, which has less room than the launch screen once it is.
    var tabStripHeight: CGFloat = 37

    /// Devices that were paired with this Mac.
    @Published var devices: [DeviceInfo] = []
    /// The ways a device may reach this Mac, as its host last said.
    @Published var remoteWays: [RemoteWayState] = []
    /// The pairing code on show, while the pairing sheet is open.
    @Published var pairingCode: PairingCode?
    /// The device that used the code on show, to confirm it in the sheet.
    @Published var justPaired: DeviceInfo?
    /// The connection to the host of the Mac on screen.
    var connection: AgentTermConnection?
    var controllers: [SessionID: TerminalController] = [:]
    var connectAttempts = 0
    var selectNextAttached = false
    let foldersKey = "folders"
    var pendingFolderSelection: String?

    init() {
        looks.terminals = { [weak self] in (self?.controllers.values).map(Array.init) ?? [] }
        // Seldom, and told of in many places: with the rest of the window.
        for part in [host.objectWillChange, looks.objectWillChange] {
            part.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &observers)
        }
        // The Mac that was on screen last time is the one to come back to.
        if let last = UserDefaults.standard.string(forKey: Self.currentMacKey), let mac = remoteMacs.first(where: { $0.id == last }) {
            remote = mac
            // The tabs saved here are this Mac's.
            tabLayout = TabLayout()
            host.startBeside()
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

    /// What the host last said of whether someone is at the Mac: false once
    /// a device was used, until this app is.
    var hostSaysMacInUse = true
    // periphery:ignore - kept for as long as the app watches its keys
    private var eventMonitor: Any?

    // MARK: Handoff

    /// One the iPhone had in front, until its Mac has said its sessions.
    var pendingHandoff: SessionHandoff?

    // MARK: Other Macs

    /// The Macs this one is paired with, to be used from here.
    @Published var remoteMacs: [RemoteMac] = RemoteMacStore.load()
    /// The Mac whose sessions and folders are on screen. Nil: this one.
    @Published var remote: RemoteMac?
    /// The sheet that pairs with another Mac, while it is open.
    @Published var showPairMac = false
    @Published var isPairingMac = false
    @Published var pairMacError: String?
    var pairingConnection: AgentTermConnection?
    var saidKeysDropped = false

    // MARK: Terminals out of sight (PERF-15)

    var lastSeen: [SessionID: Date] = [:]
    /// Attached to with all of their lines, their terminals not made yet.
    var attachedInFull: Set<SessionID> = []
    var thinOutPending = false

    // MARK: An agent that is not installed (#50)

    /// How to install the agent whose button in the header was pressed,
    /// while it is not installed: shown in a sheet.
    @Published var installGuide: AgentInstallGuide?
    /// The agents were looked for again from the guide: what was found is said there.
    @Published var lookedForAgentsAgain = false

    /// A session the user asked to end, until that is confirmed. Only one
    /// at work is asked about (`SessionInfo.isBusy`): ending it stops an
    /// agent in the middle of its turn, or a command; a shell at its prompt
    /// or a done agent ends at once.
    @Published var pendingEnd: SessionInfo?

    // MARK: Folders of another Mac

    /// A folder of the other Mac, while one is being picked to add: an
    /// open panel shows this Mac's disk, which is the wrong one.
    @Published var browseListing: DirectoryListing?
    @Published var showBrowseFolders = false
}

/// What is in front (#178): the session, the item each group shows. Kept by `AppModel`, told by this object, which only what
/// shows them observes.
@MainActor
final class FrontState: ObservableObject {}

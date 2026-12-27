import AgentTermClient
import AgentTermProtocol
import AgentTermTerminal
import SwiftUI

enum LinkStatus: Equatable {
    case connecting
    case connected
    case offline(String?)
}

/// A screen that can be pushed onto the navigation stack.
enum Route: Hashable {
    case session(SessionID)
    /// An agent's screen with one of its own shells in front.
    case companion(agent: SessionID, shell: SessionID)
}

@MainActor
final class PhoneModel: ObservableObject {
    /// The one there is: Siri, Shortcuts and the watch ask it with no
    /// screen of the app made.
    static let shared = PhoneModel()

    /// Every Mac this iPhone is paired with.
    @Published var hosts: [SavedHost] = []
    /// The Mac on screen. There is one connection at a time, to this Mac.
    @Published var pairing: SavedHost?
    /// The sheet for pairing one more Mac.
    @Published var showPairSheet = false
    /// A pairing code is being traded for a token.
    @Published var isPairing = false
    @Published var status: LinkStatus = .offline(nil) {
        // The Live Activity can only be kept true while connected (#24).
        didSet { if status != oldValue { liveActivity.update() } }
    }
    @Published var sessions: [SessionInfo] = []
    /// How the sessions are arranged: order, pins and groups. The Mac keeps
    /// it, and its window and every phone show the same.
    @Published var sessionLayout = TabLayout() {
        didSet {
            guard sessionLayout != oldValue, layoutKnown, !applyingHostLayout else { return }
            connection?.send(.setTabLayout(sessionLayout))
        }
    }
    /// Whether the Mac is kept awake while sessions run. Nil until the Mac
    /// has said, which an older version never does.
    @Published var keepAwake: Bool?

    /// Whether the Mac's host starts when its user logs in. Nil from a Mac
    /// that cannot do that, or that has not said yet.
    @Published var startAtLogin: Bool?

    /// The display too, only on power, and for how long. The Mac keeps
    /// them, and its Settings show the same.
    @Published var keepAwakeOptions = KeepAwakeOptions()

    /// The protocol version the Mac's host speaks. Zero until it has said.
    var hostVersion = 0

    /// How the version of AgentTerm on the Mac compares with this app's.
    @Published var hostMatch = ProtocolMatch.same
    /// Parts of AgentTerm on the Mac that stopped without being asked to:
    /// the host above all, whose sessions ended with it. Kept by the Mac
    /// until the user has seen them here or on another device.
    @Published var failures: [PartFailure] = []
    /// The session being dragged in the list, from when it is picked up.
    var draggedSession: String?
    /// The folder being dragged in the list.
    var draggedFolder: String?
    /// True once the Mac has listed its sessions.
    @Published var sessionsKnown = false
    /// Whether `sessions` is what the Mac says now: not after the app was in
    /// the background, where iOS may have held the connection without a
    /// word, nor after it closed. A notification's reply or press waits for
    /// a list said after it (#276).
    var sessionsFresh = false
    /// The session whose earlier output is being sent, until all of it is here.
    @Published var replaying: SessionID?
    /// True once it has sent the arrangement.
    var layoutKnown = false
    var applyingHostLayout = false
    @Published var folders: [String] = []
    @Published var agents: [AgentInfo] = []
    @Published var agentsLoaded = false
    /// The screens on the navigation stack.
    @Published var path: [Route] = [] {
        // A notice hides by itself once its session is opened, however the
        // user got there, and does not come back when they leave it (#60).
        didSet {
            guard let open = openSessionID else { return }
            sawNotice(of: open)
        }
    }

    /// The last notice the Mac was told is seen, so it is told once.
    var noticeSeenTold: (session: SessionID, state: AgentState)?
    /// The tab in front: "sessions" or "settings".
    @Published var tab = "sessions"
    /// What each agent's account has used and has left, by agent.
    @Published var accountUsage: [String: AccountUsage] = [:]

    /// The folder shown in the folder picker.
    @Published var listing: DirectoryListing?
    @Published var showsFolderPicker = false
    @Published var controller: TerminalController?
    @Published var foreignSize: TermSize?
    /// Who decides it, when the host says (#120).
    @Published var sizeDriver: SizeDriver?
    @Published var message: String?
    @Published var fontSize: Double

    var connection: AgentTermConnection?
    /// Where a pairing code came from, until the Mac answers it.
    var pendingPairing: PairingInfo?
    var openCreatedSession = false
    var reattachAfterConnect = false
    var retryScheduled = false
    /// Attempts to connect since the last time it worked.
    var failedAttempts = 0
    /// Whether the app is in front. One that iOS launched in the background
    /// (for a push) is not (#190).
    var active = UIApplication.shared.applicationState != .background

    // MARK: Agents that finished or need an instruction (#22)

    var saidKeysDropped = false

    // MARK: Told of the agents, in the app and out of it

    let notifications = AgentNotifications.shared
    /// Whether, and how: the switches, and the registration with the Mac.
    let switches = NotificationSwitches()
    let liveActivity = LiveActivityKeeper()
    let widgets = WidgetFeed()
    let errands = Errands()

    /// Tells the parts above what they need to know, and what to do with
    /// what they have to say to the Mac.
    private func connectParts() {
        switches.connectedMac = { [weak self] in self.flatMap { $0.status == .connected ? $0.pairing : nil } }
        switches.register = { [weak self] in self?.connection?.send($0.map(ClientMessage.pushRegister) ?? .pushUnregister) }
        liveActivity.facts = { [weak self] in
            LiveActivityKeeper.Facts(
                isConnected: self?.status == .connected, isRegistered: self?.switches.hostState == .on,
                status: AgentsStatus.of(sessions: self?.sessions ?? [], failures: self?.failures ?? []), mac: self?.pairing?.name ?? "the Mac")
        }
        liveActivity.sendTokens = { [weak self] in self?.connection?.send(.liveActivity(token: $0, startToken: $1)) }
    }

    /// Replies from a notification that came through Apple, sent once the
    /// Mac says its agent still asks exactly what was told.
    var pendingPushAnswers: [(session: SessionID, digest: String, text: String)] = []
    /// A session to open once the Mac it is on is reached.
    var pendingOpen: SessionID?

    // MARK: Handoff

    /// One the Mac's app had in front, until its Mac has said its sessions.
    var pendingHandoff: SessionHandoff?

    // MARK: Asked without the app in front: Siri, Shortcuts, the watch

    /// Replies given while the connection was gone, sent once it is back.
    var pendingAnswers: [(session: SessionID, state: AgentState, text: String)] = []
    var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    // MARK: Notices from the Mac (#66, decided 2026-11-19)

    /// What the Mac told of and nobody has handled yet, by number: kept
    /// while it may still be shown as a notification (`alerted`).
    var noticesTold: [UInt64: Notice] = [:]

    /// Dismissals made while the connection was gone, sent once it is back,
    /// by Mac: a notice's number is its Mac's, and another Mac's of the same
    /// number is another notice (#284).
    var pendingDismissals: [String: [UInt64]] = [:]

    // MARK: The widgets and the watch

    /// An agent's name as the Mac lists it, its id when it is not listed.
    func agentName(_ id: String) -> String { agents.first { $0.id == id }?.name ?? (id == "shell" ? "Shell" : id) }

    init() {
        let saved = UserDefaults.standard.double(forKey: Self.fontSizeKey)
        fontSize = Self.fontSizes.contains(saved) ? saved : 12
        hosts = PairingStore.shared.load()
        let last = UserDefaults.standard.string(forKey: Self.currentHostKey)
        pairing = hosts.first { $0.id == last } ?? hosts.first
        for host in hosts { PrivateFiles.remove(Self.inboxKey(host.id)) }
        notifications.model = self
        connectParts()
        switches.start()
        #if DEBUG
        // For trying the notification service extension in a simulator,
        // where there is no relay (#66): "<mac>|<name>|<key in base64>".
        if let test = ProcessInfo.processInfo.environment["AGENTTERM_PUSH_TEST_KEY"]?.split(separator: "|"), test.count == 3,
            let key = Data(base64Encoded: String(test[2]))
        {
            PushKeys.save(PushKeys.Saved(key: key, macName: String(test[1])), mac: String(test[0]))
        }
        #endif
        liveActivity.watchPermission()
        if pairing != nil { connect() }
    }

    // MARK: What was written for a session and not sent yet

    let drafts = Drafts()

    // MARK: Pairing

    /// A pairing link opened from elsewhere, waiting for the user to say
    /// yes (#279): a page or another app can open one, and pairing sends
    /// this device's name to the host it names.
    @Published var pairingAsked: PairingInfo?

    /// Whether the pairing under way was already counted as failed, so that
    /// the connection closing after the Mac's refusal is not counted again.
    var pairingFailureCounted = false
    /// The Mac last said not to know this device, until another answers.
    var saidUnknown: String?

    /// True once a Mac was picked from the list of Macs: the tabs then show
    /// that Mac. The app opens on the list, so which Mac is on screen is
    /// always something the user chose.
    @Published var entered = false

    /// Connections opened only to tell a forgotten Mac to stop its pushes.
    var farewells: [String: AgentTermConnection] = [:]

    // MARK: Connection

    /// The session whose earlier lines are on their way.
    @Published var loadingHistory: SessionID?
    /// How many lines above the screen the open terminal has asked for, as
    /// the tests read it.
    @Published var historyLoaded: Int?

    // MARK: The Mac's settings, from here (#155)

    /// What each agent has of AgentTerm's in its configuration on the Mac.
    @Published var agentSetup: AgentSetupReport?
    /// How the Mac's shells are started.
    @Published var shellSettings: MacShellSettings?
}

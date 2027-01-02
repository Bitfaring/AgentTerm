import AgentTermClient
import AgentTermProtocol
import AgentTermTerminal
import SwiftUI

enum LinkStatus: Equatable {
    case connecting
    case connected
    case offline(String?)
}

/// One paired computer: the connection to it, and all it has said of itself.
/// There is one for each, all connected while the app is in front, and what
/// belongs to one never reaches another.
@MainActor
final class MacLink: ObservableObject, Identifiable {
    nonisolated let id: String
    @Published private(set) var host: SavedHost
    /// Made by it, and never there without it.
    unowned let model: PhoneModel

    init(_ host: SavedHost, model: PhoneModel) {
        id = host.id
        self.host = host
        self.model = model
        lastSeen = LastSeen.of(host.id)
        if let kept = LayoutsKept.of(host.id) {
            sessionLayout = kept
            layoutKnown = true
        }
    }

    // MARK: The connection

    @Published var status: LinkStatus = .offline(nil) {
        // The Live Activity can only be kept true while connected (#24).
        didSet { if status != oldValue { model.stateChanged(of: self) } }
    }
    /// The last try to reach it failed: its sessions are not shown as if
    /// they could be opened. Not so while a drop is only being mended.
    @Published var isLost = false
    /// When it was last connected.
    @Published var lastSeen: Date?

    var connection: RoutedConnection?
    /// Forgotten, or replaced by pairing again: never connected any more.
    var isGone = false
    var retryScheduled = false
    /// Attempts to connect since the last time it worked.
    var failedAttempts = 0
    /// That it does not know this device was said, until it lets it in.
    var saidUnknown = false
    var saidKeysDropped = false
    var reattachAfterConnect = false
    /// Who waits for what it says, without the app in front.
    let errands = Errands()
    /// Its files and web servers.
    private(set) lazy var files = ComputerFiles(self)
    /// Messages with pictures, for its agents.
    private(set) lazy var pictures = PictureMessages(self)
    /// Takes what comes of its web servers, where it comes.
    let ports = PortsInUse()

    // MARK: What it says of itself

    /// The protocol version its host speaks. Zero until it has said.
    var hostVersion = 0
    /// How the version of AgentTerm there compares with this app's.
    @Published var hostMatch = ProtocolMatch.same
    /// Parts of AgentTerm there that stopped without being asked to: the host
    /// above all, whose sessions ended with it. Kept there until the user has
    /// seen them here or on another device.
    @Published var failures: [PartFailure] = []
    @Published var folders: [String] = []
    @Published var agents: [AgentInfo] = []
    @Published var agentsLoaded = false
    /// What each agent's account has used and has left, by agent.
    @Published var accountUsage: [String: AccountUsage] = [:]
    /// The folder shown in the folder picker.
    @Published var listing: DirectoryListing?

    // MARK: Its sessions

    @Published var sessions: [SessionInfo] = []
    /// True once it has listed its sessions.
    @Published var sessionsKnown = false
    /// Whether `sessions` is what it says now: not after the app was in the
    /// background, where iOS may have held the connection without a word, nor
    /// after it closed. A notification's reply or press waits for a list said
    /// after it (#276).
    var sessionsFresh = false
    /// How the sessions are arranged here: order and pins. This phone's own
    /// (the owner's decision, 2027-01-02), and begun from how the computer
    /// has its tabs.
    @Published var sessionLayout = TabLayout() {
        didSet {
            guard sessionLayout != oldValue, layoutKnown else { return }
            LayoutsKept.keep(sessionLayout, of: id)
        }
    }
    /// True once there is one of this phone's own, or the computer said its.
    var layoutKnown = false

    // MARK: The session of its on screen

    @Published var controller: TerminalController?
    @Published var foreignSize: TermSize?
    /// Who decides it, when the host says (#120).
    @Published var sizeDriver: SizeDriver?
    /// What was touched in it, over the terminal: a file of the computer's,
    /// and a page of a web server there.
    @Published var openFile: FileToRead?
    @Published var openPage: PageToOpen?
    /// The session whose earlier output is being sent, until all of it is here.
    @Published var replaying: SessionID?
    /// The session whose earlier lines are on their way.
    @Published var loadingHistory: SessionID?
    /// How many lines above the screen the open terminal has asked for, as
    /// the tests read it.
    @Published var historyLoaded: Int?
    /// What was asked to start opens once it is there.
    var openCreatedSession = false

    // MARK: Kept until it is reached

    /// Replies from a notification that came through Apple, sent once it
    /// says its agent still asks exactly what was told.
    var pendingPushAnswers: [(session: SessionID, digest: String, text: String)] = []
    /// Replies given while the connection was gone.
    var pendingAnswers: [(session: SessionID, state: AgentState, text: String, picked: [String]?)] = []
    /// Notices dismissed while the connection was gone. Their numbers are
    /// this computer's (#284).
    var pendingDismissals: [UInt64] = []
    /// A session to open, and one its own app had in front.
    var pendingOpen: SessionID?
    var pendingHandoff: SessionHandoff?

    // MARK: Notices from it (#66, decided 2026-11-19)

    /// What it told of and nobody has handled yet, by number: kept while it
    /// may still be shown as a notification (`alerted`).
    var noticesTold: [UInt64: Notice] = [:]
    /// The last notice it was told is seen, so it is told once.
    var noticeSeenTold: (session: SessionID, state: AgentState)?

    // MARK: Read by the screens

    var name: String { host.name }

    /// The session on screen, when it is one of this computer's.
    var openSessionID: SessionID? { model.openSession.flatMap { $0.link === self ? $0.session : nil } }

    /// Whether its sessions are listed: also while a drop is being mended,
    /// which is over before the list could be read.
    var showsSessions: Bool { sessionsKnown && (status == .connected || !isLost) }

    /// Nothing runs there, as it says itself.
    var isIdle: Bool { status == .connected && sessionsKnown && sessions.isEmpty }

    /// How it is reached, or that it is not, in a few words.
    var reached: String {
        switch status {
        case .connected: return connection?.route?.way.name ?? "Connected"
        case .connecting: return "Connecting…"
        case .offline: return isLost ? "Not reachable" : "Connecting…"
        }
    }

    /// An agent's name as the computer lists it, its id when it is not listed.
    func agentName(_ id: String) -> String { agents.first { $0.id == id }?.name ?? (id == "shell" ? "Shell" : id) }

    var installedAgents: [AgentInfo] { agents.filter(\.isInstalled) }

    func session(_ id: SessionID) -> SessionInfo? { sessions.first { $0.id == id } }

    /// Where it says it is reached, kept for when one of the ways does not work.
    func reached(by routes: [MacRoute]) {
        guard !routes.isEmpty, host.routes != routes else { return }
        host.routes = routes
        model.savePaired()
    }

    func sawItNow() {
        lastSeen = Date()
        LastSeen.keep(lastSeen, of: id)
    }
}

/// When each computer was last connected, kept for when it is not.
enum LastSeen {
    private static let key = "lastSeen"

    private static var all: [String: Date] { UserDefaults.standard.dictionary(forKey: key) as? [String: Date] ?? [:] }

    static func of(_ mac: String) -> Date? { all[mac] }

    static func keep(_ date: Date?, of mac: String) {
        var kept = all
        kept[mac] = date
        UserDefaults.standard.set(kept, forKey: key)
    }
}

/// How this phone arranged each computer's sessions.
enum LayoutsKept {
    private static func file(_ mac: String) -> String { "layout-" + mac }

    static func of(_ mac: String) -> TabLayout? {
        PrivateFiles.read(file(mac)).flatMap { try? JSONDecoder().decode(TabLayout.self, from: $0) }
    }

    static func keep(_ layout: TabLayout, of mac: String) {
        if let data = try? JSONEncoder().encode(layout) { PrivateFiles.write(data, as: file(mac)) }
    }

    static func forget(_ mac: String) { PrivateFiles.remove(file(mac)) }
}

import AgentTermClient
import AgentTermProtocol
import AgentTermTerminal
import Combine
import SwiftUI
import WebKit

/// A screen that can be pushed onto the navigation stack.
enum Route: Hashable {
    /// A session, and the paired computer it runs on.
    case session(mac: String, SessionID)
    /// A computer: how it is reached, what it has, forgetting it.
    case computer(String)
}

/// The app itself: the paired computers, each with a connection of its own
/// (`MacLink`), what is on screen, and what the phone keeps.
@MainActor
final class PhoneModel: ObservableObject {
    /// The one there is: Siri, Shortcuts and the watch ask it with no
    /// screen of the app made.
    static let shared = PhoneModel()

    // MARK: The computers

    /// Every computer this iPhone is paired with, in the order they were.
    @Published private(set) var links: [MacLink] = []
    /// The computer last used. The Live Activity, the widgets, Siri and the
    /// watch are of this one.
    @Published private(set) var current: MacLink?
    /// The one computer whose sessions are listed; nil for all.
    @Published var filter: String?
    private var watches: [String: AnyCancellable] = [:]
    private static let currentKey = "currentHost"

    var hosts: [SavedHost] { links.map(\.host) }

    func link(_ mac: String) -> MacLink? { links.first { $0.id == mac } }

    /// The computers whose sessions are listed.
    var shown: [MacLink] { filter.map { id in links.filter { $0.id == id } } ?? links }

    // MARK: Pairing

    /// The sheet for pairing one more computer.
    @Published var showPairSheet = false
    /// A pairing code being traded for a token, and where it came from.
    @Published var pairing: PairingInfo?
    /// A pairing link opened from elsewhere, waiting for the user to say
    /// yes (#279): a page or another app can open one, and pairing sends
    /// this device's name to the host it names.
    @Published var pairingAsked: PairingInfo?
    var pairingConnection: RoutedConnection?
    /// Connections opened only to tell a forgotten computer to stop its pushes.
    var farewells: [String: RoutedConnection] = [:]

    // MARK: On screen

    /// The screens on the navigation stack.
    @Published var path: [Route] = [] {
        // A notice hides by itself once its session is opened, however the
        // user got there, and does not come back when they leave it (#60).
        didSet {
            guard let open = openSession else { return }
            use(open.link)
            open.link.sawNotice(of: open.session)
        }
    }
    /// The tab in front: "sessions" or "settings".
    @Published var tab = "sessions"
    /// The sheet that starts a session.
    @Published var showsNewSession = false
    /// What is being dragged in the list: a session, by its computer.
    var dragged: (link: MacLink, session: String)?

    /// What to tell in an alert, and over it the computer it is of.
    @Published private(set) var message: String?
    private(set) var messageTitle = "AgentTerm"

    /// - Parameter link: named when there are several it could be of.
    func say(_ words: String, of link: MacLink? = nil) {
        messageTitle = links.count > 1 ? link?.name ?? "AgentTerm" : "AgentTerm"
        message = words
    }

    func wasRead() { message = nil }

    /// The session whose terminal is on screen, if one is on top.
    var openSession: (link: MacLink, session: SessionID)? {
        guard case .session(let mac, let id)? = path.last, let link = link(mac) else { return nil }
        return (link, id)
    }

    /// Shows a session's terminal, wherever the app was; Back returns to the list.
    func open(_ session: SessionID, of link: MacLink) {
        showsNewSession = false
        tab = "sessions"
        path = [.session(mac: link.id, session)]
    }

    // MARK: What the phone keeps

    /// How the terminals look on this device.
    let looks = TerminalLooks()
    /// What was written for a session and not sent yet.
    let drafts = Drafts()
    /// Where sessions were last started.
    let starts = LastStarts()
    /// The prompts saved, and those sent last.
    let prompts = Prompts()
    /// The keys over the keyboard.
    let keyBar = KeyBarLayout()
    /// Whether the app asks for Face ID first.
    let lock = AppLock(.device)

    func pruneDrafts(of mac: String, keeping sessions: [SessionInfo]) {
        drafts.prune(mac: mac, keeping: sessions, paired: Set(links.map(\.id)))
        links.first { $0.id == mac }?.pictures.keep(Set(sessions.map { Drafts.key(mac: mac, session: $0) }))
    }

    // MARK: Told of the agents, in the app and out of it

    /// Whether the app is in front. One that iOS launched in the background
    /// (for a push) is not (#190).
    private(set) var active = UIApplication.shared.applicationState != .background
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    let notifications = AgentNotifications.shared
    /// Whether, and how: the switches, and the registration with each computer.
    let switches = NotificationSwitches()
    /// Reads what an agent answered aloud.
    let reader = AnswerReader()
    let liveActivity = LiveActivityKeeper()
    let widgets = WidgetFeed()

    /// Tells the parts above what they need to know, and what to do with
    /// what they have to say to a computer.
    private func connectParts() {
        switches.connectedMacs = { [weak self] in self?.links.filter { $0.status == .connected }.map(\.host) ?? [] }
        switches.register = { [weak self] mac, registration in self?.link(mac)?.connection?.send(registration.map(ClientMessage.pushRegister) ?? .pushUnregister) }
        liveActivity.facts = { [weak self] in
            let link = self?.current
            return LiveActivityKeeper.Facts(
                isConnected: link?.status == .connected, isRegistered: link.map { self?.switches.hostStates[$0.id] == .on } ?? false,
                status: AgentsStatus.of(sessions: link?.sessions ?? [], failures: link?.failures ?? []), mac: link?.name ?? "the computer")
        }
        // The buttons of a notification open the app first while it is on.
        watches["lock"] = lock.$isOn.dropFirst().sink { [notifications] _ in notifications.lockChanged() }
        liveActivity.sendTokens = { [weak self] in self?.current?.connection?.send(.liveActivity(token: $0, startToken: $1)) }
    }

    init() {
        let hosts = PairingStore.shared.load()
        // The Inbox of a release before 0.16.0, whose file held what agents
        // said: gone with it.
        for host in hosts { PrivateFiles.remove("inbox-\(host.id)") }
        notifications.model = self
        looks.terminals = { [weak self] in self?.links.compactMap(\.controller) ?? [] }
        connectParts()
        for host in hosts { add(host) }
        let last = UserDefaults.standard.string(forKey: Self.currentKey)
        current = last.flatMap(link) ?? links.first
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
        // Launched by iOS for Siri, the watch or a push: only the computer
        // those are of, and another when it is asked for.
        for link in active ? links : [current].compactMap({ $0 }) { link.connect() }
    }

    // MARK: Keeping the list

    /// A change of a computer's is one of the app's: the list shows them all.
    @discardableResult
    func add(_ host: SavedHost) -> MacLink {
        let link = MacLink(host, model: self)
        watches[link.id] = link.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        links.append(link)
        return link
    }

    func savePaired() { PairingStore.shared.save(hosts) }

    /// The computer's connection ends and nothing of it stays on screen.
    func drop(_ link: MacLink) {
        if current === link { liveActivity.leave() }
        link.letGo()
        watches[link.id] = nil
        links.removeAll { $0 === link }
        if filter == link.id { filter = nil }
        path.removeAll { route in
            switch route {
            case .session(let mac, _), .computer(let mac): return mac == link.id
            }
        }
        switches.forget(mac: link.id)
        widgets.forget(mac: link.id)
        PushKeys.delete(mac: link.id)
        LayoutsKept.forget(link.id)
        // What its web pages kept here.
        if let store = UUID(uuidString: link.id) { WKWebsiteDataStore.remove(forIdentifier: store) { _ in } }
        LastSeen.keep(nil, of: link.id)
        pruneDrafts(of: link.id, keeping: [])
        savePaired()
        guard current === link else { return }
        current = nil
        if let next = links.first { use(next) }
    }

    /// This computer is the one last used from now on.
    func use(_ link: MacLink) {
        guard current !== link else { return }
        // Its Live Activity ends with the change, told while it can be (#282).
        if current != nil { liveActivity.leave() }
        current = link
        UserDefaults.standard.set(link.id, forKey: Self.currentKey)
        liveActivity.update()
        liveActivity.registered()
        updateWidgets(leaving: true)
    }

    // MARK: In front and away

    /// The app left the front: iOS lets it run a little longer, during
    /// which the connections live.
    func enteredBackground() {
        updateWidgets(leaving: true)
        active = false
        for link in links { link.appLeft() }
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Agents") { [weak self] in self?.endBackgroundTask() }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// Called when the app comes to the front.
    func resume() {
        active = true
        // Changed in the iPhone's Settings while the app was away.
        liveActivity.readPermission()
        switches.readPermission()
        endBackgroundTask()
        for link in links { link.appCameBack() }
    }
}

import ActivityKit
import AgentTermClient
import AgentTermProtocol
import AgentTermTelemetry
import AgentTermTerminal
import Combine
import SwiftUI
import UserNotifications
import WidgetKit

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

/// A project folder on the Mac with the sessions running in it.
struct FolderGroup: Identifiable {
    /// `nil` is the home directory, offered when the Mac has no folders yet.
    let path: String?
    let sessions: [SessionInfo]

    var id: String { path ?? "~" }
    var name: String { path.map { ($0 as NSString).lastPathComponent } ?? "Home" }
}

@MainActor
final class PhoneModel: ObservableObject {
    /// The one there is: Siri, Shortcuts and the watch ask it with no
    /// screen of the app made.
    static let shared = PhoneModel()

    /// Every Mac this iPhone is paired with.
    @Published private(set) var hosts: [SavedHost] = []
    /// The Mac on screen. There is one connection at a time, to this Mac.
    @Published private(set) var pairing: SavedHost?
    /// The sheet for pairing one more Mac.
    @Published var showPairSheet = false
    /// A pairing code is being traded for a token.
    @Published private(set) var isPairing = false
    @Published private(set) var status: LinkStatus = .offline(nil) {
        // The Live Activity can only be kept true while connected (#24).
        didSet { if status != oldValue { updateLiveActivity() } }
    }
    @Published private(set) var sessions: [SessionInfo] = []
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
    @Published private(set) var keepAwake: Bool?

    /// Whether the Mac's host starts when its user logs in. Nil from a Mac
    /// that cannot do that, or that has not said yet.
    @Published private(set) var startAtLogin: Bool?
    func setStartAtLogin(_ on: Bool) {
        startAtLogin = on
        connection?.send(.setStartAtLogin(on))
    }

    func setKeepAwake(_ on: Bool) {
        keepAwake = on
        connection?.send(.setKeepAwake(on))
    }

    /// The display too, only on power, and for how long. The Mac keeps
    /// them, and its Settings show the same.
    @Published private(set) var keepAwakeOptions = KeepAwakeOptions()

    func setKeepAwakeOptions(_ options: KeepAwakeOptions) {
        keepAwakeOptions = options
        connection?.send(.setKeepAwakeOptions(options))
    }

    /// The protocol version the Mac's host speaks. Zero until it has said.
    private var hostVersion = 0

    /// How the version of AgentTerm on the Mac compares with this app's.
    @Published private(set) var hostMatch = ProtocolMatch.same
    /// Parts of AgentTerm on the Mac that stopped without being asked to:
    /// the host above all, whose sessions ended with it. Kept by the Mac
    /// until the user has seen them here or on another device.
    @Published private(set) var failures: [PartFailure] = []

    /// The user has seen it: it goes here and on every other device.
    func dismiss(_ failure: PartFailure) {
        failures.removeAll { $0.id == failure.id }
        connection?.send(.dismissFailure(id: failure.id))
    }
    /// The session being dragged in the list, from when it is picked up.
    var draggedSession: String?
    /// The folder being dragged in the list.
    var draggedFolder: String?

    /// Puts a listed folder just before another, or last. The Mac keeps
    /// the list, so its window shows the same order.
    func moveFolder(_ path: String, before target: String?) {
        guard path != target, folders.contains(path) else { return }
        connection?.send(.moveFolder(path: path, before: target))
    }

    /// Moves a listed folder one place up (-1) or down (+1).
    func moveFolder(_ path: String, by offset: Int) {
        guard let index = folders.firstIndex(of: path), folders.indices.contains(index + offset) else { return }
        moveFolder(path, before: offset < 0 ? folders[index - 1] : (folders.indices.contains(index + 2) ? folders[index + 2] : nil))
    }

    func canMoveFolder(_ path: String, by offset: Int) -> Bool {
        guard let index = folders.firstIndex(of: path) else { return false }
        return folders.indices.contains(index + offset)
    }
    /// True once the Mac on screen has listed its sessions.
    /// True once the Mac has listed its sessions.
    @Published private(set) var sessionsKnown = false
    /// Whether `sessions` is what the Mac says now: not after the app was in
    /// the background, where iOS may have held the connection without a
    /// word, nor after it closed. A notification's reply or press waits for
    /// a list said after it (#276).
    private var sessionsFresh = false
    /// The session whose earlier output is being sent, until all of it is here.
    @Published private(set) var replaying: SessionID?
    /// True once it has sent the arrangement.
    private var layoutKnown = false
    private var applyingHostLayout = false
    @Published private(set) var folders: [String] = []
    @Published private(set) var agents: [AgentInfo] = []
    @Published private(set) var agentsLoaded = false
    /// The screens on the navigation stack.
    @Published var path: [Route] = [] {
        // A notice hides by itself once its session is opened, however the
        // user got there, and does not come back when they leave it (#60).
        didSet {
            guard let open = openSessionID else { return }
            sawNotice(of: open)
        }
    }

    /// What the agent of the session on screen said or asks is seen: its
    /// notification goes from Notification Center, and the Mac is told, so
    /// that the other devices hide their notice of it (#60).
    private func sawNotice(of session: SessionID) {
        // Told again while the host still has it unseen (#67): the same
        // words said twice are two turns.
        guard let info = sessions.first(where: { $0.id == session }), let state = info.state, !state.isWorking,
            info.unseen == true || noticeSeenTold?.session != session || noticeSeenTold?.state != state
        else { return }
        noticeSeenTold = (session, state)
        connection?.send(.noticeSeen(session: session, state: state))
    }

    /// The last notice the Mac was told is seen, so it is told once.
    private var noticeSeenTold: (session: SessionID, state: AgentState)?
    /// The tab in front: "sessions" or "settings".
    @Published var tab = "sessions"
    /// What each agent's account has used and has left, by agent.
    @Published private(set) var accountUsage: [String: AccountUsage] = [:]

    /// Asks the agents' services again.
    func refreshAccountUsage() {
        connection?.send(.accountUsage(refresh: true))
    }

    /// The folder shown in the folder picker.
    @Published private(set) var listing: DirectoryListing?
    @Published var showsFolderPicker = false
    @Published private(set) var controller: TerminalController?
    @Published private(set) var foreignSize: TermSize?
    /// Who decides it, when the host says (#120).
    @Published private(set) var sizeDriver: SizeDriver?
    @Published var message: String?
    @Published private(set) var fontSize: Double

    private var connection: AgentTermConnection?
    /// Where a pairing code came from, until the Mac answers it.
    private var pendingPairing: PairingInfo?
    private var openCreatedSession = false
    private var reattachAfterConnect = false
    private var retryScheduled = false
    /// Attempts to connect since the last time it worked.
    private var failedAttempts = 0
    /// Whether the app is in front. One that iOS launched in the background
    /// (for a push) is not (#190).
    private var active = UIApplication.shared.applicationState != .background

    // MARK: Agents that finished or need an instruction (#22)

    /// Keys typed in a terminal go only into a connection that is up: one
    /// still connecting would keep them and send them later, out of turn.
    /// They are dropped, and that is said once until it is up again (#280).
    private func type(_ data: Data, to id: SessionID) {
        guard status == .connected, let connection else {
            if !saidKeysDropped {
                saidKeysDropped = true
                message = ComposeWords.keysNotSent(pairing?.name ?? "The Mac")
            }
            return
        }
        saidKeysDropped = false
        connection.sendInput(data, to: id)
    }
    private var saidKeysDropped = false

    /// Someone is at the Mac: for the Live Activity.
    @Published private(set) var macInUse = false
    /// Whether to be told at all: a switch in the Settings tab.
    @Published var notifyAgents: Bool = UserDefaults.standard.object(forKey: "notifyAgents") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(notifyAgents, forKey: "notifyAgents")
            if notifyAgents { notifications.askOnce() }
            updatePush()
        }
    }

    // MARK: The first screen: may the app notify? (#180)

    /// Shown once, at the first launch, while iOS was not asked yet: the
    /// question alone, not an onboarding like the Mac's (the owner's
    /// decision, 2026-11-20).
    @Published private(set) var asksNotifications = false
    static let notificationsAskedKey = "notifications.asked"

    private func checkNotificationAsk() {
        // A test sees it whatever iOS was told before (`AGENTTERM_ASK_NOTIFICATIONS`).
        if ProcessInfo.processInfo.environment["AGENTTERM_ASK_NOTIFICATIONS"] != nil { return asksNotifications = true }
        guard !UserDefaults.standard.bool(forKey: Self.notificationsAskedKey) else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let ask = settings.authorizationStatus == .notDetermined
            Task { @MainActor [weak self] in self?.asksNotifications = ask }
        }
    }

    /// Allowed, or not now: not shown again either way. Not now turns the
    /// app's notifications off (the owner's decision, #195): the switch in
    /// Settings shows it, and iOS is asked only once it is turned on.
    func answerNotificationAsk(allow: Bool) {
        UserDefaults.standard.set(true, forKey: Self.notificationsAskedKey)
        guard allow else {
            notifyAgents = false
            asksNotifications = false
            return
        }
        notifications.askOnce { _ in
            Task { @MainActor [weak self] in
                self?.asksNotifications = false
                self?.updatePush()
            }
        }
    }

    // MARK: Through Apple while the app is closed (#66)

    /// Whether to be told through Apple too: a switch under the one above.
    @Published var pushAlso: Bool = UserDefaults.standard.object(forKey: "pushAlso") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(pushAlso, forKey: "pushAlso")
            updatePush()
        }
    }
    /// What the Mac on screen says of it.
    @Published private(set) var hostPushState: PushState?
    /// What stops it on this iPhone, when something does.
    @Published private(set) var pushProblem: String?
    private var deviceToken: String?
    private var pushTokenWatch: AnyCancellable?
    private var pushFailureWatch: AnyCancellable?
    /// Registered on this connection already: once each time, so that the
    /// host's ticket from the relay stays fresh.
    private var pushAsked = false

    /// Whether iOS has notifications turned off for the app, as its
    /// Settings say when the app comes to the front (#213).
    @Published private(set) var notificationsRefused = false

    /// Whether iOS lets the app notify: the switch shows off while it does
    /// not (#213), and the footnote says why.
    var pushAllowed: Bool { !notificationsRefused && pushProblem != PushWords.notAllowed }

    /// Reads what the iPhone's Settings say of the app's notifications:
    /// they are changed there, while the app is away.
    private func readNotificationPermission() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let refused = settings.authorizationStatus == .denied
            Task { @MainActor [weak self] in
                guard let self, self.notificationsRefused != refused else { return }
                self.notificationsRefused = refused
                // Allowed again: registered now, not at the next connection.
                if !refused, self.pushProblem == PushWords.notAllowed { self.pushProblem = nil }
                self.updatePush()
            }
        }
    }

    /// What the switch's footnote says (principle 3): what holds it back,
    /// else what the Mac says.
    var pushState: PushState? {
        guard notifyAgents else { return nil }
        // Said whatever the switch keeps, which shows off then (#212).
        if AppChannel.current != .release { return .unavailable(reason: PushWords.notInThisBuild) }
        if !pushAllowed { return .unavailable(reason: PushWords.notAllowed) }
        guard pushAlso else { return nil }
        if let pushProblem { return .unavailable(reason: pushProblem) }
        return hostPushState
    }

    /// Registers with the Mac on screen, or no longer, as the switches say.
    private func updatePush() {
        guard status == .connected, let connection, let pairing else { return }
        // Nor while iOS has them off (#213): the switch shows off then.
        guard notifyAgents, pushAlso, AppChannel.current == .release, !notificationsRefused else {
            if hostPushState == .on { connection.send(.pushUnregister) }
            return
        }
        guard !pushAsked else { return }
        guard let deviceToken else {
            notifications.askOnce { allowed in
                DispatchQueue.main.async {
                    self.pushProblem = allowed ? nil : PushWords.notAllowed
                    if allowed { UIApplication.shared.registerForRemoteNotifications() }
                }
            }
            return
        }
        let key = PushKeys.load(mac: pairing.id)?.key ?? PushSeal.newKey()
        guard PushKeys.save(PushKeys.Saved(key: key, macName: pairing.name), mac: pairing.id) else {
            pushProblem = PushWords.keyNotKept
            return
        }
        pushProblem = nil
        pushAsked = true
        connection.send(.pushRegister(PushRegistration(token: deviceToken, key: key, mac: pairing.id)))
    }

    /// Replies from a notification that came through Apple, sent once the
    /// Mac says its agent still asks exactly what was told.
    private var pendingPushAnswers: [(session: SessionID, digest: String, text: String)] = []
    /// A session to open once the Mac it is on is reached.
    private var pendingOpen: SessionID?

    /// A reply from a notification that came through Apple: its state was
    /// shortened to fit, so the Mac's own is waited for and compared.
    func answer(session: SessionID, onMac mac: String, digest: String, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, show(mac: mac) else { return }
        pendingPushAnswers.append((session, digest, text))
        if status == .connected, sessionsFresh { sendPushAnswers() } else { askForSessions() }
    }

    private func sendPushAnswers() {
        for answer in pendingPushAnswers {
            if let state = sessions.first(where: { $0.id == answer.session })?.state, PushNotice.digest(state) == answer.digest {
                connection?.send(.answer(session: answer.session, to: state, text: answer.text))
            } else {
                message = PushWords.movedOn
            }
        }
        pendingPushAnswers.removeAll()
    }

    /// Opens the session a notification is about, on its Mac.
    func open(session: SessionID, onMac mac: String) {
        guard show(mac: mac) else { return }
        if sessionsFresh {
            openNotified(session)
        } else {
            pendingOpen = session
            askForSessions()
        }
    }

    private func openNotified(_ session: SessionID) {
        pendingOpen = nil
        guard sessions.contains(where: { $0.id == session }) else {
            message = PushWords.sessionEnded
            return
        }
        tab = "sessions"
        path = [.session(session)]
    }

    // MARK: Handoff

    /// The session on screen, for the Mac's app to go on with.
    var handoff: SessionHandoff? {
        guard let pairing, tab == "sessions", let id = openSessionID, let session = session(id) else { return nil }
        return SessionHandoff(mac: pairing.name, session: session)
    }

    /// One the Mac's app had in front, until its Mac has said its sessions.
    private var pendingHandoff: SessionHandoff?

    /// Goes on with the session the Mac's app had in front.
    func open(_ handoff: SessionHandoff) {
        guard let host = pairing?.name == handoff.mac ? pairing : hosts.first(where: { $0.name == handoff.mac }) else {
            message = HandoffWords.notPaired(handoff.mac)
            return
        }
        guard show(mac: host.id) else { return }
        pendingHandoff = handoff
        if sessionsFresh { openPendingHandoff() } else { askForSessions() }
    }

    private func openPendingHandoff() {
        guard let handoff = pendingHandoff else { return }
        pendingHandoff = nil
        guard let session = handoff.session(in: sessions) else {
            message = PushWords.sessionEnded
            return
        }
        openNotified(session.id)
    }

    // MARK: Asked without the app in front: Siri, Shortcuts, the watch

    /// Who waits for the Mac to say its sessions anew.
    private var sessionWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    /// Connected again for them already: a connection the app left behind
    /// may be found dead first.
    private var errandReconnected = false
    /// What was just sent, until the Mac refuses it or its agent moves on.
    private var answerWaiter: (id: UUID, session: SessionID, digest: String, told: CheckedContinuation<Void, Error>)?
    /// How long the Mac may take to be reached. iOS gives an app it woke for
    /// this about half a minute.
    private static let errandTimeout: Duration = .seconds(12)
    /// How soon the Mac refuses what an agent no longer takes. It says
    /// nothing of what it typed but the agent's next state.
    private static let refusalTimeout: Duration = .seconds(2)

    /// The sessions of the Mac on screen as they are now.
    private func sessionsNow() async throws -> [SessionInfo] {
        guard let pairing else { throw AgentErrand.Failure.notPaired }
        guard ProStore.shared.isPro else { throw AgentErrand.Failure.needsPro }
        if status == .connected, sessionsFresh { return sessions }
        let id = UUID()
        try await withCheckedThrowingContinuation { waiter in
            sessionWaiters[id] = waiter
            askForSessions()
            Task {
                try? await Task.sleep(for: Self.errandTimeout)
                sessionWaiters.removeValue(forKey: id)?.resume(throwing: AgentErrand.Failure.unreachable(pairing.name))
            }
        }
        return sessions
    }

    /// Keeps iOS from putting the app to sleep before `work` is over.
    private func awake<T>(_ work: () async throws -> T) async rethrows -> T {
        let task = UIApplication.shared.beginBackgroundTask(withName: "Errand")
        defer { UIApplication.shared.endBackgroundTask(task) }
        return try await work()
    }

    /// The agents, first those that wait.
    func agentsNow() async throws -> [AgentCard] { try await awake { AgentCard.cards(of: try await sessionsNow()) } }

    /// Sends an agent an answer or its next instruction. With `digest`, only
    /// while it is in the state that names; without, while the session is
    /// still the one of that name.
    func send(_ text: String, to session: SessionID, digest: String? = nil, named name: String? = nil) async throws {
        try await awake {
            guard let info = try await sessionsNow().first(where: { $0.id == session }), name == nil || info.displayName == name else { throw AgentErrand.Failure.ended }
            guard let state = info.state, let card = AgentCard(info), let now = card.digest, digest == nil || digest == now else { throw AgentErrand.Failure.movedOn }
            let text = try card.answer(text).get()
            try await withCheckedThrowingContinuation { told in
                // One at a time: one before it was not refused so far.
                answerWaiter?.told.resume()
                let id = UUID()
                answerWaiter = (id, session, now, told)
                connection?.send(.answer(session: session, to: state, text: text))
                Task {
                    try? await Task.sleep(for: Self.refusalTimeout)
                    if answerWaiter?.id == id { answerTold(nil) }
                }
            }
        }
    }

    private func answerTold(_ failure: AgentErrand.Failure?) {
        guard let waiter = answerWaiter else { return }
        answerWaiter = nil
        if let failure { waiter.told.resume(throwing: failure) } else { waiter.told.resume() }
    }

    /// The Mac said its sessions: those who asked go on.
    private func errandsHeard() {
        errandReconnected = false
        let waiters = sessionWaiters.values
        sessionWaiters = [:]
        for waiter in waiters { waiter.resume() }
        if let waiter = answerWaiter, session(waiter.session)?.state.map(PushNotice.digest) != waiter.digest { answerTold(nil) }
    }

    /// The connection closed: tried again once, then given up.
    private func errandsLost() {
        if answerWaiter != nil { answerTold(.unreachable(pairing?.name ?? "The Mac")) }
        guard !sessionWaiters.isEmpty else { return }
        if !errandReconnected, pairing != nil {
            errandReconnected = true
            connect()
            return
        }
        errandReconnected = false
        let waiters = sessionWaiters.values
        sessionWaiters = [:]
        for waiter in waiters { waiter.resume(throwing: AgentErrand.Failure.unreachable(pairing?.name ?? "The Mac")) }
    }

    /// Shows the agent that waits, or the list when none does.
    func openWaiting() async {
        guard let pairing else { return }
        guard ProStore.shared.isPro else { return ProStore.shared.offer(from: .outside) }
        if !entered { enter(pairing) }
        tab = "sessions"
        guard let first = try? await agentsNow().first, first.kind.isWaiting else {
            path = []
            return
        }
        path = [.session(first.session)]
    }

    /// Goes to a paired Mac; false, said, when it is no longer paired.
    private func show(mac: String) -> Bool {
        guard let host = hosts.first(where: { $0.id == mac }) else {
            message = PushWords.macForgotten
            return false
        }
        if host.id != pairing?.id || !entered { enter(host) }
        return true
    }
    /// Replies given while the connection was gone, sent once it is back.
    private var pendingAnswers: [(session: SessionID, state: AgentState, text: String)] = []
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    let notifications = AgentNotifications.shared

    // MARK: Notices from the Mac (#66, decided 2026-11-19)

    /// What the Mac told of and nobody has handled yet, by number: kept
    /// while it may still be shown as a notification (`alerted`).
    private var noticesTold: [UInt64: Notice] = [:]

    /// The Inbox of a release before 0.16.0, whose file held what agents
    /// said: gone with it.
    private static func inboxKey(_ mac: String) -> String { "inbox-\(mac)" }

    /// What the Mac told: seen at once when its session is on screen. A
    /// notification only once the host says its time has come (`alerted`).
    private func told(_ notice: Notice) {
        guard notice.handled == nil, notice.alerts else { return }
        noticesTold[notice.id] = notice
        if active, let session = notice.session, session == openSessionID { sawNotice(of: session) }
    }

    /// Time to show it as a notification, at the same moment as the Mac:
    /// unless it was handled, or its session is on screen.
    private func alerted(_ id: UInt64, _ notice: Notice?) {
        guard let mac = pairing?.id, let notice = notice ?? noticesTold[id], notifyAgents else { return }
        if active, let session = notice.session, session == openSessionID { return sawNotice(of: session) }
        notifications.post(notice, mac: mac, macName: pairing?.name ?? "the Mac")
    }

    /// Handled, here or on another device: gone from Notification Center.
    private func noticeHandled(_ id: UInt64) {
        noticesTold[id] = nil
        if let mac = pairing?.id { notifications.remove(mac: mac, notices: [id]) }
    }

    /// Dismissed here, from a notification: handled on every device.
    func dismissNotice(_ id: UInt64, onMac mac: String) {
        guard mac == pairing?.id else { return }
        noticesTold[id] = nil
        if status == .connected, let connection {
            connection.send(.handleNotice(id: id, how: .dismissed))
        } else {
            pendingDismissals[mac, default: []].append(id)
        }
    }

    /// Dismissals made while the connection was gone, sent once it is back,
    /// by Mac: a notice's number is its Mac's, and another Mac's of the same
    /// number is another notice (#284).
    private var pendingDismissals: [String: [UInt64]] = [:]

    // MARK: The Live Activity (#24)

    /// Whether to show it at all: a switch in the Settings tab.
    @Published var showsLiveActivity: Bool = UserDefaults.standard.object(forKey: "showsLiveActivity") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showsLiveActivity, forKey: "showsLiveActivity")
            updateLiveActivity()
        }
    }
    /// Whether iOS lets the app show Live Activities, as it last said: the
    /// switch shows off while it does not (#212).
    @Published private(set) var liveActivitiesAllowed = ActivityAuthorizationInfo().areActivitiesEnabled
    // periphery:ignore - kept with the other watches of the app
    private var activityAllowedWatch: Task<Void, Never>?
    private var liveActivity: Activity<AgentsActivityAttributes>? = PhoneModel.shownActivity
    /// Its push token, and the one that starts one, as iOS gave them: sent
    /// to the Mac, which keeps the activity true while the app is asleep
    /// (#168). The released build only: the development one has no push.
    private var activityToken: String?
    private var activityStartToken: String?
    private var activityWatch: Task<Void, Never>?
    /// Since when nothing has worked or waited here; nil while something does.
    private var activityIdleSince: Date?
    private var activityIdleCheck: Task<Void, Never>?
    private var activityStartWatch: Task<Void, Never>?

    private static var activityPushes: Bool { AppChannel.current == .release }

    /// Shown while an agent works or waits, whether someone is at the Mac
    /// or not (#168); updated here while connected, and by the Mac through
    /// Apple while the app is asleep. Left showing "done" when every agent
    /// is done; ended at once when switched off.
    /// iOS turned Live Activities on or off for the app, in its Settings.
    private func liveActivityAllowedChanged(_ allowed: Bool) {
        guard allowed != liveActivitiesAllowed else { return }
        liveActivitiesAllowed = allowed
        updateLiveActivity()
    }

    func updateLiveActivity() {
        takeUpShownActivity()
        let enabled = showsLiveActivity && ActivityAuthorizationInfo().areActivitiesEnabled
        watchActivityStart(enabled)
        // Not connected, nothing is known here: what was shown stays, and
        // goes out of date by itself.
        guard status == .connected || !enabled else { return }
        let state = AgentsStatus.of(sessions: sessions, failures: failures)
        // Kept between turns, only updated (#180): ended once nothing has
        // worked or waited for `LiveActivityRule.keptIdle`.
        if state.isActive {
            activityIdleSince = nil
        } else if activityIdleSince == nil {
            activityIdleSince = Date()
            activityIdleCheck?.cancel()
            activityIdleCheck = Task { [weak self] in
                try? await Task.sleep(for: .seconds(LiveActivityRule.keptIdle + 1))
                guard !Task.isCancelled else { return }
                await MainActor.run { self?.updateLiveActivity() }
            }
        }
        let decision = LiveActivityRule.decide(enabled: enabled, status: state, idleSince: activityIdleSince)
        // Nothing is started for a state with nothing in it.
        if decision == .show, !state.isActive, liveActivity == nil { return }
        // Without push nothing keeps it true once the app sleeps.
        let content = ActivityContent(state: state, staleDate: Self.activityPushes ? nil : Date().addingTimeInterval(10 * 60))
        if decision == .show {
            if let liveActivity {
                Task { await liveActivity.update(content) }
            } else {
                liveActivity = try? Activity.request(
                    attributes: AgentsActivityAttributes(mac: pairing?.name ?? "the Mac"), content: content, pushType: Self.activityPushes ? .token : nil)
                watchActivityToken()
            }
        } else if let activity = liveActivity {
            liveActivity = nil
            activityToken = nil
            sendActivityTokens()
            // Done is true and stays true; anything else could go stale.
            Task { await activity.end(content, dismissalPolicy: decision == .endShowingDone ? .default : .immediate) }
        }
    }

    /// The activity iOS shows, not one that ended or was dismissed.
    private static var shownActivity: Activity<AgentsActivityAttributes>? {
        Activity<AgentsActivityAttributes>.activities.first { $0.activityState == .active || $0.activityState == .stale }
    }

    /// The Mac ends an activity and starts the next one through Apple
    /// while the app sleeps (#194): one that ended is let go, so that a new
    /// one is asked for rather than an ended one updated, and one the Mac
    /// started is taken up, its token watched and given to the Mac,
    /// rather than a second one asked for.
    private func takeUpShownActivity() {
        if let liveActivity, liveActivity.activityState == .active || liveActivity.activityState == .stale { return }
        let shown = Self.shownActivity
        guard shown?.id != liveActivity?.id else { return }
        liveActivity = shown
        activityToken = nil
        if shown != nil {
            watchActivityToken()
        } else {
            activityWatch?.cancel()
            activityWatch = nil
            sendActivityTokens()
        }
    }

    private func watchActivityToken() {
        activityWatch?.cancel()
        guard Self.activityPushes, let activity = liveActivity else { return }
        activityWatch = Task { [weak self] in
            for await data in activity.pushTokenUpdates {
                let token = data.map { String(format: "%02x", $0) }.joined()
                await MainActor.run {
                    self?.activityToken = token
                    self?.sendActivityTokens()
                }
            }
        }
    }

    /// The token that lets the Mac start an activity while the app is
    /// asleep (iOS 17.2).
    private func watchActivityStart(_ enabled: Bool) {
        guard Self.activityPushes else { return }
        guard enabled else {
            activityStartWatch?.cancel()
            activityStartWatch = nil
            if activityStartToken != nil {
                activityStartToken = nil
                sendActivityTokens()
            }
            return
        }
        guard activityStartWatch == nil, #available(iOS 17.2, *) else { return }
        activityStartWatch = Task { [weak self] in
            for await data in Activity<AgentsActivityAttributes>.pushToStartTokenUpdates {
                let token = data.map { String(format: "%02x", $0) }.joined()
                await MainActor.run {
                    self?.activityStartToken = token
                    self?.sendActivityTokens()
                }
            }
        }
    }

    /// To the Mac, once it keeps this iPhone told through Apple.
    /// What the widgets were last given.
    private var widgetSnapshot: WidgetSnapshot?

    /// Gives the widgets what the Mac says now, when it says something else,
    /// and as the app is left, so that their time is the last one known.
    /// Pro was bought, or ran out.
    func proChanged() { updateWidgets(leaving: true) }

    private func updateWidgets(leaving: Bool = false) {
        guard status == .connected, sessionsKnown, let pairing else { return }
        guard ProStore.shared.isPro else {
            watchCards = nil
            WatchLink.shared.tell(.failed(.needsPro))
            let locked = WidgetSnapshot.locked(macID: pairing.id, mac: pairing.name, at: Date())
            if !locked.says(theSameAs: widgetSnapshot) { keepForWidgets(locked) }
            return
        }
        let cards = AgentCard.cards(of: sessions)
        if cards != watchCards {
            watchCards = cards
            WatchLink.shared.tell(.agents(WatchAgents(mac: pairing.name, cards: cards, at: Date())))
        }
        let accounts = WidgetSnapshot.accounts(known: accountUsage, sessions: sessions, name: agentName)
        let snapshot = WidgetSnapshot(
            macID: pairing.id, mac: pairing.name, agents: AgentsStatus.of(sessions: sessions, failures: failures), accounts: accounts, at: Date())
        guard leaving || !snapshot.says(theSameAs: widgetSnapshot) else { return }
        keepForWidgets(snapshot)
    }

    /// The agents as the watch was last told of them.
    private var watchCards: [AgentCard]?

    private func keepForWidgets(_ snapshot: WidgetSnapshot?) {
        if snapshot == nil {
            watchCards = nil
            WatchLink.shared.tell(.failed(.notPaired))
        }
        widgetSnapshot = snapshot
        WidgetStore.save(snapshot)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// The Live Activity is of the Mac on screen, by its name (#282): one
    /// that is left, switched from or forgotten, ends, and is told to stop
    /// sending it states and starting it, while it can still be told.
    private func leaveLiveActivity() {
        if Self.activityPushes, status == .connected { connection?.send(.liveActivity(token: nil, startToken: nil)) }
        activityToken = nil
        guard let activity = liveActivity ?? Self.shownActivity else { return }
        liveActivity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private func sendActivityTokens() {
        guard Self.activityPushes, status == .connected, hostPushState == .on else { return }
        connection?.send(.liveActivity(token: activityToken, startToken: activityStartToken))
    }

    /// The Live Activity was touched: the session that waits, or the list.
    func openFromLink(_ url: URL) -> Bool {
        if url.host == "pro" {
            ProStore.shared.offer(from: .outside)
            return true
        }
        guard url.host == "session" else { return false }
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value.flatMap(UInt32.init)
        tab = "sessions"
        if let id, sessions.contains(where: { $0.id == id }) { path = [.session(id)] }
        return true
    }

    /// An agent's name as the Mac lists it, its id when it is not listed.
    func agentName(_ id: String) -> String { agents.first { $0.id == id }?.name ?? (id == "shell" ? "Shell" : id) }

    /// A reply to an agent where it was told of: typed into its session by
    /// the host only while the agent still asks what it answers.
    func answer(session: SessionID, to state: AgentState, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Not on a connection iOS may have held while the app was away:
        // after the list is said again, which proves it alive (#276).
        if status == .connected, sessionsFresh, let connection {
            connection.send(.answer(session: session, to: state, text: text))
        } else {
            pendingAnswers.append((session, state, text))
            askForSessions()
        }
    }

    /// The app left the front: iOS lets it run a little longer, during
    /// which the connection lives. The Mac is told, and tells this iPhone
    /// through Apple from now on, as it does while the app sleeps (#190):
    /// a suspended app's connection may stay open, and what is sent over
    /// it is not seen until the app is in front again.
    func enteredBackground() {
        updateWidgets(leaving: true)
        active = false
        // What it lists may be old by the time a notification is answered.
        sessionsFresh = false
        if status == .connected { connection?.send(.deviceInBackground(true)) }
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Agents") { [weak self] in
            guard let self else { return }
            UIApplication.shared.endBackgroundTask(self.backgroundTask)
            self.backgroundTask = .invalid
        }
    }
    private static let fontSizeKey = "terminalFontSize"
    private static let currentHostKey = "currentHost"
    static let fontSizes: ClosedRange<Double> = 9...18

    init() {
        let saved = UserDefaults.standard.double(forKey: Self.fontSizeKey)
        fontSize = Self.fontSizes.contains(saved) ? saved : 12
        hosts = PairingStore.shared.load()
        let last = UserDefaults.standard.string(forKey: Self.currentHostKey)
        pairing = hosts.first { $0.id == last } ?? hosts.first
        for host in hosts { PrivateFiles.remove(Self.inboxKey(host.id)) }
        notifications.model = self
        checkNotificationAsk()
        readNotificationPermission()
        pushTokenWatch = PushToken.shared.$token.receive(on: DispatchQueue.main).sink { [weak self] token in
            self?.deviceToken = token
            self?.updatePush()
        }
        #if DEBUG
        // For trying the notification service extension in a simulator,
        // where there is no relay (#66): "<mac>|<name>|<key in base64>".
        if let test = ProcessInfo.processInfo.environment["AGENTTERM_PUSH_TEST_KEY"]?.split(separator: "|"), test.count == 3,
            let key = Data(base64Encoded: String(test[2]))
        {
            PushKeys.save(PushKeys.Saved(key: key, macName: String(test[1])), mac: String(test[0]))
        }
        #endif
        pushFailureWatch = PushToken.shared.$failure.receive(on: DispatchQueue.main).sink { [weak self] failure in
            if let failure { self?.pushProblem = PushWords.tokenRefused(failure) }
        }
        activityAllowedWatch = Task { [weak self] in
            for await allowed in ActivityAuthorizationInfo().activityEnablementUpdates {
                self?.liveActivityAllowedChanged(allowed)
            }
        }
        if pairing != nil { connect() }
    }

    // MARK: Derived state

    var installedAgents: [AgentInfo] { agents.filter(\.isInstalled) }

    // MARK: Arranging sessions

    /// What a folder's section lists, as the Mac's strip holds it (#127):
    /// each agent in the order chosen, pinned ones first, its own shells
    /// under it; then the user's shells, under a heading of their own.
    enum SessionItem: Identifiable {
        case session(SessionInfo)
        /// The heading of an agent's own shells, under it.
        case part(agent: SessionID, title: String)
        /// The heading of the user's own shells, with how many there are,
        /// as the Mac's tab of them says it.
        case heading(folder: String, count: Int)
        /// A shell an agent opened, under it.
        case shell(SessionInfo)
        /// A shell of the user's, under the Shells heading.
        case userShell(SessionInfo)

        var id: String {
            switch self {
            case .session(let session): return session.layoutID
            case .part(let agent, let title): return "p:\(agent):\(title)"
            case .heading(let folder, _): return "h:\(folder)"
            case .shell(let shell), .userShell(let shell): return "s:" + shell.layoutID
            }
        }
    }

    /// Whether a session is a shell an agent opened that still runs: shown
    /// under its agent, as on the Mac, not on its own.
    private func isCompanion(_ session: SessionInfo) -> Bool {
        // An agent's session only: one an agent typed in a shell opened is
        // the user's (#129), as on the Mac.
        session.openedBy.map { agent in sessions.contains { $0.id == agent && $0.agent != nil } } ?? false
    }

    /// An agent's own shells, in the order of the tabs.
    func shells(of agent: SessionID) -> [SessionInfo] {
        // An agent's session only: what an agent typed in a shell opened is
        // the user's (#129), listed so, as on the Mac.
        guard sessions.contains(where: { $0.id == agent && $0.agent != nil }) else { return [] }
        let order = Dictionary(sessionLayout.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return sessions.filter { $0.openedBy == agent }.sorted { (order[$0.layoutID] ?? .max, $0.id) < (order[$1.layoutID] ?? .max, $1.id) }
    }

    private func shellItems(of agent: SessionInfo) -> [SessionItem] {
        let own = shells(of: agent.id)
        return own.isEmpty ? [] : [.part(agent: agent.id, title: ShellsTab.title)] + own.map(SessionItem.shell)
    }

    func items(for group: FolderGroup) -> [SessionItem] {
        let own = Dictionary(group.sessions.map { ($0.layoutID, $0) }, uniquingKeysWith: { $1 })
        var items: [SessionItem] = []
        // The agents, in the order of the Mac's strip, each with its own.
        var listed: Set<String> = []
        for id in sessionLayout.order {
            guard let session = own[id], session.agent != nil, !isCompanion(session) else { continue }
            listed.insert(id)
            items.append(.session(session))
            items += shellItems(of: session)
        }
        // Agents the arrangement has not heard of yet.
        for session in group.sessions where session.agent != nil && !listed.contains(session.layoutID) && !isCompanion(session) {
            items.append(.session(session))
            items += shellItems(of: session)
        }
        let folder = group.path ?? ""
        // The user's shells of the folder, under one heading.
        let shells = group.sessions.filter { $0.agent == nil && !isCompanion($0) }
        if !shells.isEmpty { items += [.heading(folder: folder, count: shells.count)] + shells.map(SessionItem.userShell) }
        return items
    }

    /// Moves an agent's session one place up (-1) or down (+1) among those
    /// its folder shows.
    func move(_ session: SessionInfo, by offset: Int, in group: FolderGroup) {
        let shown = items(for: group).compactMap { item -> String? in
            if case .session(let info) = item { return info.layoutID } else { return nil }
        }
        guard let index = shown.firstIndex(of: session.layoutID), shown.indices.contains(index + offset) else { return }
        if offset < 0 {
            sessionLayout.move(session.layoutID, before: shown[index + offset])
        } else {
            sessionLayout.move(session.layoutID, after: shown[index + offset])
        }
    }

    func canMove(_ session: SessionInfo, by offset: Int, in group: FolderGroup) -> Bool {
        let shown = items(for: group).compactMap { item -> String? in
            if case .session(let info) = item { return info.layoutID } else { return nil }
        }
        guard let index = shown.firstIndex(of: session.layoutID) else { return false }
        return shown.indices.contains(index + offset)
    }

    /// The arrangement belongs to the Mac, which keeps it and sends it.
    private func resetSessionLayout() {
        sessionsKnown = false
        layoutKnown = false
        sessionLayout = TabLayout()
    }

    /// Brings the arrangement up to date with the sessions that run. Only
    /// the agents' sessions, the ones with a tab of their own: the Mac's
    /// window has tabs of its own in there, for shells.
    private func syncSessionLayout() {
        guard sessionsKnown, layoutKnown else { return }
        var layout = sessionLayout
        layout.sync(with: SessionInfo.withTabs(sessions).map(\.layoutID), owns: SessionInfo.isLayoutID)
        sessionLayout = layout
    }

    var groups: [FolderGroup] {
        var result = folders.map { folder in
            FolderGroup(path: folder, sessions: sessions.filter { $0.cwd == folder })
        }
        // Sessions started outside the listed folders still need a home.
        let known = Set(folders)
        let loose = Dictionary(grouping: sessions.filter { !known.contains($0.cwd) }, by: \.cwd)
        result += loose.keys.sorted().map { FolderGroup(path: $0, sessions: loose[$0] ?? []) }
        if result.isEmpty { result = [FolderGroup(path: nil, sessions: [])] }
        return result
    }

    func session(_ id: SessionID) -> SessionInfo? { sessions.first { $0.id == id } }

    // MARK: What was written for a session and not sent yet

    /// Kept on the phone, per Mac and session, so that leaving the terminal
    /// or closing the app does not lose a message half written. Not
    /// published: the field that shows it holds the text while it is typed.
    private var composeDrafts: [String: String] =
        PrivateFiles.read(PhoneModel.composeDraftsKey).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    private static let composeDraftsKey = "composeDrafts"

    /// In a file of the app's own, not its preferences (#287).
    private func saveComposeDrafts() {
        if let data = try? JSONEncoder().encode(composeDrafts) { PrivateFiles.write(data, as: Self.composeDraftsKey) }
    }

    /// Session numbers start over when the Mac's host is restarted, so the
    /// time the session began is part of what names it.
    private func composeDraftKey(for id: SessionID) -> String? {
        guard let pairing, let session = session(id) else { return nil }
        return "\(pairing.id)/\(id)/\(Int(session.createdAt.timeIntervalSince1970))"
    }

    func composeDraft(for id: SessionID) -> String {
        composeDraftKey(for: id).flatMap { composeDrafts[$0] } ?? ""
    }

    func setComposeDraft(_ text: String, for id: SessionID) {
        guard let key = composeDraftKey(for: id), composeDrafts[key] != (text.isEmpty ? nil : text) else { return }
        composeDrafts[key] = text.isEmpty ? nil : text
        saveComposeDrafts()
    }

    /// Drops what was written for sessions of this Mac that have ended.
    private func pruneComposeDrafts(of host: String, keeping sessions: [SessionInfo]) {
        let kept = Set(sessions.map { "\(host)/\($0.id)/\(Int($0.createdAt.timeIntervalSince1970))" })
        let before = composeDrafts.count
        // Also what belonged to a Mac that is no longer paired under that name.
        let paired = Set(hosts.map(\.id))
        composeDrafts = composeDrafts.filter { draft in
            guard let owner = draft.key.split(separator: "/").first.map(String.init), paired.contains(owner) else { return false }
            return owner != host || kept.contains(draft.key)
        }
        if composeDrafts.count != before { saveComposeDrafts() }
    }

    /// What is written in answer to what an agent asks (#232), apart from
    /// the prompt: for that session and that question only, gone when the
    /// agent asks something else or nothing. In memory, as the question
    /// lasts only while the agent waits.
    private var answerDrafts: [String: (state: AgentState, text: String)] = [:]

    func answerDraft(for id: SessionID, to state: AgentState) -> String {
        composeDraftKey(for: id).flatMap { answerDrafts[$0] }.flatMap { $0.state == state ? $0.text : nil } ?? ""
    }

    func setAnswerDraft(_ text: String, for id: SessionID, to state: AgentState) {
        guard let key = composeDraftKey(for: id) else { return }
        if text.isEmpty { answerDrafts[key] = nil } else { answerDrafts[key] = (state: state, text: text) }
    }

    /// The session whose terminal is on screen, if one is on top.
    var openSessionID: SessionID? {
        if case .session(let id)? = path.last { return id }
        return nil
    }

    func agentID(for session: SessionInfo) -> String {
        session.agent ?? session.typedAgent ?? "shell"
    }

    // MARK: Pairing

    /// A pairing link opened from elsewhere, waiting for the user to say
    /// yes (#279): a page or another app can open one, and pairing sends
    /// this device's name to the host it names.
    @Published var pairingAsked: PairingInfo?

    /// A link from outside the app: asked first.
    func askToPair(with url: URL) {
        guard let info = PairingInfo(url: url) else { return pair(with: url, via: .link) }
        pairingAsked = info
    }

    /// The link that was asked about, said yes to.
    func pairAsked() {
        guard let info = pairingAsked else { return }
        pairingAsked = nil
        pair(with: info, via: .link)
    }

    /// A code scanned in the pairing screen, or a link from elsewhere.
    func pair(with url: URL, via way: TelemetryEvent.PairingWay = .scan) {
        guard let info = PairingInfo(url: url) else {
            Telemetry.shared.record(.pairingFailed(reason: .notACode))
            message = "That is not an AgentTerm pairing code. Show a new one on the Mac and try again."
            return
        }
        pair(with: info, via: way)
    }

    /// Whether the pairing under way was already counted as failed, so that
    /// the connection closing after the Mac's refusal is not counted again.
    private var pairingFailureCounted = false
    /// The Mac last said not to know this device, until another answers.
    private var saidUnknown: String?

    /// Opens the pairing screen for one more Mac, or the offer of Pro.
    func pairAnother() {
        if ProStore.shared.isPro || hosts.isEmpty { showPairSheet = true } else { ProStore.shared.offer(from: .secondMac) }
    }

    private func pair(with info: PairingInfo, via way: TelemetryEvent.PairingWay) {
        guard ProPlan.mayPair(info.name, with: hosts.map(\.name), isPro: ProStore.shared.isPro) else {
            showPairSheet = false
            return ProStore.shared.offer(from: .secondMac)
        }
        Telemetry.shared.record(.pairingStarted(via: way))
        pairingFailureCounted = false
        // Another Mac comes on screen once paired (#282).
        leaveLiveActivity()
        disconnect()
        message = nil
        pendingPairing = info
        isPairing = true
        // The code is only good for getting a token of our own, once.
        open(host: info.host, port: info.port, credential: .pairingCode(info.code), way: info.way)
    }

    func pair(withText text: String) {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            Telemetry.shared.record(.pairingFailed(reason: .notACode))
            message = "That is not an AgentTerm pairing code."
            return
        }
        pair(with: url, via: .pasted)
    }

    /// Shows another paired Mac. The connection moves with it.
    func select(_ host: SavedHost) {
        guard host.id != pairing?.id else { return }
        leaveLiveActivity()
        disconnect()
        clearHostState()
        setCurrent(host)
        connect()
    }

    /// True once a Mac was picked from the list of Macs: the tabs then show
    /// that Mac. The app opens on the list, so which Mac is on screen is
    /// always something the user chose.
    @Published private(set) var entered = false

    /// Picks a Mac from the list and goes into its tabs.
    func enter(_ host: SavedHost) {
        select(host)
        if connection == nil { connect() }
        path = []
        tab = "sessions"
        entered = true
    }

    /// Back to the list of Macs. The Mac that was on screen stays connected
    /// until another is picked, so coming back to it is instant.
    func showMacs() {
        entered = false
    }

    /// Forgets the Mac on screen and goes back to the list of Macs.
    func forgetMac() {
        if let pairing { forget(pairing) }
    }

    /// Forgets a paired Mac: its token is thrown away, and pairing again is
    /// the only way back to it.
    func forget(_ host: SavedHost) {
        let wasCurrent = host.id == pairing?.id
        // Its pushes would no longer open: the Mac is asked to stop them,
        // the one connected over its connection, another over one of its
        // own for the purpose; one that cannot be reached is said (#283).
        if wasCurrent, status == .connected { connection?.send(.pushUnregister) } else { tellToStopPushes(host) }
        PushKeys.delete(mac: host.id)
        if (widgetSnapshot ?? WidgetStore.load())?.macID == host.id { keepForWidgets(nil) }
        PrivateFiles.remove(Self.inboxKey(host.id))
        hosts.removeAll { $0.id == host.id }
        PairingStore.shared.save(hosts)
        pruneComposeDrafts(of: host.id, keeping: [])
        guard wasCurrent else { return }
        leaveLiveActivity()
        disconnect()
        clearHostState()
        pendingPairing = nil
        isPairing = false
        entered = false
        setCurrent(hosts.first)
        if pairing != nil { connect() }
    }

    /// Connections opened only to tell a forgotten Mac to stop its pushes.
    private var farewells: [String: AgentTermConnection] = [:]

    /// Connects to a Mac that is not on screen, with its token, only to ask
    /// it to stop its pushes to this iPhone (#283); said when it cannot be
    /// reached in a few seconds.
    private func tellToStopPushes(_ host: SavedHost) {
        let connection = AgentTermConnection(
            host: host.host, port: host.port, credential: .token(host.token), clientName: UIDevice.current.name,
            kind: UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone, security: .init(way: host.way))
        farewells[host.id] = connection
        connection.onMessage = { [weak self, weak connection] message in
            MainActor.assumeIsolated {
                guard case .welcome = message, let self, let connection, self.farewells[host.id] === connection else { return }
                connection.send(.pushUnregister)
                self.farewells[host.id] = nil
                // Time for it to go before the connection closes.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { connection.close() }
            }
        }
        connection.connect()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, let left = self.farewells[host.id], left === connection else { return }
            self.farewells[host.id] = nil
            left.close()
            self.message = PushWords.notToldToStop(host.name)
        }
    }

    private func setCurrent(_ host: SavedHost?) {
        pairing = host
        resetSessionLayout()
        UserDefaults.standard.set(host?.id, forKey: Self.currentHostKey)
    }

    /// What was shown belongs to the Mac that is being left.
    private func clearHostState() {
        // What was kept to send to the Mac left, or of it, is not the next
        // one's (#284): answers and opens wait for that Mac's sessions.
        pendingAnswers = []
        pendingPushAnswers = []
        pendingOpen = nil
        noticesTold = [:]
        keepAwake = nil
        startAtLogin = nil
        keepAwakeOptions = KeepAwakeOptions()
        hostVersion = 0
        hostMatch = .same
        failures = []
        sessions = []
        folders = []
        agents = []
        agentsLoaded = false
        accountUsage = [:]
        listing = nil
    }

    // MARK: Connection

    /// The list of sessions, said again by the Mac: asked of a connection
    /// that is up, or said on connecting (#276).
    private func askForSessions() {
        if status == .connected, let connection {
            connection.send(.list)
            connection.check()
        } else {
            reachMac()
        }
    }

    /// Connects to the Mac on screen, or makes sure its connection is alive,
    /// without saying the app is in front: an answer from a notification
    /// is given from the background, and the Mac goes on telling this
    /// iPhone through Apple (#278).
    func reachMac() {
        if pairing != nil, connection == nil {
            connect()
        } else {
            connection?.check()
        }
    }

    /// Called when the app comes to the front.
    func resume() {
        active = true
        // Changed in the iPhone's Settings while the app was away.
        liveActivityAllowedChanged(ActivityAuthorizationInfo().areActivitiesEnabled)
        readNotificationPermission()
        if status == .connected { connection?.send(.deviceInBackground(false)) }
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        if pairing != nil, connection == nil {
            connect()
        } else {
            // The connection the app left behind may have died while it
            // was away. Ask, so a dead one is replaced within seconds.
            connection?.check()
        }
    }

    func retry() {
        if connection == nil { connect() }
    }

    private func connect() {
        guard let pairing else { return }
        open(host: pairing.host, port: pairing.port, credential: .token(pairing.token), way: pairing.way)
    }

    private func open(host: String, port: UInt16, credential: AgentTermConnection.Credential, way: RemoteWay?) {
        status = .connecting
        let connection = AgentTermConnection(
            host: host, port: port, credential: credential, clientName: UIDevice.current.name,
            kind: UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone, security: .init(way: way))
        self.connection = connection
        connection.onState = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connection === connection else { return }
                self.connectionChanged(state)
            }
        }
        connection.onMessage = { [weak self, weak connection] message in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connection === connection else { return }
                self.handle(message)
            }
        }
        connection.onOutput = { [weak self] session, data in
            MainActor.assumeIsolated {
                guard let controller = self?.controller, controller.session == session else { return }
                controller.feed(data)
            }
        }
        connection.connect()
    }

    private func disconnect() {
        connection?.close()
        connection = nil
        controller = nil
        foreignSize = nil
        path = []
        showsFolderPicker = false
        status = .offline(nil)
    }

    private func connectionChanged(_ state: AgentTermConnection.State) {
        switch state {
        case .connecting:
            break
        case .connected:
            // Wait for `welcome`: a wrong token is only known after that.
            break
        case .closed(let reason):
            connection = nil
            sessionsFresh = false
            openCreatedSession = false
            replaying = nil
            status = .offline(reason)
            if isPairing {
                // Pairing did not work out: the Mac refused the code, or
                // could not be reached at all.
                isPairing = false
                let way = pendingPairing?.way ?? .tailscale
                pendingPairing = nil
                if !pairingFailureCounted { Telemetry.shared.record(.pairingFailed(reason: .unreachable)) }
                pairingFailureCounted = false
                if message == nil {
                    message = "Could not reach the Mac. \(way.advice(device: "this \(ThisDevice.name)", mac: "the Mac"))"
                }
                // Back to the Mac that was on screen before, if there was one.
                if pairing != nil { connect() }
            } else {
                errandsLost()
                if connection == nil { scheduleRetry() }
            }
        }
    }

    /// Keeps trying while the app is in front, so walking back into coverage
    /// reconnects without a tap.
    private func scheduleRetry() {
        guard !retryScheduled, pairing != nil else { return }
        retryScheduled = true
        // At once the first time, since most drops are over as soon as they
        // are noticed; then every few seconds while the Mac stays out of reach.
        let delay: TimeInterval = failedAttempts == 0 ? 0.5 : 3
        failedAttempts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.retryScheduled = false
            if self.connection == nil, self.pairing != nil, UIApplication.shared.applicationState == .active {
                self.connect()
            }
        }
    }

    private func handle(_ message: ServerMessage) {
        #if DEBUG
        TouchLog.received(message)
        #endif
        // While pairing, the host asked is not the Mac on screen: only its
        // answer to the code is taken, nothing it says of sessions, folders
        // or the Mac on screen's notices (#279).
        if isPairing {
            switch message {
            case .paired, .error: break
            default: return
            }
        }
        switch message {
        case .welcome(let version, _, _, _):
            hostMatch = ProtocolMatch(host: version)
            saidUnknown = nil
            if hostMatch != .same { Telemetry.shared.record(.versionMismatch(hostIsOlder: hostMatch == .hostOlder)) }
            status = .connected
            // In front or in the background, from the start (#190).
            connection?.send(.deviceInBackground(!active))
            if let mac = pairing?.id {
                for id in pendingDismissals[mac] ?? [] { connection?.send(.handleNotice(id: id, how: .dismissed)) }
                pendingDismissals[mac] = nil
            }
            pushAsked = false
            hostPushState = nil
            for answer in pendingAnswers { connection?.send(.answer(session: answer.session, to: answer.state, text: answer.text)) }
            pendingAnswers.removeAll()
            failedAttempts = 0
            reattachAfterConnect = true
            connection?.send(.agents(refresh: false))
            hostVersion = version
        case .sessions(let list):
            sessions = list
            sessionsKnown = true
            // Back after a while away: what was handled meanwhile goes from
            // Notification Center.
            if !sessionsFresh, let mac = pairing?.id {
                notifications.remove(mac: mac) { PushNotice.isOver(session: $0, digest: $1, sessions: list) }
            }
            sessionsFresh = true
            updateLiveActivity()
            updateWidgets()
            errandsHeard()
            if !pendingPushAnswers.isEmpty { sendPushAnswers() }
            for answer in pendingAnswers { connection?.send(.answer(session: answer.session, to: answer.state, text: answer.text)) }
            pendingAnswers.removeAll()
            if let pendingOpen { openNotified(pendingOpen) }
            openPendingHandoff()
            if let pairing { pruneComposeDrafts(of: pairing.id, keeping: list) }
            syncSessionLayout()
            if let open = openSessionID, !list.contains(where: { $0.id == open }) {
                // The session ended: back to the screen it was opened from.
                path.removeLast()
                controller = nil
                foreignSize = nil
            } else if let open = openSessionID, active {
                // Done or asking while its terminal is on screen: seen (#67).
                sawNotice(of: open)
            }
            if reattachAfterConnect {
                reattachAfterConnect = false
                // The connection was lost while a terminal was on screen.
                if let open = openSessionID {
                    if let controller, controller.session == open, let have = controller.position, hostVersion >= 6 {
                        // The terminal is still here with all it was sent:
                        // only what the session wrote since is asked for.
                        connection?.send(.attach(session: open, size: session(open)?.size ?? .default, have: have, history: controller.historyAsked))
                    } else {
                        controller = nil
                        self.open(open)
                    }
                }
            }
        case .agents(let list):
            agents = list
            agentsLoaded = true
        case .startAtLogin(let on):
            startAtLogin = on
        case .noticeSeen(let session, let state):
            // Seen on the Mac or on another device, perhaps while this one
            // was away and could not be told its notice was handled.
            let digest = PushNotice.digest(state)
            if let mac = pairing?.id { notifications.remove(mac: mac) { $0 == session && $1 == digest } }
        case .shellSettings(let settings, let loginShell, let shells):
            shellSettings = MacShellSettings(settings: settings, loginShell: loginShell, shells: shells)
        case .macInUse(let inUse):
            macInUse = inUse
            updateLiveActivity()
        case .pushState(let state):
            hostPushState = state
            // Registered: the Live Activity's tokens with it (#168).
            if state == .on {
                if liveActivity != nil, activityWatch == nil { watchActivityToken() }
                sendActivityTokens()
            }
            // Off on a new connection, or forgotten by the Mac: asked again.
            if state == .off { pushAsked = false }
            updatePush()
        case .notice(let notice):
            told(notice)
        case .noticeAlert(let id, let notice):
            alerted(id, notice)
        case .noticeHandled(let id, _):
            noticeHandled(id)
        case .keepAwake(let on):
            keepAwake = on
        case .keepAwakeOptions(let options):
            keepAwakeOptions = options
        case .agentSetup(let report):
            // Set up from here too (#155), as in the Mac's Settings > Agent Hooks.
            agentSetup = report
        case .tabLayout(let layout):
            layoutKnown = true
            applyingHostLayout = true
            sessionLayout = layout
            applyingHostLayout = false
            syncSessionLayout()
        case .folders(let list):
            folders = list
        case .attached(let info, _):
            if !sessions.contains(where: { $0.id == info.id }) { sessions.append(info) }
            if openCreatedSession {
                openCreatedSession = false
                controller = makeController(for: info.id)
                // Started here: the host sends all of it, as for any create.
                controller?.historyAsked = nil
                foreignSize = nil
                showsFolderPicker = false
                // On top of wherever it was started from, so Back returns there.
                path.removeAll { if case .session = $0 { return true } else { return false } }
                path.append(.session(info.id))
                // The terminal is in the Sessions tab, wherever it was started from.
                tab = "sessions"
            }
            // What follows is the session's earlier output, until `replayed`.
            if controller?.session == info.id {
                controller?.beginReplay(size: info.size)
                // Earlier lines asked for show in a strip; the screen stays.
                if controller?.loadingHistory != true { replaying = info.id }
            }
        case .replaying(let id, let from, let above):
            if let above, controller?.session == id { controller?.historyKept = above }
            guard let current = controller, current.session == id, current.position != from else { return }
            if current.position != nil, !current.loadingHistory {
                // The Mac could not go on from where this terminal stopped
                // and sends all it keeps: that is for a terminal that starts empty.
                controller = makeController(for: id)
                controller?.beginReplay(size: session(id)?.size)
            }
            controller?.position = from
        case .replayed(let id):
            if replaying == id { replaying = nil }
            if controller?.session == id {
                // Earlier lines brought in are not the phone coming back: the
                // session is in use here already, and taking it again would
                // draw it for the screen's size, leaving the lines just read.
                let paging = controller?.loadingHistory == true
                controller?.endReplay()
                // Open here is in use here: the session takes this screen's
                // size, also when the phone comes back after it was away
                // and the Mac had it at its own, without a button.
                if !paging { controller?.claimSize() }
            }
        case .resized(let id, let size, let driver, let by):
            if let index = sessions.firstIndex(where: { $0.id == id }) { sessions[index].size = size }
            guard let controller, controller.session == id else { return }
            controller.hostResized(to: size, driver: driver)
            foreignSize = controller.foreignSize
            sizeDriver = driver ? nil : by
        case .exited:
            break
        case .paired(_, let token):
            Telemetry.shared.record(.devicePaired)
            guard let info = pendingPairing else { return }
            let saved = SavedHost(id: UUID().uuidString, host: info.host, port: info.port, name: info.name, token: token, way: info.way)
            // Pairing again with a Mac replaces what was saved for it, and
            // what was kept under its former id goes (#283).
            for old in hosts where old.host == saved.host && old.port == saved.port {
                PushKeys.delete(mac: old.id)
                PrivateFiles.remove(Self.inboxKey(old.id))
                pruneComposeDrafts(of: old.id, keeping: [])
            }
            hosts.removeAll { $0.host == saved.host && $0.port == saved.port }
            hosts.append(saved)
            PairingStore.shared.save(hosts)
            clearHostState()
            setCurrent(saved)
            pendingPairing = nil
            isPairing = false
            showPairSheet = false
            // Paired: iOS is asked now whether the app may notify, rather
            // than when the first agent is told of, which is shown with the
            // app open too (#66).
            if notifyAgents { notifications.askOnce() }
            // A Mac that was just paired is the one to look at.
            path = []
            tab = "sessions"
            entered = true
        case .error(let text, _):
            // Refused while Siri or the watch waits to hear: said there.
            if answerWaiter != nil, text == PushWords.movedOn || text == PermissionChoice.notShown {
                return answerTold(text == PushWords.movedOn ? .movedOn : .refused(text))
            }
            if isPairing, !pairingFailureCounted {
                pairingFailureCounted = true
                let reason: TelemetryEvent.PairingFailure
                switch text {
                case "invalid pairing code": reason = .expired
                case "malformed message": reason = .olderHost
                default: reason = .refused
                }
                Telemetry.shared.record(.pairingFailed(reason: reason))
            }
            if text == "invalid token", !isPairing {
                // Of the Mac on screen, never of one being paired (#279):
                // that one was not asked with a token of this iPhone's.
                let name = pairing?.name ?? "The Mac"
                forgetMac()
                self.message = "\(name) removed this \(ThisDevice.name) from its paired devices. Pair it again to reconnect."
            } else if text == HostErrorWords.unknownDevice, saidUnknown == pairing?.id {
                // Said once, not at every try to connect again.
                break
            } else if text == "invalid pairing code" {
                self.message = "That pairing code has expired or was already used. Show a new one on the Mac and try again."
            } else if text == "malformed message" {
                // A Mac from before 0.4.0 does not know what was asked and
                // will never answer it.
                openCreatedSession = false
                self.message = HostErrorWords.olderHost
            } else {
                // A request that was going to open a session failed.
                openCreatedSession = false
                if text == HostErrorWords.unknownDevice { saidUnknown = pairing?.id }
                self.message = HostErrorWords.words(for: text)
            }
        case .directory(let listing):
            self.listing = listing
        case .accountUsage(let list):
            accountUsage = Dictionary(list.map { ($0.agent, $0) }, uniquingKeysWith: { $1 })
            updateWidgets()
        case .failures(let list):
            failures = list
            // What stopped is counted in the Live Activity (#168).
            updateLiveActivity()
            updateWidgets()
        case .pairingCode, .devices, .remoteWays:
            break
        }
    }

    private func makeController(for id: SessionID) -> TerminalController {
        let controller = TerminalController(session: id, fontSize: fontSize)
        controller.onInput = { [weak self] data in self?.type(data, to: id) }
        controller.onResize = { [weak self] size in self?.connection?.send(.resize(session: id, size: size)) }
        controller.onClaim = { [weak self] size in self?.connection?.send(.takeControl(session: id, size: size)) }
        // A few hundred lines above the screen to start with; more as it is
        // scrolled up (HIST-6).
        controller.historyAsked = Self.historyToStartWith
        controller.onNeedsHistory = { [weak self] lines in
            guard let self else { return }
            self.connection?.send(.attach(session: id, size: self.session(id)?.size ?? .default, history: lines))
        }
        controller.onLoadingHistory = { [weak self, weak controller] loading in
            self?.loadingHistory = loading ? id : nil
            if !loading { self?.historyLoaded = controller?.historyAsked }
        }
        return controller
    }

    /// How many lines above the screen a session is opened with.
    static let historyToStartWith = 500
    /// The session whose earlier lines are on their way.
    @Published private(set) var loadingHistory: SessionID?
    /// How many lines above the screen the open terminal has asked for, as
    /// the tests read it.
    @Published private(set) var historyLoaded: Int?

    // MARK: Actions

    /// The grid a new session should start with. The terminal screen is not
    /// on screen yet, so its room is worked out from the screen: all of the
    /// width, and the height left by the bars above and below. The width is
    /// what matters, since a wrong one makes the shell draw its first prompt
    /// for a width the terminal does not have.
    private var startingSize: TermSize {
        let screen = UIScreen.main.bounds.size
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let safe = window?.safeAreaInsets ?? .zero
        let bounds = window?.bounds.size ?? screen
        let sides = 2 * TerminalInsets.horizontal(onItsSide: bounds.width > bounds.height)
        let width = bounds.width - safe.left - safe.right - sides
        // Navigation bar, key bar and compose field take about this much.
        let height = bounds.height - safe.top - safe.bottom - 44 - 52 - 56 - 2 * TerminalInsets.vertical
        return TerminalMetrics.grid(for: CGSize(width: width, height: height), fontSize: fontSize) ?? TermSize(cols: 48, rows: 30)
    }

    /// Starts an agent, or a shell when `agent` is nil, and opens it.
    func launch(_ agent: AgentInfo?, in folder: String?) {
        guard status == .connected else { return }
        openCreatedSession = true
        Telemetry.shared.record(.sessionStart(agent: .init(id: agent?.id)))
        connection?.send(.create(CreateRequest(command: agent?.id, cwd: folder, title: agent?.name, size: startingSize)))
    }

    /// Attaches to a session so its terminal can be shown.
    func open(_ id: SessionID) {
        guard controller?.session != id else { return }
        controller = makeController(for: id)
        foreignSize = nil
        // Attach with the size the session already has; ours follows after layout.
        connection?.send(.attach(session: id, size: session(id)?.size ?? .default, history: controller?.historyAsked ?? Self.historyToStartWith))
    }

    /// Stops watching a session. The Mac gets its own size back.
    func leave(_ id: SessionID) {
        guard controller?.session == id else { return }
        connection?.send(.detach(session: id))
        controller = nil
        foreignSize = nil
    }

    // MARK: The Mac's settings, from here (#155)

    /// What each agent has of AgentTerm's in its configuration on the Mac.
    @Published private(set) var agentSetup: AgentSetupReport?

    struct MacShellSettings: Equatable {
        var settings: ShellSettings
        var loginShell: String
        var shells: [String]
    }
    /// How the Mac's shells are started.
    @Published private(set) var shellSettings: MacShellSettings?

    func askAgentSetup() { connection?.send(.agentSetupStatus) }

    /// Installs or removes AgentTerm's part in an agent's configuration on
    /// the Mac, or in every installed one's (nil): the host runs it there.
    func runAgentSetup(agent: String?, remove: Bool = false) {
        guard status == .connected else { return }
        connection?.send(.runAgentSetup(agent: agent, remove: remove))
    }

    func setShellSettings(_ settings: ShellSettings) {
        guard status == .connected else { return }
        connection?.send(.setShellSettings(settings))
    }

    /// Shows the folders inside `path`, or inside the home folder.
    func browse(_ path: String?) {
        connection?.send(.listDirectory(path: path))
    }

    func addFolder(_ path: String) {
        connection?.send(.addFolder(path: path))
    }

    /// Takes a folder off the list the Mac and the iPhone share. Its sessions
    /// keep running.
    func removeFolder(_ path: String) {
        connection?.send(.removeFolder(path: path))
    }

    func end(_ id: SessionID) {
        connection?.send(.kill(session: id))
    }

    func takeControl() {
        controller?.claimSize()
    }

    func refreshAgents() {
        agentsLoaded = false
        connection?.send(.agents(refresh: true))
    }

    func changeFontSize(by delta: Double) {
        let size = min(max(fontSize + delta, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
        guard size != fontSize else { return }
        fontSize = size
        UserDefaults.standard.set(size, forKey: Self.fontSizeKey)
        controller?.setFontSize(size)
    }
}

/// Notifications of agents that finished or need an instruction (#22): the
/// app makes them itself, from what the host says over its connection,
/// while iOS lets the app run; after that, the Mac sends them through Apple
/// (#66) and the notification service extension makes the same ones.
final class AgentNotifications: NSObject, UNUserNotificationCenterDelegate {
    /// Made as the app finishes launching (`AppDelegate`), as iOS asks of a
    /// notification center's delegate: the press that launched the app is
    /// told to it then, before the model is (#277).
    static let shared = AgentNotifications()

    weak var model: PhoneModel? {
        didSet {
            guard model != nil else { return }
            let waiting = untilTheModel
            untilTheModel = []
            for answer in waiting { answer() }
        }
    }
    /// What a notification's press asked before the model was made.
    private var untilTheModel: [() -> Void] = []

    /// Runs `answer` with the model there, at once or once it is.
    private func withModel(_ answer: @escaping () -> Void) {
        if model != nil { answer() } else { untilTheModel.append(answer) }
    }
    /// Whether iOS was asked, and who waits for its answer (#200).
    private var permission = PermissionAsk<(Bool) -> Void>()

    override init() {
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // Added to what iOS keeps, never in its place: the categories the
        // extension made for notifications that came while the app was not
        // running hold their buttons (#277).
        center.getNotificationCategories { known in center.setNotificationCategories(known.union(NoticeContent.fixedCategories)) }
    }

    /// The categories of questions with choices (#55), by the notification
    /// each is for: iOS takes a notification's buttons from its category,
    /// so a question's choices make one of its own, replaced by the next
    /// thing told of the same session.
    private var choiceCategories: [String: UNNotificationCategory] = [:]

    /// The category of a notice: one of its own for a question with
    /// choices, a button for each and the text reply after them.
    private func category(of notice: AgentNotice, request: String) -> String {
        choiceCategories[request] = NoticeContent.choiceCategory(of: notice, request: request)
        if let own = choiceCategories[request] { return own.identifier }
        return notice.takesAReply ? NoticeContent.replyCategory : NoticeContent.openCategory
    }

    /// Asks iOS, the first time, whether the app may notify; `done` is told
    /// whether it may. Never while the app's notifications are off (#195):
    /// whatever asks, iOS is asked only once the user turns them on. What
    /// asks while iOS's question is open is told its answer (#200), not the
    /// settings, which say "not determined" until then.
    @MainActor func askOnce(_ done: ((Bool) -> Void)? = nil) {
        let done = done ?? { _ in }
        switch permission.ask(done, switchedOn: model?.notifyAgents != false) {
        case .refuse:
            done(false)
        case .wait:
            break
        case .readSettings:
            UNUserNotificationCenter.current().getNotificationSettings { settings in done(settings.authorizationStatus == .authorized) }
        case .request:
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                DispatchQueue.main.async {
                    for waiting in self.permission.answered() { waiting(granted) }
                }
            }
        }
    }

    /// Takes back what was posted of these notices: handled, here or on
    /// another device (#66).
    func remove(mac: String, notices: [UInt64]) {
        guard !notices.isEmpty else { return }
        let identifiers = notices.map { PushNotice.identifier(mac: mac, notice: $0) }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    /// Takes back the notifications of a Mac's agents that are over, by the
    /// session each is of and the digest of what its agent said.
    func remove(mac: String, where isOver: @escaping (SessionID, String) -> Bool) {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { shown in
            let over = shown.map(\.request).filter { request in
                let info = request.content.userInfo
                guard info["mac"] as? String == mac, let session = info["session"] as? Int, let digest = info["stateDigest"] as? String else { return false }
                return isOver(SessionID(truncatingIfNeeded: session), digest)
            }
            guard !over.isEmpty else { return }
            center.removeDeliveredNotifications(withIdentifiers: over.map(\.identifier))
        }
    }

    @MainActor func post(_ notice: Notice, mac: String, macName: String) {
        askOnce()
        let identifier = PushNotice.identifier(mac: mac, notice: notice.id)
        let content: UNMutableNotificationContent
        if let agent = notice.agentNotice {
            content = NoticeContent.content(of: agent, id: notice.id, mac: mac, macName: macName)
            content.categoryIdentifier = category(of: agent, request: identifier)
        } else {
            content = NoticeContent.content(of: nil, id: notice.id, mac: mac, macName: macName, title: notice.title(on: macName), body: notice.body)
        }
        let center = UNUserNotificationCenter.current()
        let made = Set(choiceCategories.values)
        // Its category first, added to what iOS keeps, as the extension does
        // (#277): an earlier notification's buttons stay. Then, not again
        // what came through Apple while the app was asleep: the same name
        // replaces it, and one shown already is left as it is.
        center.getNotificationCategories { known in
            let kept = known.filter { old in !made.contains { $0.identifier == old.identifier } }
            center.setNotificationCategories(kept.union(made).union(NoticeContent.fixedCategories))
            center.getDeliveredNotifications { shown in
                guard !shown.contains(where: { $0.request.identifier == identifier }) else { return }
                center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            }
        }
    }

    /// A background push that takes a notification back (#66), until the
    /// extension can do it itself.
    static func takeBack(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let gone = userInfo["g"] as? String else { return false }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [gone])
        return true
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let content = response.notification.request.content
        let info = content.userInfo
        let session = (info["session"] as? Int).map { SessionID(truncatingIfNeeded: $0) }
        // The whole state from a notification the app made; from a push
        // (#66), what names it.
        let state = (info["state"] as? String).flatMap { MessageCoding.decode(AgentState.self, from: Data($0.utf8)) }
        let digest = info["stateDigest"] as? String
        let action = response.actionIdentifier
        let typed = (response as? UNTextInputNotificationResponse)?.userText
        let noticeID = (info["notice"] as? String).flatMap(UInt64.init)
        if action == UNNotificationDismissActionIdentifier {
            DispatchQueue.main.async { [weak self] in
                defer { completionHandler() }
                self?.withModel { [weak self] in
                    if let noticeID, let mac = info["mac"] as? String { self?.model?.dismissNotice(noticeID, onMac: mac) }
                }
            }
            return
        }
        // A button's title is the choice, in the agent's words: from the
        // state, else from the category the extension made for it.
        center.getNotificationCategories { categories in
            let button = categories.first { $0.identifier == content.categoryIdentifier }?.actions.first { $0.identifier == action }?.title
            DispatchQueue.main.async { [weak self] in
                defer { completionHandler() }
                // A press that launched the app waits for its model (#277).
                self?.withModel { [weak self] in
                    guard let model = self?.model, let mac = info["mac"] as? String else { return }
                    guard let session else {
                        // A failure: read once it is opened.
                        if let noticeID, action == UNNotificationDefaultActionIdentifier { model.dismissNotice(noticeID, onMac: mac) }
                        return
                    }
                    var text = typed
                    if text == nil, action.hasPrefix("choice-") {
                        text =
                            state.flatMap { AgentNotice(session: session, name: "", folder: "", state: $0).choice(ofButton: action) }
                            ?? (info[NoticeContent.choicesKey] as? [String: String])?[action] ?? button
                    }
                    if let text {
                        if let state, model.pairing?.id == mac {
                            model.answer(session: session, to: state, text: text)
                        } else if let digest {
                            model.answer(session: session, onMac: mac, digest: digest, text: text)
                        }
                    } else if action == UNNotificationDefaultActionIdentifier {
                        model.open(session: session, onMac: mac)
                    }
                }
            }
        }
    }

    /// In front too, iOS's own banner (#66, decided 2026-11-19): the app
    /// draws none. Not for the session on screen, which is then seen.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let session = (notification.request.content.userInfo["session"] as? Int).map { SessionID(truncatingIfNeeded: $0) }
        DispatchQueue.main.async { [weak self] in
            if let session, session == self?.model?.openSessionID {
                completionHandler([])
            } else {
                completionHandler([.banner, .list, .sound])
            }
        }
    }

}

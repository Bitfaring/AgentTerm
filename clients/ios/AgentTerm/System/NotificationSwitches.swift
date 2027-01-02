import AgentTermClient
import AgentTermProtocol
import Combine
import UIKit
import UserNotifications

/// Whether this iPhone is told of the agents, by the app and through Apple
/// while it is closed (#66): the switches of the Settings tab, what iOS
/// allows, and the registration with each computer that follows.
@MainActor
final class NotificationSwitches: ObservableObject {
    /// The computers that are connected.
    var connectedMacs: () -> [SavedHost] = { [] }
    /// Registers with one of them, by its id, or (nil) no longer.
    var register: (String, PushRegistration?) -> Void = { _, _ in }

    private let notifications = AgentNotifications.shared

    /// Whether to be told at all: a switch in the Settings tab.
    @Published var tellsOfAgents: Bool = UserDefaults.standard.object(forKey: "notifyAgents") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(tellsOfAgents, forKey: "notifyAgents")
            if tellsOfAgents { notifications.askOnce() }
            update()
        }
    }
    /// Whether to be told through Apple too: a switch under the one above.
    @Published var alsoWhileClosed: Bool = UserDefaults.standard.object(forKey: "pushAlso") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(alsoWhileClosed, forKey: "pushAlso")
            update()
        }
    }

    // MARK: The first screen: may the app notify? (#180)

    /// Shown once, at the first launch, while iOS was not asked yet: the
    /// question alone, not an onboarding like the Mac's (the owner's
    /// decision, 2026-11-20).
    @Published private(set) var asksFirst = false
    static let askedKey = "notifications.asked"

    private func checkFirstAsk() {
        // A test sees it whatever iOS was told before (`AGENTTERM_ASK_NOTIFICATIONS`).
        if ProcessInfo.processInfo.environment["AGENTTERM_ASK_NOTIFICATIONS"] != nil { return asksFirst = true }
        guard !UserDefaults.standard.bool(forKey: Self.askedKey) else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let ask = settings.authorizationStatus == .notDetermined
            Task { @MainActor [weak self] in self?.asksFirst = ask }
        }
    }

    /// Allowed, or not now: not shown again either way. Not now turns the
    /// app's notifications off (the owner's decision, #195): the switch in
    /// Settings shows it, and iOS is asked only once it is turned on.
    func answerFirstAsk(allow: Bool) {
        UserDefaults.standard.set(true, forKey: Self.askedKey)
        guard allow else {
            tellsOfAgents = false
            asksFirst = false
            return
        }
        notifications.askOnce { _ in
            Task { @MainActor [weak self] in
                self?.asksFirst = false
                self?.update()
            }
        }
    }

    // MARK: Through Apple while the app is closed (#66)

    /// What each computer says of it, by its id.
    @Published private(set) var hostStates: [String: PushState] = [:]
    /// What stops it on this iPhone, when something does.
    @Published private var problem: String?
    private var deviceToken: String?
    private var watches: Set<AnyCancellable> = []
    /// Registered on their connections already: once each time, so that the
    /// host's ticket from the relay stays fresh.
    private var asked: Set<String> = []

    /// Whether iOS has notifications turned off for the app, as its
    /// Settings say when the app comes to the front (#213).
    @Published private var isRefused = false

    /// Whether iOS lets the app notify: the switch shows off while it does
    /// not (#213), and the footnote says why.
    var isAllowed: Bool { !isRefused && problem != PushWords.notAllowed }

    /// At launch: asks iOS what it allows, and follows its token.
    func start() {
        checkFirstAsk()
        readPermission()
        PushToken.shared.$token.receive(on: DispatchQueue.main).sink { [weak self] token in
            self?.deviceToken = token
            self?.update()
        }.store(in: &watches)
        PushToken.shared.$failure.receive(on: DispatchQueue.main).sink { [weak self] failure in
            if let failure { self?.problem = PushWords.tokenRefused(failure) }
        }.store(in: &watches)
    }

    /// Reads what the iPhone's Settings say of the app's notifications:
    /// they are changed there, while the app is away.
    func readPermission() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let refused = settings.authorizationStatus == .denied
            Task { @MainActor [weak self] in
                guard let self, self.isRefused != refused else { return }
                self.isRefused = refused
                // Allowed again: registered now, not at the next connection.
                if !refused, self.problem == PushWords.notAllowed { self.problem = nil }
                self.update()
            }
        }
    }

    /// What the switch's footnote says (principle 3): what holds it back,
    /// else what the computers say, first one that cannot.
    var state: PushState? {
        guard tellsOfAgents else { return nil }
        // Said whatever the switch keeps, which shows off then (#212).
        if AppChannel.current != .release { return .unavailable(reason: PushWords.notInThisBuild) }
        if !isAllowed { return .unavailable(reason: PushWords.notAllowed) }
        guard alsoWhileClosed else { return nil }
        if let problem { return .unavailable(reason: problem) }
        let macs = connectedMacs()
        let said = macs.compactMap { mac in hostStates[mac.id].map { (mac: mac, state: $0) } }
        for (mac, state) in said {
            if case .unavailable(let reason) = state { return .unavailable(reason: macs.count > 1 ? "\(mac.name): \(reason)" : reason) }
        }
        return said.first { $0.state == .on }?.state ?? said.first?.state
    }

    /// A new connection: the computer has not said, and is asked again.
    func connected(mac: String) { forget(mac: mac) }

    func forget(mac: String) {
        asked.remove(mac)
        hostStates[mac] = nil
    }

    func hostSaid(_ state: PushState, mac: String) {
        hostStates[mac] = state
        // Off on a new connection, or forgotten by the computer: asked again.
        if state == .off { asked.remove(mac) }
        update()
    }

    /// Registers with each computer, or no longer, as the switches say.
    private func update() {
        for mac in connectedMacs() { update(mac) }
    }

    private func update(_ mac: SavedHost) {
        // Nor while iOS has them off (#213): the switch shows off then.
        guard tellsOfAgents, alsoWhileClosed, AppChannel.current == .release, !isRefused else {
            if hostStates[mac.id] == .on { register(mac.id, nil) }
            return
        }
        guard !asked.contains(mac.id) else { return }
        guard let deviceToken else {
            notifications.askOnce { allowed in
                DispatchQueue.main.async {
                    self.problem = allowed ? nil : PushWords.notAllowed
                    if allowed { UIApplication.shared.registerForRemoteNotifications() }
                }
            }
            return
        }
        let key = PushKeys.load(mac: mac.id)?.key ?? PushSeal.newKey()
        guard PushKeys.save(PushKeys.Saved(key: key, macName: mac.name), mac: mac.id) else {
            problem = PushWords.keyNotKept
            return
        }
        problem = nil
        asked.insert(mac.id)
        register(mac.id, PushRegistration(token: deviceToken, key: key, mac: mac.id))
    }
}

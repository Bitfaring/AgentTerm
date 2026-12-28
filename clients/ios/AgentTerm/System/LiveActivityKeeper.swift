import ActivityKit
import AgentTermProtocol
import Foundation

/// The Live Activity of the Mac on screen (#24): starts it, keeps it true
/// while the app is connected, ends it, and gives the Mac the tokens it
/// keeps it true with while the app sleeps (#168).
@MainActor
final class LiveActivityKeeper: ObservableObject {
    /// What the app knows of the Mac on screen, asked for each time.
    struct Facts {
        /// Not connected, nothing is known.
        var isConnected: Bool
        /// The Mac tells this iPhone through Apple, and takes the tokens.
        var isRegistered: Bool
        var status: AgentsStatus
        var mac: String
    }
    var facts: () -> Facts = { Facts(isConnected: false, isRegistered: false, status: AgentsStatus.of(sessions: [], failures: []), mac: "") }
    /// Sends the Mac the tokens: of the activity, and to start one.
    var sendTokens: (String?, String?) -> Void = { _, _ in }

    /// Whether to show it at all: a switch in the Settings tab.
    @Published var isWanted: Bool = UserDefaults.standard.object(forKey: "showsLiveActivity") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(isWanted, forKey: "showsLiveActivity")
            update()
        }
    }
    /// Whether iOS lets the app show Live Activities, as it last said: the
    /// switch shows off while it does not (#212).
    @Published private(set) var isAllowed = ActivityAuthorizationInfo().areActivitiesEnabled
    private var activity: Activity<AgentsActivityAttributes>? = LiveActivityKeeper.shown
    /// Its push token, and the one that starts one, as iOS gave them: sent
    /// to the Mac, which keeps the activity true while the app is asleep
    /// (#168). The released build only: the development one has no push.
    private var token: String?
    private var startToken: String?
    private var tokenWatch: Task<Void, Never>?
    private var startWatch: Task<Void, Never>?
    /// Since when nothing has worked or waited here; nil while something does.
    private var idleSince: Date?
    private var idleCheck: Task<Void, Never>?

    private static var pushes: Bool { AppChannel.current == .release }

    /// For as long as the app runs, as this is.
    func watchPermission() {
        Task { [weak self] in
            for await allowed in ActivityAuthorizationInfo().activityEnablementUpdates { self?.allowedChanged(allowed) }
        }
    }

    /// iOS turned Live Activities on or off for the app, in its Settings,
    /// perhaps while the app was away.
    func readPermission() { allowedChanged(ActivityAuthorizationInfo().areActivitiesEnabled) }

    private func allowedChanged(_ allowed: Bool) {
        guard allowed != isAllowed else { return }
        isAllowed = allowed
        update()
    }

    /// Shown while an agent works or waits, whether someone is at the Mac
    /// or not (#168); updated here while connected, and by the Mac through
    /// Apple while the app is asleep. Left showing "done" when every agent
    /// is done; ended at once when switched off.
    func update() {
        takeUpShown()
        let enabled = isWanted && ActivityAuthorizationInfo().areActivitiesEnabled
        watchStart(enabled)
        let facts = facts()
        // Not connected, nothing is known here: what was shown stays, and
        // goes out of date by itself.
        guard facts.isConnected || !enabled else { return }
        let state = facts.status
        // Kept between turns, only updated (#180): ended once nothing has
        // worked or waited for `LiveActivityRule.keptIdle`.
        if state.isActive {
            idleSince = nil
        } else if idleSince == nil {
            idleSince = Date()
            idleCheck?.cancel()
            idleCheck = Task { [weak self] in
                try? await Task.sleep(for: .seconds(LiveActivityRule.keptIdle + 1))
                guard !Task.isCancelled else { return }
                self?.update()
            }
        }
        let decision = LiveActivityRule.decide(enabled: enabled, status: state, idleSince: idleSince)
        // Nothing is started for a state with nothing in it.
        if decision == .show, !state.isActive, activity == nil { return }
        // Without push nothing keeps it true once the app sleeps.
        let content = ActivityContent(state: state, staleDate: Self.pushes ? nil : Date().addingTimeInterval(10 * 60))
        if decision == .show {
            if let activity {
                Task { await activity.update(content) }
            } else {
                activity = try? Activity.request(attributes: AgentsActivityAttributes(mac: facts.mac), content: content, pushType: Self.pushes ? .token : nil)
                watchToken()
            }
        } else if let ended = activity {
            activity = nil
            token = nil
            tellTokens()
            // Done is true and stays true; anything else could go stale.
            Task { await ended.end(content, dismissalPolicy: decision == .endShowingDone ? .default : .immediate) }
        }
    }

    /// The Mac on screen is left, switched from or forgotten (#282): its
    /// activity ends, and it is told to stop sending it states and starting
    /// it, while it can still be told.
    func leave() {
        if Self.pushes, facts().isConnected { sendTokens(nil, nil) }
        token = nil
        guard let left = activity ?? Self.shown else { return }
        activity = nil
        Task { await left.end(nil, dismissalPolicy: .immediate) }
    }

    /// The Mac tells this iPhone through Apple from now on: the tokens with it.
    func registered() {
        if activity != nil, tokenWatch == nil { watchToken() }
        tellTokens()
    }

    /// The activity iOS shows, not one that ended or was dismissed.
    private static var shown: Activity<AgentsActivityAttributes>? {
        Activity<AgentsActivityAttributes>.activities.first { $0.activityState == .active || $0.activityState == .stale }
    }

    /// The Mac ends an activity and starts the next one through Apple
    /// while the app sleeps (#194): one that ended is let go, so that a new
    /// one is asked for rather than an ended one updated, and one the Mac
    /// started is taken up, its token watched and given to the Mac,
    /// rather than a second one asked for.
    private func takeUpShown() {
        if let activity, activity.activityState == .active || activity.activityState == .stale { return }
        let shown = Self.shown
        guard shown?.id != activity?.id else { return }
        activity = shown
        token = nil
        if shown != nil {
            watchToken()
        } else {
            tokenWatch?.cancel()
            tokenWatch = nil
            tellTokens()
        }
    }

    private func watchToken() {
        tokenWatch?.cancel()
        guard Self.pushes, let activity else { return }
        tokenWatch = Task { [weak self] in
            for await data in activity.pushTokenUpdates {
                self?.token = Self.text(data)
                self?.tellTokens()
            }
        }
    }

    /// The token that lets the Mac start an activity while the app is
    /// asleep (iOS 17.2).
    private func watchStart(_ enabled: Bool) {
        guard Self.pushes else { return }
        guard enabled else {
            startWatch?.cancel()
            startWatch = nil
            if startToken != nil {
                startToken = nil
                tellTokens()
            }
            return
        }
        guard startWatch == nil, #available(iOS 17.2, *) else { return }
        startWatch = Task { [weak self] in
            for await data in Activity<AgentsActivityAttributes>.pushToStartTokenUpdates {
                self?.startToken = Self.text(data)
                self?.tellTokens()
            }
        }
    }

    private static func text(_ token: Data) -> String { token.map { String(format: "%02x", $0) }.joined() }

    /// To the Mac, once it keeps this iPhone told through Apple.
    private func tellTokens() {
        let facts = facts()
        guard Self.pushes, facts.isConnected, facts.isRegistered else { return }
        sendTokens(token, startToken)
    }
}

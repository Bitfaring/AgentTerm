#if os(macOS)
import AgentTermProtocol
import Foundation

/// Keeps the devices' Live Activities true through Apple while their app
/// sleeps (#168). Used on the host's queue.
final class ActivityFeed {
    private let configuration: HostServer.Configuration
    private let queue: DispatchQueue
    private let push: PushCenter
    /// What the agents do now.
    var status: () -> AgentsStatus = { AgentsStatus.of(sessions: [], failures: []) }
    /// The devices connected with their app in front, which keep their own.
    var present: () -> Set<String> = { [] }
    var deliver: (PushCenter.Push) -> Void = { _ in }

    init(configuration: HostServer.Configuration, queue: DispatchQueue, push: PushCenter) {
        self.configuration = configuration
        self.queue = queue
        self.push = push
    }

    /// Kept fresh while agents work: iOS shows an activity that is not
    /// updated as out of date.
    func refreshIfOld() {
        if last?.isActive == true, configuration.now().timeIntervalSince(sentAt) > Self.refreshInterval { update(force: true) }
    }

    /// What the devices' Live Activities were last sent.
    private var last: AgentsStatus?
    private var isPending = false
    private var sentAt = Date.distantPast
    /// iOS shows an activity as out of date when no update came for this
    /// long; while agents work, it is sent again before.
    private static let refreshInterval: TimeInterval = 15 * 60

    /// The host's state changed, or may have: sent to the devices that are
    /// away, a burst of changes gathered into one update.
    func update(force: Bool = false) {
        let status = status()
        guard force || status != last, !isPending else { return }
        isPending = true
        queue.asyncAfter(deadline: .now() + (force ? 0 : 3)) { [weak self] in self?.send() }
    }

    private func endIfIdle() {
        guard let since = idleSince, !hasEnded,
            configuration.now().timeIntervalSince(since) >= configuration.activityKeptIdle
        else { return }
        update(force: true)
    }

    /// Since when nothing has worked or waited; nil while something does.
    private var idleSince: Date?
    /// The activities were ended, after `activityKeptIdle` with nothing.
    private var hasEnded = false
    /// The devices that were away when the activities ended, or went away
    /// since, and were sent the end (#192). One that was present then and
    /// goes away later is sent it when it goes: its own wait may not run
    /// out, since iOS suspends the app.
    private var endSent: Set<String> = []

    private func send() {
        isPending = false
        let status = status()
        let now = configuration.now()
        if status.isActive {
            idleSince = nil
            hasEnded = false
            endSent = []
        } else if idleSince == nil {
            idleSince = now
            // Looked at again once it has been idle long enough to end.
            queue.asyncAfter(deadline: .now() + configuration.activityKeptIdle + 0.05) { [weak self] in
                self?.endIfIdle()
            }
        }
        let decision = LiveActivityRule.decide(
            enabled: true, status: status, idleSince: idleSince, now: now, keptIdle: configuration.activityKeptIdle)
        let end = decision != .show
        // Ended once; nothing more until something works again.
        if end && hasEnded { return }
        // Shown at once when it changes what needs the user, since the
        // last one sent (#233).
        let priority = status.priority(since: last)
        hasEnded = end
        last = status
        sentAt = now
        let mac = Host.current().localizedName ?? "Mac"
        for device in push.activityDevices where !present().contains(device) {
            if end { endSent.insert(device) }
            if let item = push.activity(status, end: end, priority: priority, mac: mac, to: device) { deliver(item) }
        }
    }

    /// A device went away, closed or in the background: when the
    /// activities were ended while it was present, it is sent the end now,
    /// once (#192).
    func wentAway(_ device: String) {
        guard hasEnded, let status = last, !endSent.contains(device), !present().contains(device),
            push.activityDevices.contains(device)
        else { return }
        endSent.insert(device)
        if let item = push.activity(status, end: true, priority: .low, mac: Host.current().localizedName ?? "Mac", to: device) { deliver(item) }
    }
}
#endif

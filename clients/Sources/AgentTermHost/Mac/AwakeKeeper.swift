#if os(macOS)
import AgentTermProtocol
import Foundation

/// Keeps the Mac awake while sessions run, when the user has it so: whether,
/// how, for how long, and what becomes of a hold macOS refused. Used on the
/// host's queue.
final class AwakeKeeper {
    private let configuration: HostServer.Configuration
    private let queue: DispatchQueue
    private let sleepGuard = SleepGuard()
    /// Whether to, while sessions run.
    private(set) var isOn = false
    /// The display too, only on power, and for how long.
    private(set) var options = KeepAwakeOptions()

    /// The sessions there are.
    var sessions: () -> [SessionInfo] = { [] }
    /// What is kept changed: to be saved, and told to every client.
    var changed: () -> Void = {}
    /// macOS refused a hold, and that it holds after all, by its id.
    var refused: (PartFailure) -> Void = { _ in }
    var heldAgain: (String) -> Void = { _ in }

    init(configuration: HostServer.Configuration, queue: DispatchQueue) {
        self.configuration = configuration
        self.queue = queue
    }

    /// As it was saved.
    func restore(isOn: Bool, options: KeepAwakeOptions) {
        self.isOn = isOn
        self.options = options
    }

    /// False when it is so already.
    func set(_ wanted: Bool) -> Bool {
        guard wanted != isOn else { return false }
        isOn = wanted
        // A switch-on lasts as long as the options say.
        options.until = wanted ? options.minutes.map { Date().addingTimeInterval(TimeInterval($0) * 60) } : nil
        apply()
        return true
    }

    /// False when they are so already.
    func set(_ wanted: KeepAwakeOptions) -> Bool {
        var wanted = wanted
        wanted.minutes = wanted.minutes.flatMap { $0 > 0 ? min($0, 7 * 24 * 60) : nil }
        // When the hold ends is the host's to say: from now when the
        // length changed, as it was otherwise.
        if !isOn {
            wanted.until = nil
        } else if wanted.minutes != options.minutes {
            wanted.until = wanted.minutes.map { Date().addingTimeInterval(TimeInterval($0) * 60) }
        } else {
            wanted.until = options.until
        }
        guard wanted != options else { return false }
        options = wanted
        apply()
        return true
    }

    private func apply() {
        update()
        lookAgainWhenDue()
        changed()
    }

    func letGo() { sleepGuard.set(held: false) }

    /// For tests.
    var isHeld: Bool { sleepGuard.isHeld }
    var holdsDisplay: Bool { sleepGuard.holdsDisplay }

    /// The hold on sleep follows the setting and whether anything runs:
    /// with no session there is nothing to stay awake for. A hold that was
    /// given a time ends when the time is up.
    func update() {
        if isOn, let until = options.until, until <= Date() {
            isOn = false
            options.until = nil
            changed()
        }
        let powered = !options.onlyOnPower || configuration.isOnPower()
        // Any session holds the Mac awake, or only an agent at work.
        let sessions = sessions()
        let running = options.onlyWhileWorking ? sessions.contains { $0.state?.isWorking == true || $0.activity?.kind == .compacting } : !sessions.isEmpty
        let wanted = isOn && running && powered
        let held =
            configuration.holdAwake.map { $0(wanted, options.display) }
            ?? sleepGuard.set(held: wanted, display: options.display)
        noteSleepHold(wanted: wanted, held: held)
    }

    /// The report of a hold macOS refused, while it is refused.
    private var refusal: String?

    /// A hold that is wanted and refused is reported once; it is asked for
    /// again on every refresh, and the report says so once it is held.
    private func noteSleepHold(wanted: Bool, held: Bool) {
        if wanted && !held {
            guard refusal == nil else { return }
            let failure = PartFailure(
                part: .keepAwake, at: Date(), restarted: false,
                reason: "macOS would not hold it, so the Mac may sleep while sessions run. AgentTerm asks again every few seconds.")
            refusal = failure.id
            refused(failure)
        } else if let id = refusal {
            refusal = nil
            // Held again: said in the report that is still there. One that
            // is no longer wanted is left as it was.
            if wanted { heldAgain(id) }
        }
    }

    /// Looks again when a timed hold is due to end.
    func lookAgainWhenDue() {
        guard isOn, let until = options.until else { return }
        queue.asyncAfter(deadline: .now() + max(0, until.timeIntervalSinceNow) + 0.05) { [weak self] in self?.update() }
    }
}
#endif

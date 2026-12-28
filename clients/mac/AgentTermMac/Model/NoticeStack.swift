import AgentTermProtocol
import AppKit

/// What the agents had to say and nobody has handled yet, as this window
/// shows it. Apart from `AppModel`, so that a notice that comes or goes
/// draws the stack again and nothing else.
@MainActor
final class NoticeStack: ObservableObject {
    /// The agents that finished, or wait for the user (#22), floating over
    /// the middle of the window (#225): a stack of ten at most, each under
    /// the host's number for it, to take it away when it is handled. One of
    /// an agent that is done goes by itself after its time; one that waits
    /// stays until it is opened, answered or dismissed. Told by the host
    /// since #66, which makes each notice for every device.
    @Published private(set) var floating = FloatingNotices(stays: FloatingNotices.stays(in: ProcessInfo.processInfo.environment)) {
        didSet { if floating.nextGoes != oldValue.nextGoes { waitForTheNextToGo() } }
    }

    /// Changes the stack, and tells the window only when it is another: the
    /// sessions are told often, and most of the time nothing goes.
    func change(_ change: (inout FloatingNotices) -> Void) {
        var next = floating
        change(&next)
        if next != floating { floating = next }
    }

    /// Wakes when the next notice is due to go by itself.
    private var timer: Timer?

    private func waitForTheNextToGo() {
        timer?.invalidate()
        timer = nil
        guard let due = floating.nextGoes else { return }
        let next = Timer(fire: due, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.letGo() }
        }
        // While a menu is open or the window is resized too.
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    /// Those whose time has come go from the stack; no device is told
    /// anything.
    private func letGo() {
        timer = nil
        change { $0.expire(at: Date()) }
        // One that is due a moment later than the timer fired.
        if timer == nil { waitForTheNextToGo() }
    }

    /// The pointer came over a floating notice, or left it.
    func hover(notice id: UInt64, _ over: Bool) { change { $0.hover(id, over, at: Date()) } }

    /// What the host told and is not handled yet, by its number: a macOS
    /// notification of one is posted when the host says its time has come.
    private var told: [UInt64: Notice] = [:]

    /// What the host told: floating over the window. A macOS notification
    /// once the host says its time has come (`alerted`). The session in
    /// front is no exception (the owner's decision, 2026-11-20): it is seen
    /// when the user does something, not by being in front.
    func show(_ notice: Notice) {
        guard notice.handled == nil, notice.alerts else { return }
        told[notice.id] = notice
        guard let agent = notice.agentNotice else { return }
        change { $0.show(agent, id: notice.id, at: Date()) }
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

    /// The notice whose time to be a macOS notification has come.
    func due(_ id: UInt64, _ notice: Notice?) -> Notice? { notice ?? told[id] }

    /// Handled, here or on another device: gone from every place it shows.
    func handled(_ id: UInt64) {
        told[id] = nil
        change { $0.remove(ids: [id]) }
    }

    /// Another host is connected to: its notices are its own.
    func empty() {
        told = [:]
        change { $0.keep { _ in false } }
    }
}

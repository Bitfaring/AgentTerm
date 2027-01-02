import AgentTermProtocol
import SwiftUI

/// What comes from outside the app's own screens, each for the computer it
/// names: a notification, a widget, Siri, the watch, another device.
extension PhoneModel {
    /// The paired computer of that id; nil, said, when it is no longer paired.
    private func paired(_ mac: String) -> MacLink? {
        guard let link = link(mac) else {
            say(PushWords.macForgotten)
            return nil
        }
        return link
    }

    // MARK: Notifications

    /// Opens the session a notification is about, on its computer.
    func open(session: SessionID, onMac mac: String) {
        guard let link = paired(mac) else { return }
        // The last one asked for is the one to open.
        for other in links { other.pendingOpen = nil }
        link.openOnceSaid(session)
    }

    /// A reply from a notification: with the state it answers when the app
    /// made it, with what names that state when it came through Apple.
    func answer(session: SessionID, onMac mac: String, to state: AgentState?, digest: String?, text: String) {
        guard let link = paired(mac) else { return }
        if let state { link.answer(session: session, to: state, text: text) } else if let digest { link.answer(session: session, digest: digest, text: text) }
    }

    func dismissNotice(_ id: UInt64, onMac mac: String) { link(mac)?.dismissNotice(id) }

    /// Whether its terminal is the one on screen.
    func isOpen(_ session: SessionID, onMac mac: String?) -> Bool { openSession.map { $0.session == session && $0.link.id == mac } ?? false }

    // MARK: Handoff

    /// The session on screen, for its computer's own app to go on with.
    var handoff: SessionHandoff? {
        guard tab == "sessions", let open = openSession, let session = open.link.session(open.session) else { return nil }
        return SessionHandoff(mac: open.link.name, session: session)
    }

    /// Goes on with the session a computer's own app had in front.
    func open(_ handoff: SessionHandoff) {
        guard let link = links.first(where: { $0.name == handoff.mac }) else { return say(HandoffWords.notPaired(handoff.mac)) }
        link.goOn(with: handoff)
    }

    // MARK: Siri, Shortcuts and the watch: the computer last used

    private func forErrands() throws -> MacLink {
        guard let current else { throw AgentErrand.Failure.notPaired }
        guard ProStore.shared.isPro else { throw AgentErrand.Failure.needsPro }
        return current
    }

    func agentsNow() async throws -> [AgentCard] { try await forErrands().agentsNow() }

    func send(_ text: String, to session: SessionID, digest: String? = nil, named name: String? = nil) async throws {
        try await forErrands().send(text, to: session, digest: digest, named: name)
    }

    /// Shows the agent that waits, or the list when none does.
    func openWaiting() async {
        guard let current else { return }
        guard ProStore.shared.isPro else { return ProStore.shared.offer(from: .outside) }
        tab = "sessions"
        guard let first = try? await agentsNow().first, first.kind.isWaiting else {
            path = []
            return
        }
        open(first.session, of: current)
    }

    // MARK: The Live Activity and the widgets: the computer last used

    func stateChanged(of link: MacLink) {
        if link === current { liveActivity.update() }
    }

    func updateWidgets(of link: MacLink) {
        if link === current { updateWidgets() }
    }

    /// Pro was bought, or ran out.
    func proChanged() { updateWidgets(leaving: true) }

    /// Gives them what the computer says now, when it says something else,
    /// and as the app is left, so that their time is the last one known.
    func updateWidgets(leaving: Bool = false) {
        guard let link = current, link.status == .connected, link.sessionsKnown else { return }
        let snapshot = WidgetSnapshot(
            macID: link.id, mac: link.name, agents: AgentsStatus.of(sessions: link.sessions, failures: link.failures),
            accounts: WidgetSnapshot.accounts(known: link.accountUsage, sessions: link.sessions, name: link.agentName),
            sessions: WidgetSnapshot.rows(of: link.sessions), at: Date())
        widgets.give(snapshot, sessions: link.sessions, isPro: ProStore.shared.isPro, again: leaving)
    }

    /// A widget or the Live Activity was touched: the session it names, or
    /// the list, on the widget's computer. When iOS had ended the app, the
    /// session opens once the computer has said its sessions.
    func openFromLink(_ url: URL) -> Bool {
        if url.host == "pro" {
            ProStore.shared.offer(from: .outside)
            return true
        }
        guard url.host == "session" else { return false }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let id = query?.first { $0.name == "id" }?.value.flatMap(SessionID.init)
        guard let mac = query?.first(where: { $0.name == "mac" })?.value ?? current?.id, let link = paired(mac) else { return true }
        tab = "sessions"
        guard let id else {
            path = []
            return true
        }
        if link.session(id) != nil { link.openNotified(id) } else { open(session: id, onMac: mac) }
        return true
    }
}

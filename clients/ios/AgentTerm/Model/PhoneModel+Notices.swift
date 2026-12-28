import AgentTermClient
import AgentTermProtocol
import AgentTermTelemetry
import SwiftUI

/// Notices from the Mac (#66), and answers given from outside the app: a
/// notification, a widget, Siri, the watch, another device.
extension PhoneModel {
    /// What the agent of the session on screen said or asks is seen: its
    /// notification goes from Notification Center, and the Mac is told, so
    /// that the other devices hide their notice of it (#60).
    func sawNotice(of session: SessionID) {
        // Told again while the host still has it unseen (#67): the same
        // words said twice are two turns.
        guard let info = sessions.first(where: { $0.id == session }), let state = info.state, !state.isWorking,
            info.unseen == true || noticeSeenTold?.session != session || noticeSeenTold?.state != state
        else { return }
        noticeSeenTold = (session, state)
        connection?.send(.noticeSeen(session: session, state: state))
    }

    /// A reply from a notification that came through Apple: its state was
    /// shortened to fit, so the Mac's own is waited for and compared.
    func answer(session: SessionID, onMac mac: String, digest: String, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, show(mac: mac) else { return }
        pendingPushAnswers.append((session, digest, text))
        if status == .connected, sessionsFresh { sendPushAnswers() } else { askForSessions() }
    }

    func sendPushAnswers() {
        for answer in pendingPushAnswers {
            if let state = sessions.first(where: { $0.id == answer.session })?.state, PushNotice.digest(state) == answer.digest {
                connection?.send(.answer(session: answer.session, to: state, text: answer.text))
            } else {
                message = PushWords.movedOn
            }
        }
        pendingPushAnswers.removeAll()
    }

    func openNotified(_ session: SessionID) {
        pendingOpen = nil
        guard sessions.contains(where: { $0.id == session }) else {
            message = PushWords.sessionEnded
            return
        }
        tab = "sessions"
        path = [.session(session)]
    }

    /// The session on screen, for the Mac's app to go on with.
    var handoff: SessionHandoff? {
        guard let pairing, tab == "sessions", let id = openSessionID, let session = session(id) else { return nil }
        return SessionHandoff(mac: pairing.name, session: session)
    }

    func openPendingHandoff() {
        guard let handoff = pendingHandoff else { return }
        pendingHandoff = nil
        guard let session = handoff.session(in: sessions) else {
            message = PushWords.sessionEnded
            return
        }
        openNotified(session.id)
    }

    /// The sessions of the Mac on screen as they are now.
    private func sessionsNow() async throws -> [SessionInfo] {
        guard let pairing else { throw AgentErrand.Failure.notPaired }
        guard ProStore.shared.isPro else { throw AgentErrand.Failure.needsPro }
        if status == .connected, sessionsFresh { return sessions }
        try await errands.sessionsSaid(by: pairing.name) { askForSessions() }
        return sessions
    }

    /// The agents, first those that wait.
    func agentsNow() async throws -> [AgentCard] { try await errands.awake { AgentCard.cards(of: try await sessionsNow()) } }

    /// Sends an agent an answer or its next instruction. With `digest`, only
    /// while it is in the state that names; without, while the session is
    /// still the one of that name.
    func send(_ text: String, to session: SessionID, digest: String? = nil, named name: String? = nil) async throws {
        try await errands.awake {
            guard let info = try await sessionsNow().first(where: { $0.id == session }), name == nil || info.displayName == name else { throw AgentErrand.Failure.ended }
            guard let state = info.state, let card = AgentCard(info), let now = card.digest, digest == nil || digest == now else { throw AgentErrand.Failure.movedOn }
            let text = try card.answer(text).get()
            try await errands.answerTaken(by: session, in: now) { connection?.send(.answer(session: session, to: state, text: text)) }
        }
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
    func show(mac: String) -> Bool {
        guard let host = hosts.first(where: { $0.id == mac }) else {
            message = PushWords.macForgotten
            return false
        }
        if host.id != pairing?.id || !entered { enter(host) }
        return true
    }

    /// The Inbox of a release before 0.16.0, whose file held what agents
    /// said: gone with it.
    static func inboxKey(_ mac: String) -> String { "inbox-\(mac)" }

    /// What the Mac told: seen at once when its session is on screen. A
    /// notification only once the host says its time has come (`alerted`).
    func told(_ notice: Notice) {
        guard notice.handled == nil, notice.alerts else { return }
        noticesTold[notice.id] = notice
        if active, let session = notice.session, session == openSessionID { sawNotice(of: session) }
    }

    /// Time to show it as a notification, at the same moment as the Mac:
    /// unless it was handled, or its session is on screen.
    func alerted(_ id: UInt64, _ notice: Notice?) {
        guard let mac = pairing?.id, let notice = notice ?? noticesTold[id], switches.tellsOfAgents else { return }
        if active, let session = notice.session, session == openSessionID { return sawNotice(of: session) }
        notifications.post(notice, mac: mac, macName: pairing?.name ?? "the computer")
    }

    /// Handled, here or on another device: gone from Notification Center.
    func noticeHandled(_ id: UInt64) {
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

    /// Pro was bought, or ran out.
    func proChanged() { updateWidgets(leaving: true) }

    /// Gives them what the Mac says now, when it says something else, and
    /// as the app is left, so that their time is the last one known.
    func updateWidgets(leaving: Bool = false) {
        guard status == .connected, sessionsKnown, let pairing else { return }
        let snapshot = WidgetSnapshot(
            macID: pairing.id, mac: pairing.name, agents: AgentsStatus.of(sessions: sessions, failures: failures),
            accounts: WidgetSnapshot.accounts(known: accountUsage, sessions: sessions, name: agentName),
            sessions: WidgetSnapshot.rows(of: sessions), at: Date())
        widgets.give(snapshot, sessions: sessions, isPro: ProStore.shared.isPro, again: leaving)
    }

    /// A widget or the Live Activity was touched: the session it names, or
    /// the list, on the widget's Mac. When iOS had ended the app, the session
    /// opens once the Mac has said its sessions.
    func openFromLink(_ url: URL) -> Bool {
        if url.host == "pro" {
            ProStore.shared.offer(from: .outside)
            return true
        }
        guard url.host == "session" else { return false }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let id = query?.first { $0.name == "id" }?.value.flatMap(SessionID.init)
        guard let mac = query?.first(where: { $0.name == "mac" })?.value ?? pairing?.id, show(mac: mac) else { return true }
        tab = "sessions"
        guard let id else { return true }
        if sessions.contains(where: { $0.id == id }) { openNotified(id) } else { open(session: id, onMac: mac) }
        return true
    }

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
}

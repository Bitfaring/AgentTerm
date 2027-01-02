import AgentTermProtocol
import SwiftUI

/// Notices from a computer (#66), and answers to its agents given from the
/// list, a notification, Siri or the watch.
extension MacLink {
    /// What the agent of the session on screen said or asks is seen: its
    /// notification goes from Notification Center, and the computer is told,
    /// so that the other devices hide their notice of it (#60).
    func sawNotice(of session: SessionID) {
        // Told again while the host still has it unseen (#67): the same
        // words said twice are two turns.
        guard let info = self.session(session), let state = info.state, !state.isWorking,
            info.unseen == true || noticeSeenTold?.session != session || noticeSeenTold?.state != state
        else { return }
        noticeSeenTold = (session, state)
        connection?.send(.noticeSeen(session: session, state: state))
    }

    /// What it told: seen at once when its session is on screen. A
    /// notification only once the host says its time has come (`alerted`).
    func told(_ notice: Notice) {
        guard notice.handled == nil, notice.alerts else { return }
        noticesTold[notice.id] = notice
        if model.active, let session = notice.session, session == openSessionID { sawNotice(of: session) }
    }

    /// Time to show it as a notification, at the same moment as the
    /// computer: unless it was handled, or its session is on screen.
    func alerted(_ id: UInt64, _ notice: Notice?) {
        guard let notice = notice ?? noticesTold[id], model.switches.tellsOfAgents else { return }
        if model.active, let session = notice.session, session == openSessionID { return sawNotice(of: session) }
        model.notifications.post(notice, mac: self.id, macName: name)
    }

    /// Handled, here or on another device: gone from Notification Center.
    func noticeHandled(_ id: UInt64) {
        noticesTold[id] = nil
        model.notifications.remove(mac: self.id, notices: [id])
    }

    /// Dismissed here, from a notification: handled on every device.
    func dismissNotice(_ id: UInt64) {
        noticesTold[id] = nil
        if status == .connected, let connection {
            connection.send(.handleNotice(id: id, how: .dismissed))
        } else {
            pendingDismissals.append(id)
        }
    }

    /// A reply to an agent where it was told of: typed into its session by
    /// the host only while the agent still asks what it answers.
    /// `picked` are the choices of a question that takes several, `text` what
    /// is added to them.
    func answer(session: SessionID, to state: AgentState, text: String, picked: [String]? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || picked?.isEmpty == false else { return }
        // Not on a connection iOS may have held while the app was away:
        // after the list is said again, which proves it alive (#276).
        if status == .connected, sessionsFresh, let connection {
            connection.send(.answer(session: session, to: state, text: text, picked: picked))
        } else {
            pendingAnswers.append((session, state, text, picked))
            askForSessions()
        }
    }

    /// A reply from a notification that came through Apple: its state was
    /// shortened to fit, so the computer's own is waited for and compared.
    func answer(session: SessionID, digest: String, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        pendingPushAnswers.append((session, digest, text))
        if status == .connected, sessionsFresh { sendPushAnswers() } else { askForSessions() }
    }

    func sendPushAnswers() {
        for answer in pendingPushAnswers {
            if let state = session(answer.session)?.state, PushNotice.digest(state) == answer.digest {
                connection?.send(.answer(session: answer.session, to: state, text: answer.text, picked: nil))
            } else {
                model.say(PushWords.movedOn, of: self)
            }
        }
        pendingPushAnswers.removeAll()
    }

    /// Opens a session told of elsewhere, once the computer has said that it
    /// still runs.
    func openOnceSaid(_ session: SessionID) {
        if sessionsFresh { return openNotified(session) }
        pendingOpen = session
        askForSessions()
    }

    func openNotified(_ session: SessionID) {
        pendingOpen = nil
        guard self.session(session) != nil else { return model.say(PushWords.sessionEnded, of: self) }
        model.open(session, of: self)
    }

    /// Goes on with the session its own app had in front.
    func goOn(with handoff: SessionHandoff) {
        pendingHandoff = handoff
        if sessionsFresh { openPendingHandoff() } else { askForSessions() }
    }

    func openPendingHandoff() {
        guard let handoff = pendingHandoff else { return }
        pendingHandoff = nil
        guard let session = handoff.session(in: sessions) else { return model.say(PushWords.sessionEnded, of: self) }
        openNotified(session.id)
    }

    /// The sessions as they are now.
    private func sessionsNow() async throws -> [SessionInfo] {
        if status == .connected, sessionsFresh { return sessions }
        try await errands.sessionsSaid(by: name) { askForSessions() }
        return sessions
    }

    /// The agents, first those that wait.
    func agentsNow() async throws -> [AgentCard] { try await errands.awake { AgentCard.cards(of: try await sessionsNow()) } }

    /// Sends an agent an answer or its next instruction. With `digest`, only
    /// while it is in the state that names; without, while the session is
    /// still the one of that name.
    func send(_ text: String, to session: SessionID, digest: String?, named agent: String?) async throws {
        try await errands.awake {
            guard let info = try await sessionsNow().first(where: { $0.id == session }), agent == nil || info.displayName == agent else { throw AgentErrand.Failure.ended }
            guard let state = info.state, let card = AgentCard(info), let now = card.digest, digest == nil || digest == now else { throw AgentErrand.Failure.movedOn }
            let text = try card.answer(text).get()
            try await errands.answerTaken(by: session, in: now) { connection?.send(.answer(session: session, to: state, text: text, picked: nil)) }
        }
    }
}

#if os(macOS)
import AgentTermProtocol
import Foundation

/// Answering an agent, and following which of the questions it asked
/// together its terminal shows (#382).
extension HostServer {
    /// A step typed into an agent after the one before.
    private static let betweenSteps: TimeInterval = 0.15
    /// How long what a terminal shows is given to settle before it is read.
    private static let questionsSettle: TimeInterval = 0.25
    /// An agent tells its hooks before it draws its form: how often it is
    /// looked for, and how long after the last time.
    private static let looksForForm = 5
    private static let betweenLooks: TimeInterval = 0.3
    /// How long after its last key a question may still be told as the one
    /// that is asked.
    private static let answerSettles: TimeInterval = 1

    /// An answer to an agent, or its next instruction, typed into its session.
    func answer(_ id: SessionID, state named: AgentState, with text: String, picked: [String], from client: Client, looks: Int = looksForForm) {
        // Only while the agent still asks what the reply answers: one
        // that comes later is not typed into what it asks next.
        guard let session = sessions[id], let state = session.info.state, state.isNamed(by: named), !session.isTaking(answerTo: state, at: configuration.now()) else {
            send(.error(PushWords.movedOn), to: client)
            return
        }
        if let choice = PermissionChoice.picked(text, in: state) { return answerPermission(choice, state: state, in: session, for: client) }
        // As a person types it, a step at a time: text and Return for a
        // prompt, the keys that pick a choice for a list of them (#55).
        // Whether the program takes a paste, and what its list shows, is
        // known where its screen is kept, after what it wrote before.
        let mirror = session.mirror
        let agent = session.info.agent ?? session.info.typedAgent
        session.mirrorQueue.async { [weak self, weak session, weak client] in
            let steps = AgentAnswer.steps(
                agent: agent, state: state, text: text, picked: picked, screen: mirror.text, bracketedPaste: mirror.bracketedPasteMode)
            self?.queue.async {
                guard let self, let session else { return }
                let now = self.configuration.now()
                guard let steps, session.info.state == state, !session.isTaking(answerTo: state, at: now) else {
                    guard let client else { return }
                    guard steps == nil, session.info.state == state else { return self.send(.error(PushWords.movedOn), to: client) }
                    guard looks > 1 else { return self.send(.error(PermissionChoice.notShown), to: client) }
                    return self.queue.asyncAfter(deadline: .now() + Self.betweenLooks) { [weak self, weak client] in
                        guard let self, let client else { return }
                        self.answer(id, state: state, with: text, picked: picked, from: client, looks: looks - 1)
                    }
                }
                self.handleNotices(self.notices.handle(session: id, state: state, how: .answered, now: self.configuration.now()))
                session.taken = (state, now.addingTimeInterval(Self.betweenSteps * Double(steps.count) + Self.answerSettles))
                // Not for words sent to a permission that waits over them.
                if let asked = session.asked, state == .waitingForAnswer(asked.current) {
                    session.asked?.answered.insert(asked.index)
                    session.asked?.isToBeSubmitted = asked.index == asked.questions.count - 1
                }
                for (index, step) in steps.enumerated() {
                    self.queue.asyncAfter(deadline: .now() + Self.betweenSteps * Double(index)) { [weak session] in session?.process.write(Data(step.utf8)) }
                }
            }
        }
    }

    /// Reads off the terminal which question it is at, once it has settled.
    func lookAtQuestionsSoon(in session: Session) {
        guard session.asked != nil, !session.isLookingAtQuestions else { return }
        session.isLookingAtQuestions = true
        let mirror = session.mirror
        let agent = session.info.agent ?? session.info.typedAgent
        queue.asyncAfter(deadline: .now() + Self.questionsSettle) { [weak self, weak session] in
            // Before it is read: what is written from now on has a look of
            // its own.
            session?.isLookingAtQuestions = false
            session?.mirrorQueue.async { self?.follow(session, as: agent, on: mirror.text) }
        }
    }

    /// Tells the question the terminal was seen to show, when it is another,
    /// and submits them all after the last.
    private func follow(_ session: Session?, as agent: String?, on screen: String) {
        queue.async { [weak self, weak session] in
            // Something else of it may wait before them: a subagent's
            // permission.
            guard let self, let session, let asked = session.asked, session.info.state == .waitingForAnswer(asked.current) else { return }
            switch asked.shown(agent: agent, on: screen) {
            case .nothing: break
            case .submit:
                // Not with one that was passed over in the terminal: the
                // user ends it there.
                guard asked.isToBeSubmitted, asked.isComplete(on: screen) else { return }
                session.asked?.isToBeSubmitted = false
                session.process.write(Data("\r".utf8))
            case .question(let index):
                guard index != asked.index else { return }
                session.asked?.index = index
                session.asked?.isToBeSubmitted = false
                session.info.state = .waitingForAnswer(asked.questions[index])
                self.broadcastSessions()
            }
        }
    }

    /// Allow or Deny, given away from the session: typed only while the
    /// agent's terminal shows that very question (`AgentAnswer.shows`).
    private func answerPermission(_ choice: PermissionChoice, state: AgentState, in session: Session, for client: Client) {
        guard let question = ComposeSend.question(of: state) else { return }
        let mirror = session.mirror
        let agent = session.info.agent ?? session.info.typedAgent
        session.mirrorQueue.async { [weak self, weak session, weak client] in
            let shown = AgentAnswer.shows(question, agent: agent, on: mirror.text)
            self?.queue.async {
                guard let self, let session else { return }
                guard shown, session.info.state == state else {
                    if let client { self.send(.error(shown ? PushWords.movedOn : PermissionChoice.notShown), to: client) }
                    return
                }
                self.handleNotices(self.notices.handle(session: session.info.id, state: state, how: .answered, now: self.configuration.now()))
                for step in AgentAnswer.steps(agent: agent, state: state, text: choice.rawValue) ?? [] { session.process.write(Data(step.utf8)) }
                // A refusal stops the turn, which not every agent says.
                guard choice == .deny else { return }
                session.info.state = nil
                session.info.unseen = nil
                self.broadcastSessions()
            }
        }
    }

}

extension HostServer.Session {
    /// An answer to this question is being typed: a second one, from another
    /// device or a second touch, would go into what the agent asks next.
    func isTaking(answerTo state: AgentState, at now: Date) -> Bool {
        guard case .waitingForAnswer = state, let taken else { return false }
        return taken.state == state && now < taken.until
    }

    /// The state an event put the session in, with the questions it asked
    /// together: kept while one of them waits, at the one the terminal is at.
    func asked(_ state: AgentState?, by questions: [AgentQuestion]) -> AgentState? {
        guard case .waitingForAnswer(let question)? = state else {
            if state?.isWaiting != true { asked = nil }
            return state
        }
        // Told twice, before and while it asks: the place in them stays.
        if questions.count > 1, questions.contains(question), asked?.questions != questions { asked = AskedQuestions(questions: questions) }
        guard let asked, asked.questions.contains(question) else {
            asked = nil
            return state
        }
        return .waitingForAnswer(asked.current)
    }
}
#endif

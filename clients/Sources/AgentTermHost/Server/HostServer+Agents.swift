#if os(macOS)
import AgentTermProtocol
import Foundation

/// The agents in the sessions: which there are, what each does and is about,
/// and answering one.
extension HostServer {
    /// An answer to an agent, or its next instruction, typed into its session.
    func answer(_ id: SessionID, state: AgentState, with text: String, from client: Client) {
        // Only while the agent still asks what the reply answers: one
        // that comes later is not typed into what it asks next.
        guard let session = sessions[id], session.info.state == state else {
            send(.error(PushWords.movedOn), to: client)
            return
        }
        if let choice = PermissionChoice.picked(text, in: state) { return answerPermission(choice, state: state, in: session, for: client) }
        handleNotices(notices.handle(session: id, state: state, how: .answered, now: configuration.now()))
        // As a person types it, a step at a time: text and Return for a
        // prompt, the keys that pick a choice for a list of them (#55).
        // Whether the program takes a paste is known where its screen
        // is kept, after what it wrote before.
        let mirror = session.mirror
        let agent = session.info.agent
        session.mirrorQueue.async { [weak self, weak session] in
            let bracketedPaste = mirror.bracketedPasteMode
            self?.queue.async {
                guard let self else { return }
                for (index, step) in AgentAnswer.steps(agent: agent, state: state, text: text, bracketedPaste: bracketedPaste).enumerated() {
                    self.queue.asyncAfter(deadline: .now() + 0.15 * Double(index)) { [weak session] in session?.process.write(Data(step.utf8)) }
                }
            }
        }
    }

    /// The agents with a session, those typed by hand in a shell included.
    var agentsRunning: Set<String> { Set(sessions.values.compactMap { $0.info.agent ?? $0.info.typedAgent }) }

    func usageFile(for id: SessionID) -> URL? {
        configuration.usageDirectory?.appendingPathComponent("session-\(id).json")
    }

    /// Where the hooks write, apart from the usage files: Claude Code's
    /// status line writes those several times a second, and the watch of
    /// the hooks' folder is not to wake for it.
    private var eventsDirectory: URL? { configuration.usageDirectory?.appendingPathComponent("events", isDirectory: true) }

    /// What a session's agent's hooks last said (`AgentHooks`).
    func eventsFile(for id: SessionID) -> URL? {
        eventsDirectory?.appendingPathComponent("session-\(id).json")
    }

    func watchEvents() {
        guard let directory = eventsDirectory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: queue)
        source.setEventHandler { [weak self] in self?.readEvents() }
        source.setCancelHandler { Darwin.close(descriptor) }
        source.resume()
        eventsWatch = source
    }

    /// Reads what each session's hooks said since the last look, and tells
    /// every client of a state that changed.
    func readEvents() {
        var changed = false
        for session in sessions.values {
            guard let file = eventsFile(for: session.info.id), let data = FileManager.default.contents(atPath: file.path),
                data != session.lastEvent
            else { continue }
            session.lastEvent = data
            guard let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                let agent = record["agent"] as? String, let event = record["event"] as? String
            else { continue }
            // Its hooks are heard (#129); in a shell, the agent typed in it.
            if hooksHeard(from: session, agent: agent) { changed = true }
            let at = (record["at"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? Date()
            let input = record["input"] as? [String: Any] ?? [:]
            let change =
                agent == "claude"
                ? session.claudeTurn.change(event: event, input: input, from: session.info.state, now: at)
                : AgentHooks.change(agent: agent, event: event, input: input, now: at)
            guard case .set(var state) = change else { continue }
            // Still working is working since it began.
            if case .working = state, case .working(let since)? = session.info.state { state = .working(since: since) }
            let note = AgentHooks.note(agent: session.info.agent, beforeAnyEvent: false)
            guard state != session.info.state || note != session.info.stateNote else { continue }
            // Done anew: unseen until a device shows it (#67). Any other
            // state takes that back; a question is told of by itself.
            if case .done = state {
                if session.info.state != state { session.info.unseen = true }
            } else {
                session.info.unseen = nil
            }
            session.info.state = state
            session.info.stateNote = note
            changed = true
        }
        if changed { broadcastSessions() }
    }

    /// Looks up what each agent session is about and tells the clients when
    /// a session's name changed. Reads the agents' files, so off this queue.
    func refreshSummaries() {
        activity.refreshIfOld()
        accounts.refresh(agentsRunning)
        guard !summarizing else { return }
        let running = sessions.values.compactMap { session -> SessionSummaries.Running? in
            guard let agent = session.info.agent else { return nil }
            return SessionSummaries.Running(
                id: session.info.id, agent: agent, cwd: session.info.cwd,
                createdAt: session.info.createdAt, conversationID: session.info.conversationID
            )
        }
        guard !running.isEmpty else { return }
        summarizing = true
        let home = configuration.home
        var reports: [SessionID: URL] = [:]
        for session in running where session.agent == "claude" { reports[session.id] = usageFile(for: session.id) }
        workQueue.async { [weak self] in
            var conversations: [Conversation] = []
            for folder in Set(running.map(\.cwd)) {
                conversations += AgentHistory.conversations(in: folder, home: home)
            }
            let matches = SessionSummaries.assign(running, conversations: conversations)
            var usage: [SessionID: SessionUsage] = [:]
            for (id, conversation) in matches {
                if let file = conversation.source { usage[id] = AgentUsage.read(agent: conversation.agent, file: file) }
            }
            // What Claude Code reported itself says more: its limits, and
            // how large its context is.
            for (id, file) in reports {
                if let data = try? Data(contentsOf: file), let reported = StatusLineRelay.usage(from: data) { usage[id] = reported }
            }
            // Copilot CLI keeps a file of a session before there is a
            // conversation to match it by.
            for session in running where session.agent == "copilot" && usage[session.id] == nil {
                if let file = AgentUsage.copilotSessionFile(cwd: session.cwd, startedAfter: session.createdAt, home: home) {
                    usage[session.id] = AgentUsage.read(agent: "copilot", file: file)
                }
            }
            // Every agent's session names a model: the one its settings
            // name, until the session itself records which it uses.
            var configured: [String: String?] = [:]
            for session in running where usage[session.id]?.model == nil {
                let model = configured[session.agent] ?? AgentUsage.configuredModel(agent: session.agent, home: home)
                configured[session.agent] = .some(model)
                guard let model else { continue }
                var known = usage[session.id] ?? SessionUsage()
                known.model = model
                usage[session.id] = known
            }
            self?.queue.async {
                guard let self else { return }
                self.summarizing = false
                var changed = false
                for (id, used) in usage where matches[id] == nil {
                    // Usage can be known before the conversation is. What
                    // was read then is not lost to a later read with less.
                    guard let session = self.sessions[id] else { continue }
                    var used = used
                    if let known = session.info.usage {
                        used.contextTokens = used.contextTokens ?? known.contextTokens
                        used.contextWindow = used.contextWindow ?? known.contextWindow
                        used.effort = used.effort ?? known.effort
                    }
                    guard session.info.usage != used else { continue }
                    session.info.usage = used
                    changed = true
                }
                for (id, conversation) in matches {
                    guard let session = self.sessions[id] else { continue }
                    if session.info.summary != conversation.title || session.info.conversationID != conversation.sessionID {
                        session.info.summary = conversation.title
                        session.info.conversationID = conversation.sessionID
                        changed = true
                    }
                    // A read that found nothing keeps what was known.
                    if let used = usage[id], session.info.usage != used {
                        session.info.usage = used
                        changed = true
                    }
                }
                if changed { self.broadcastSessions() }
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
                for step in AgentAnswer.steps(agent: agent, state: state, text: choice.rawValue) { session.process.write(Data(step.utf8)) }
                // A refusal stops the turn, which not every agent says.
                guard choice == .deny else { return }
                session.info.state = nil
                session.info.unseen = nil
                self.broadcastSessions()
            }
        }
    }

    func requestAgents(for client: Client, refresh: Bool) {
        if let agents, !refresh {
            send(.agents(agents), to: client)
            return
        }
        agentWaiters.append(client.id)
        guard !detecting else { return }
        detecting = true
        let detect = configuration.detectAgents
        detectionQueue.async { [weak self] in
            let found = detect()
            self?.queue.async {
                guard let self else { return }
                self.agents = found
                self.detecting = false
                for id in self.agentWaiters {
                    if let waiter = self.clients[id] { self.send(.agents(found), to: waiter) }
                }
                self.agentWaiters.removeAll()
            }
        }
    }

    /// An agent's hooks were heard, which name their agent: in a shell, one
    /// typed there. Returns whether the session changed.
    private func hooksHeard(from session: Session, agent: String) -> Bool {
        let before = session.info
        if session.info.agent == nil {
            if session.info.typedAgent == nil, SessionSummaries.agent(forCommand: agent) != nil { typedAgentFound(agent, in: session) }
            guard session.info.typedAgent != nil else {
                heardEarly.insert(session.info.id)
                return false
            }
        }
        session.info.link?.hooks = true
        return session.info != before
    }

    /// An agent typed by hand in a shell was found: the shell is its session
    /// while it runs, what was heard before it included.
    func typedAgentFound(_ agent: String, in session: Session) {
        session.info.typedAgent = agent
        session.firstPromptAt = nil
        session.firstPromptInput = FirstPromptInput()
        session.agentSince = configuration.now()
        session.info.link = AgentLink(hooks: heardEarly.remove(session.info.id) != nil ? true : nil)
        // Its usage band shows at once: ask its service now, as for a session started with it.
        accounts.refresh(agentsRunning)
    }
}
#endif

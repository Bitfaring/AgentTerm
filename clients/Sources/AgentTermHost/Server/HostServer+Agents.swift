#if os(macOS)
import AgentTermProtocol
import Foundation

/// The agents in the sessions: which there are, what each does and is about,
/// and answering one.
extension HostServer {
    /// The agents with a session, those typed by hand in a shell included.
    var agentsRunning: Set<String> { Set(sessions.values.compactMap { $0.info.agent ?? $0.info.typedAgent }) }

    func usageFile(for id: SessionID) -> URL? {
        configuration.usageDirectory?.appendingPathComponent("session-\(id).json")
    }

    /// Where the hooks write, apart from the usage files: Claude Code's
    /// status line writes those several times a second, and the watch of
    /// the hooks' folder is not to wake for it.
    var eventsDirectory: URL? { configuration.usageDirectory?.appendingPathComponent("events", isDirectory: true) }

    /// What the hooks of a session's agent are given to write to: every event
    /// in a file of its own, whose name begins so (`AgentHooks.save`).
    func eventsFile(for id: SessionID) -> URL? {
        eventsDirectory?.appendingPathComponent("session-\(id)" + AgentHooks.eventsSuffix)
    }

    /// The events of every session not read yet, in the order they began.
    private func unreadEvents() -> [SessionID: [URL]] {
        guard let directory = eventsDirectory else { return [:] }
        var events: [SessionID: [URL]] = [:]
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted() {
            // "session-3.events.001798903588123-4711"; a file still being
            // written has another name.
            let parts = name.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3, "." + parts[1] == AgentHooks.eventsSuffix, parts[0].hasPrefix("session-"), let id = SessionID(parts[0].dropFirst(8)) else { continue }
            events[id, default: []].append(directory.appendingPathComponent(name))
        }
        return events
    }

    func removeEvents(of id: SessionID) {
        for file in unreadEvents()[id] ?? [] { try? FileManager.default.removeItem(at: file) }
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
        for (id, files) in unreadEvents() {
            for file in files {
                let data = FileManager.default.contents(atPath: file.path)
                try? FileManager.default.removeItem(at: file)
                guard let session = sessions[id], let data, let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                if take(record, in: session) { changed = true }
            }
        }
        if changed { broadcastSessions() }
    }

    /// What one event makes of a session; true when it is to be told at once.
    private func take(_ record: [String: Any], in session: Session) -> Bool {
        guard let agent = record["agent"] as? String, let event = record["event"] as? String else { return false }
        // Its hooks are heard (#129); in a shell, the agent typed in it.
        let wasHeard = hooksHeard(from: session, agent: agent)
        let at = (record["at"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? Date()
        var input = record["input"] as? [String: Any] ?? [:]
        if let order = record[AgentHooks.formOrder] { input[AgentHooks.formOrder] = order }
        let change =
            agent == "claude"
            ? session.claudeTurn.change(event: event, input: input, from: session.info.state, now: at)
            : AgentHooks.change(agent: agent, event: event, input: input, now: at)
        session.work.take(agent: agent, event: event, input: input)
        var changed = false
        if case .set(let next) = change {
            var state = session.asked(next, by: AgentHooks.questions(agent: agent, event: event, input: input))
            // Still working is working since it began.
            if case .working = state, case .working(let since)? = session.info.state { state = .working(since: since) }
            let note = AgentHooks.note(agent: session.info.agent, beforeAnyEvent: false)
            if state != session.info.state || note != session.info.stateNote {
                // Done anew: unseen until a device shows it (#67). Any other
                // state takes that back; a question is told of by itself, and
                // who stopped a turn knows.
                if case .done = state, state?.stopped != .interrupted {
                    if session.info.state != state { session.info.unseen = true }
                } else {
                    session.info.unseen = nil
                }
                session.info.state = state
                session.info.stateNote = note
                changed = true
            }
        }
        tellWork(of: session, withState: changed)
        return changed || wasHeard
    }

    /// Tells what an agent is at: with its state when that changed, else once
    /// for all that follows in the next moment, as tools can come many a
    /// second.
    private func tellWork(of session: Session, withState isTold: Bool) {
        if isTold {
            session.info.activity = session.work.activity(in: session.info.state)
            return
        }
        guard !session.isTellingWork, session.work.activity(in: session.info.state) != session.info.activity else { return }
        session.isTellingWork = true
        queue.asyncAfter(deadline: .now() + Self.betweenActivities) { [weak self, weak session] in
            guard let self, let session else { return }
            session.isTellingWork = false
            let activity = session.work.activity(in: session.info.state)
            guard activity != session.info.activity else { return }
            session.info.activity = activity
            self.broadcastSessions()
        }
    }

    private static let betweenActivities: TimeInterval = 0.4

    /// Its state is not known any more: the turn may have been stopped, or
    /// its agent ended.
    func forgetState(of session: Session) {
        session.info.state = nil
        session.info.unseen = nil
        session.info.activity = nil
        session.work = AgentWork()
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

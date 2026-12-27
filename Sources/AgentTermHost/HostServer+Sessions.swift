#if os(macOS)
import AgentTermProtocol
import Foundation

/// The sessions themselves: started, sized, and ended.
extension HostServer {
    /// The program a new session starts: the shell picked for a shell, the
    /// login shell for a command, which is written for it.
    func program(forCommand command: String?) -> String {
        guard (command ?? "").isEmpty, let program = shellSettings.program, FileManager.default.isExecutableFile(atPath: program) else {
            return HostEnvironment.shell
        }
        return program
    }

    func broadcastSessions() {
        awake.update()
        updateMarker()
        let list = sessions.values.map(\.info).sorted { $0.id < $1.id }
        for client in clients.values where client.authenticated {
            send(.sessions(list), to: client)
        }
        updateNotices(list)
        activity.update()
    }

    func create(as request: CreateRequest, for client: Client) {
        if let agent = request.openedBy {
            // A shell for an agent, opened by the user in its group
            // (#127): a shell only, for an agent that runs, in its folder.
            guard request.command == nil, let owner = sessions[agent], owner.info.agent != nil else {
                send(.error("A shell can be opened only for an agent that runs.", request: request.requestID), to: client)
                return
            }
            var shell = request
            shell.cwd = owner.info.cwd
            create(shell, for: client, openedBy: agent)
        } else {
            create(request, for: client)
        }
    }

    @discardableResult
    func create(
        _ request: CreateRequest, for client: Client?, conversationID: String? = nil, openedBy: SessionID? = nil
    ) -> SessionID? {
        // The host's home: the user's, or a test's own, never the home of
        // the person running the tests.
        var cwd = request.cwd ?? configuration.home
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: cwd, isDirectory: &isDirectory) || !isDirectory.boolValue {
            cwd = configuration.home
        }
        let size = request.size.clamped
        let id = nextSessionID
        var command = request.command
        var environment = HostEnvironment.sessionEnvironment()
        let agent = SessionSummaries.agent(forCommand: command)
        // AgentTerm starts an agent with no arguments of its own (#129): its
        // hooks and Claude Code's status line come from its own
        // configuration, which `agenttermd setup` adds to. Every session, a shell's too, has
        // what they need to reach this host: an agent typed by hand in it
        // is heard as one started from a button.
        if let events = eventsFile(for: id) {
            try? FileManager.default.removeItem(at: events)
            environment[AppChannel.current.eventsVariable] = events.path
        }
        if let usage = usageFile(for: id) {
            try? FileManager.default.removeItem(at: usage)
            environment[AppChannel.current.usageVariable] = usage.path
        }
        if let directory = configuration.agentsDirectory, let agent = SessionSummaries.agent(forCommand: command), let text = command,
            text == agent || text.hasPrefix(agent + " ")
        {
            command = shellQuote((directory as NSString).appendingPathComponent(agent)) + text.dropFirst(agent.count)
        }
        // A shell is the program picked in Settings > Shell; a command is
        // started by the login shell, for which it is written.
        let isShell = (request.command ?? "").isEmpty
        let program = program(forCommand: request.command)
        var startup = isShell ? shellSettings.startup : nil
        if startup?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { startup = nil }
        let process: PTYProcess
        do {
            process = try PTYProcess(
                executable: program,
                arguments: HostEnvironment.shellArguments(command: command, shell: program),
                environment: environment,
                cwd: cwd,
                size: size,
                queue: queue
            )
        } catch {
            // The refusal names the launch it answers (#189).
            if let client { send(.error("\(error)", request: request.requestID), to: client) }
            return nil
        }

        nextSessionID += 1
        let fallbackTitle =
            request.command?.split(separator: " ").first.map(String.init)
            ?? (program as NSString).lastPathComponent
        let info = SessionInfo(
            id: id, title: request.title ?? fallbackTitle, cwd: cwd, size: size, createdAt: Date(),
            agent: SessionSummaries.agent(forCommand: request.command),
            // A session started with an agent's own resume command is that
            // conversation's, whoever typed the command.
            conversationID: conversationID ?? SessionSummaries.resumedConversation(inCommand: request.command),
            stateNote: agent.flatMap { AgentHooks.note(agent: $0, beforeAnyEvent: true) }
        )
        let session = Session(info: info, process: process, screenLines: configuration.screenLines, recentOutput: configuration.scrollbackLimit)
        if info.agent != nil {
            session.info.link = AgentLink()
            session.agentSince = configuration.now()
        }
        session.isShell = isShell
        if info.agent == nil { session.info.running = !isShell }
        session.info.openedBy = openedBy
        session.pendingTyped = request.typed.flatMap { $0.isEmpty ? nil : $0 }
        session.pendingStartup = startup
        sessions[id] = session

        process.onOutput = { [weak self, weak session] data in
            guard let self, let session else { return }
            self.record(data, in: session)
        }
        process.onExit = { [weak self] status in
            self?.sessionExited(id, status: status)
        }

        // The creator learns of its session with its request (#189).
        if let client { attach(client, to: session, size: size, request: request.requestID) }
        broadcastSessions()
        // An agent that was not in use until now: ask its service right away.
        accounts.refresh(agentsRunning)
        return id
    }

    /// Resizes the PTY to the arbiter's size and tells every attached client.
    func applySize(of session: Session) {
        session.info.size = session.arbiter.currentSize
        session.process.resize(session.info.size)
        let size = session.info.size, mirror = session.mirror
        session.mirrorQueue.async {
            mirror.resize(size)
            session.packLinesLater()
        }
        announceSize(of: session)
    }

    func announceSize(of session: Session) {
        let driver = session.arbiter.driver
        let by = driver.flatMap { clients[$0] }.map(sizeDriver)
        for id in session.arbiter.clients {
            guard let client = clients[id] else { continue }
            let drives = driver == id
            send(.resized(session: session.info.id, size: session.info.size, driver: drives, by: drives ? nil : by), to: client)
        }
    }

    /// Who a client is, for the others' banners (#120): the Mac's own app
    /// by the Mac's name, a device by the name it gave and what it said it
    /// is (#157).
    private func sizeDriver(_ client: Client) -> SizeDriver {
        if client.identity == .local, client.name == "Mac" { return SizeDriver(name: Host.current().localizedName ?? "Mac", kind: .mac) }
        return SizeDriver(name: client.name.isEmpty ? "another device" : client.name, kind: client.kind)
    }

    /// Ends a session the user asked to end, and with an agent's the shells
    /// beside it (#145): its tab holds them, and closing it closes
    /// all it holds, on the Mac and on the iPhone alike. An agent that ends
    /// by itself still leaves them to the user.
    func endWithWhatItOpened(_ session: Session) {
        let id = session.info.id
        for shell in sessions.values where shell.info.openedBy == id { end(shell) }
        end(session)
    }

    /// Ends a session as closing its window does, and kills what is left of
    /// it three seconds on: a program may take no notice of the hang-up.
    func end(_ session: Session) {
        session.endAsked = true
        session.process.hangUp()
        queue.asyncAfter(deadline: .now() + 3) { [weak session] in session?.process.forceKill() }
    }

    private func sessionExited(_ id: SessionID, status: Int32) {
        guard let session = sessions.removeValue(forKey: id) else { return }
        if let file = usageFile(for: id) {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(atPath: StatusLineRelay.failureFile(for: file.path))
        }
        if let file = eventsFile(for: id) { try? FileManager.default.removeItem(at: file) }
        if !session.endAsked, let reason = Self.unexpectedEnd(code: status) {
            report(
                PartFailure(
                    part: .session, name: session.info.displayName, at: Date(), ended: [EndedSession(session.info)], restarted: false,
                    reason: reason))
        }
        for clientID in session.arbiter.clients {
            guard let client = clients[clientID] else { continue }
            client.attached.remove(id)
            send(.exited(session: id, status: status), to: client)
        }
        broadcastSessions()
    }
}
#endif

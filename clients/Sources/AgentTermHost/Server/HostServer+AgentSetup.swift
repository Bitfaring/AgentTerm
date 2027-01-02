#if os(macOS)
import AgentTermProtocol
import Foundation

/// Whether the agents talk to the host, and setting them up to (#129).
extension HostServer {
    /// A program that starts or ends in a terminal writes to it, if only its
    /// command or the next prompt: looked at a moment after output, and not
    /// at all while every session is quiet.
    func lookAtAgentLinksSoon() {
        guard !isLookingSoon else { return }
        isLookingSoon = true
        queue.asyncAfter(deadline: .now() + configuration.foregroundInterval) { [weak self] in
            guard let self else { return }
            self.isLookingSoon = false
            self.lookAtAgentLinks()
        }
    }

    /// Looks at each session's agent: one typed in a shell is found from
    /// the program in front of its terminal, and goes when the shell is in
    /// front again; hooks not heard from within a grace of the first message
    /// are said missing.
    func lookAtAgentLinks() {
        var changed = false
        let now = configuration.now()
        for session in sessions.values {
            // Whether closing it stops a program at work, asked first then.
            if session.info.agent == nil {
                let running = !session.isShell || session.process.runsAnotherProgram
                if running != session.info.running {
                    session.info.running = running
                    changed = true
                }
            }
            if session.info.agent == nil, let front = session.process.foregroundCommand {
                let typed = SessionSummaries.agent(forCommand: front)
                if let typed, typed != session.info.typedAgent {
                    typedAgentFound(typed, in: session)
                    changed = true
                } else if typed == nil, session.info.typedAgent != nil {
                    // It ended: a shell again, with nothing of the agent's.
                    session.info.typedAgent = nil
                    session.info.link = nil
                    session.info.state = nil
                    session.asked = nil
                    session.info.unseen = nil
                    session.agentSince = nil
                    heardEarly.remove(session.info.id)
                    changed = true
                }
            }
            guard var link = session.info.link, let since = session.agentSince, now.timeIntervalSince(since) >= configuration.linkGrace else { continue }
            if link.hooks == nil, let submitted = session.firstPromptAt, now.timeIntervalSince(submitted) >= configuration.linkGrace {
                link.hooks = false
            }
            if link != session.info.link {
                session.info.link = link
                changed = true
            }
        }
        if changed { broadcastSessions() }
    }

    /// Asks each agent what it has of AgentTerm's, off the host's queue, and
    /// tells the client that asked, or every client.
    func reportAgentSetup(to client: Client?) {
        guard let setup = configuration.agentSetup else { return }
        workQueue.async { [weak self] in
            let found = setup.report()
            self?.queue.async {
                guard let self else { return }
                var report = found
                report.busy = self.agentSetupBusy.sorted()
                self.lastAgentSetup = report
                if let client {
                    self.send(.agentSetup(report), to: client)
                } else {
                    for client in self.clients.values where client.authenticated { self.send(.agentSetup(report), to: client) }
                }
            }
        }
    }

    /// Adds AgentTerm's hooks to an agent's own
    /// configuration, or every installed one's, or takes them out; every
    /// client is told when it starts and when it is done.
    func runAgentSetup(agent: String?, remove: Bool) {
        guard let setup = configuration.agentSetup else { return }
        let agents = agent.map { [$0] } ?? (lastAgentSetup?.agents.filter(\.installed).map(\.agent) ?? AgentDetector.known.map(\.id))
        agentSetupBusy.formUnion(agents)
        if var report = lastAgentSetup {
            report.busy = agentSetupBusy.sorted()
            for client in clients.values where client.authenticated { send(.agentSetup(report), to: client) }
        }
        workQueue.async { [weak self] in
            for agent in agents {
                if remove { setup.remove(agent) } else { setup.install(agent) }
            }
            self?.queue.async {
                guard let self else { return }
                self.agentSetupBusy.subtract(agents)
                self.reportAgentSetup(to: nil)
            }
        }
    }
}
#endif

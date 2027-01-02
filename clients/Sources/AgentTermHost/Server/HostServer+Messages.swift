#if os(macOS)
import AgentTermProtocol
import Foundation

/// What a client asks: `handle` says whose it is, and what takes more than a
/// few lines is done where it belongs.
extension HostServer {
    func handle(_ message: ClientMessage, from client: Client) {
        if letIn(client, with: message) { return }
        guard client.authenticated else {
            close(client)
            return
        }

        switch message {
        case .hello, .pair:
            break
        case .agentSetupStatus:
            if let report = lastAgentSetup { send(.agentSetup(report), to: client) }
            reportAgentSetup(to: client)
        case .runAgentSetup(let agent, let remove):
            // Into this Mac's agents' configuration, with AgentTerm's own
            // commands only: from its own app, or a paired device (the
            // owner's decision, #155, 2026-11-18). An agent's server is not
            // the user.
            guard client.isAdmin || client.isDevice else { return send(.error("Only the user's devices set this Mac's agents up."), to: client) }
            runAgentSetup(agent: agent, remove: remove)
        case .setRemoteWay(let way, let on):
            guard client.isAdmin else { return send(.error("not allowed"), to: client) }
            remote.set(way, on: on)
        case .checkRemoteWays:
            guard client.isAdmin else { return send(.error("not allowed"), to: client) }
            remote.tell()
        case .routes:
            guard client.isDevice else { return send(.error("not allowed"), to: client) }
            client.asksForRoutes = true
            client.routesTold = nil
            remote.tell()
        case .createPairingCode:
            guard client.isAdmin else { return send(.error("not allowed"), to: client) }
            let created = registry.createCode()
            send(.pairingCode(code: created.code, expiresAt: created.expiresAt), to: client)
        case .cancelPairingCode:
            guard client.isAdmin else { return send(.error("not allowed"), to: client) }
            registry.cancelCode()
        case .listDevices:
            guard client.isAdmin else { return send(.error("not allowed"), to: client) }
            send(.devices(deviceList()), to: client)
        case .revokeDevice(let id):
            guard client.isAdmin else { return send(.error("not allowed"), to: client) }
            revoke(id)
        case .list:
            send(.sessions(sessions.values.map(\.info).sorted { $0.id < $1.id }), to: client)
        case .agents(let refresh):
            requestAgents(for: client, refresh: refresh)
        case .create(let request):
            create(request, for: client)
        case .setShellSettings(let settings):
            setShellSettings(settings, for: client)
        case .noticeSeen(let id, let state):
            seen(id, state: state, by: client)
        case .answer(let id, let state, let text, let picked):
            answer(id, state: state, with: text, picked: picked ?? [], from: client)
        case .appInFront(let front):
            client.inFront = front
            updateMacInUse()
        case .deviceInBackground(let away):
            // A device's app: in the background it is away (#190).
            guard client.inBackground != away, case .device(let device) = client.identity else { return }
            client.inBackground = away
            if away { activity.wentAway(device) } else { tellUntold(client) }
        case .used:
            used(by: client)
        case .pushRegister(let registration):
            guard case .device(let id) = client.identity else { return send(.error("not allowed"), to: client) }
            push.register(registration, device: id) { [weak self] state in
                self?.queue.async { self?.sendPushState(state, toDevice: id) }
            }
        case .pushUnregister:
            guard case .device(let id) = client.identity else { return send(.error("not allowed"), to: client) }
            push.unregister(device: id)
            sendPushState(.off, toDevice: id)
        case .attach(let id, let size, let have, let history):
            guard let session = sessions[id] else {
                send(.error("no such session"), to: client)
                return
            }
            attach(client, to: session, size: size, have: have, history: history)
        case .detach(let id):
            client.attached.remove(id)
            client.behind[id] = nil
            if let session = sessions[id] { arbitrate(session) { $0.remove(client.id) } }
        case .resize(let id, let size):
            guard let session = sessions[id], client.attached.contains(id) else { return }
            arbitrate(session) { $0.update(client.id, size: size) }
        case .takeControl(let id, let size):
            guard let session = sessions[id], client.attached.contains(id) else { return }
            let changed = session.arbiter.takeControl(client.id, size: size)
            if changed { applySize(of: session) } else { announceSize(of: session) }
            used(by: client)
        case .kill(let id):
            guard let session = sessions[id] else { return }
            end(session)
        case .setStartAtLogin(let wanted):
            setStartAtLogin(wanted, for: client)
        case .setKeepAwake(let wanted):
            // Nothing to change: the asker is told what is kept (as below).
            if !awake.set(wanted) { send(.keepAwake(awake.isOn), to: client) }
        case .setKeepAwakeOptions(let options):
            if !awake.set(options) { send(.keepAwakeOptions(awake.options), to: client) }
        case .setTabLayout(let layout):
            setTabLayout(layout, from: client)
        case .moveFolder(let path, let before):
            moveFolder(path, before: before)
        case .addFolder(let path):
            addFolder(path, for: client)
        case .removeFolder(let path):
            guard folders.contains(path) else { return }
            folders.removeAll { $0 == path }
            foldersChanged()
        case .accountUsage(let refresh):
            // Asking again is allowed, but not in a tight loop.
            if refresh { accounts.refresh(agentsRunning, olderThan: 15) }
            send(.accountUsage(accounts.list), to: client)
        case .listDirectory(let path):
            let home = configuration.home
            work(for: client, { Self.listing(of: path ?? home, home: home) }) { server, client, listing in
                if let listing {
                    server.send(.directory(listing), to: client)
                } else {
                    server.send(.error("cannot open that folder"), to: client)
                }
            }
        case .dismissFailure(let id):
            // Seen on one device is seen: it goes from every one.
            takeBack(failure: id)
        case .liveActivity(let token, let start):
            guard case .device(let id) = client.identity else { return send(.error("not allowed"), to: client) }
            push.setActivity(device: id, token: token, start: start)
        case .handleNotice(let id, let how):
            if let notice = notices.handle(id, how: how, now: configuration.now()) { tellHandled(notice) }
        case .savePicture(let id, let session, let data):
            savePicture(data, id: id, of: session, for: client)
        case .readFile(let id, let session, let path):
            readFile(path, id: id, of: session, for: client)
        case .openWeb(let id, let port):
            openWeb(port: port, id: id, for: client)
        case .tunnelOpen(let id, let port):
            openTunnel(id, to: port, for: client)
        case .tunnelTook(let id, let bytes):
            client.tunnels[id]?.took(bytes)
        case .tunnelClose(let id):
            client.tunnels.removeValue(forKey: id)?.close()
        }
    }

    /// A piece of a large message of a client's (#289), joined up to
    /// `MessageParts.largestFromAClient`; one larger is refused in words, and
    /// its other pieces are left. Only a client that signed in sends them.
    private func joinPiece(_ frame: DataFrame, from client: Client) {
        guard client.authenticated else { return refuse(client, "malformed message") }
        if client.refusedMessage == frame.session {
            if frame.kind == .messageEnd { client.refusedMessage = nil }
            return
        }
        guard let whole = client.joiner.add(frame) else {
            if client.joiner.joined > MessageParts.largestFromAClient {
                client.joiner.reset()
                if frame.kind == .messagePart { client.refusedMessage = frame.session }
                send(.error(HostErrorWords.tooLargeMessage), to: client)
            }
            return
        }
        if whole.count > MessageParts.largestFromAClient {
            return send(.error(HostErrorWords.tooLargeMessage), to: client)
        }
        if let message = MessageCoding.decode(ClientMessage.self, from: whole), message.isKnown(toHostAt: configuration.protocolVersion) {
            handle(message, from: client)
        } else {
            Self.logUnread(whole, from: client.name)
            send(.error("malformed message"), to: client)
        }
    }

    func handle(_ frame: DataFrame, from client: Client) {
        if frame.kind == .messagePart || frame.kind == .messageEnd {
            return joinPiece(frame, from: client)
        }
        if frame.kind == .tunnel {
            client.tunnels[frame.session]?.send(frame.payload)
            return
        }
        guard client.authenticated, frame.kind == .input,
            client.attached.contains(frame.session), let session = sessions[frame.session]
        else { return }
        if TerminalReply.isReply(frame.payload) {
            // An emulator answering the program's question, not a person
            // typing. Only the answer of the client in use is passed on, and
            // it does not move the session to that client.
            if session.arbiter.answerer == client.id { session.process.write(frame.payload) }
            return
        }
        // Typing takes control of the session's size.
        arbitrate(session) { $0.activity(client.id) }
        used(by: client)
        if session.info.link != nil, session.info.link?.hooks == nil, session.firstPromptAt == nil,
            session.firstPromptInput.submitted(frame.payload)
        {
            session.firstPromptAt = configuration.now()
        }
        session.process.write(frame.payload)
        // It may have stopped the turn, and not every agent says so.
        guard AgentHooks.mayStopATurn(frame.payload) else { return }
        if session.info.state?.isWorking == true {
            forgetState(of: session)
            broadcastSessions()
        } else if session.work.stopCompacting() {
            session.info.activity = session.work.activity(in: session.info.state)
            broadcastSessions()
        }
    }
}
#endif

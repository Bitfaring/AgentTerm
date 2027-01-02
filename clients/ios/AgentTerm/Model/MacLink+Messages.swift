import AgentTermClient
import AgentTermProtocol
import AgentTermTelemetry
import AgentTermTerminal
import SwiftUI

/// What a computer says: `handle` says whose it is, and what takes more than
/// a few lines has a function of its own.
extension MacLink {
    func handle(_ message: ServerMessage) {
        #if DEBUG
        TouchLog.received(message)
        #endif
        switch message {
        case .welcome(let version, _, _, _):
            welcomed(by: version)
            connection?.send(.routes)
        case .routes(let routes):
            reached(by: routes)
        case .sessions(let list):
            heard(list)
        case .agents(let list):
            agents = list
            agentsLoaded = true
        case .noticeSeen(let session, let state):
            // Seen on the Mac or on another device, perhaps while this one
            // was away and could not be told its notice was handled.
            let digest = PushNotice.digest(state)
            model.notifications.remove(mac: id) { $0 == session && $1 == digest }
        case .macInUse:
            model.stateChanged(of: self)
        case .pushState(let state):
            model.switches.hostSaid(state, mac: id)
            // Registered: the Live Activity's tokens with it (#168).
            if state == .on, model.current === self { model.liveActivity.registered() }
        case .notice(let notice):
            told(notice)
        case .noticeAlert(let id, let notice):
            alerted(id, notice)
        case .noticeHandled(let id, _):
            noticeHandled(id)
        case .tabLayout(let layout):
            // Only to begin with: from then on this phone has its own.
            guard !layoutKnown else { return }
            layoutKnown = true
            sessionLayout = layout
            syncSessionLayout()
        case .folders(let list):
            folders = list
        case .attached(let info, _):
            attached(to: info)
        case .replaying(let id, let from, let above):
            replaying(id, from: from, above: above)
        case .replayed(let id):
            replayed(id)
        case .resized(let id, let size, let driver, let by):
            resized(id, to: size, driver: driver, by: by)
        case .exited:
            break
        case .error(let text, _):
            refused(text)
        case .directory(let listing):
            self.listing = listing
        case .accountUsage(let list):
            accountUsage = Dictionary(list.map { ($0.agent, $0) }, uniquingKeysWith: { $1 })
            model.updateWidgets(of: self)
        case .failures(let list):
            failures = list
            // What stopped is counted in the Live Activity (#168).
            model.stateChanged(of: self)
            model.updateWidgets(of: self)
        // A computer's own settings are changed in AgentTerm there.
        case .startAtLogin, .keepAwake, .keepAwakeOptions, .shellSettings, .agentSetup: break
        case .pictureSaved(let id, let path, let problem):
            errandsOfFiles.pictureSaved(id, path: path, problem: problem)
        case .fileRead(let id, let file):
            errandsOfFiles.fileRead(id, file)
        case .web(let id, let ports, let problem):
            errandsOfFiles.web(id, ports: ports, problem: problem)
        // Taken where they came (`ComputerPorts`).
        case .tunnelTook, .tunnelClosed: break
        // Said to the computer's own app, and to a device that pairs.
        case .pairingCode, .devices, .remoteWays, .paired: break
        }
    }

    /// The computer let this iPhone in.
    private func welcomed(by version: Int) {
        hostVersion = version
        hostMatch = ProtocolMatch(host: version)
        saidUnknown = false
        isLost = false
        if hostMatch != .same { Telemetry.shared.record(.versionMismatch(hostIsOlder: hostMatch == .hostOlder)) }
        status = .connected
        // In front or in the background, from the start (#190).
        connection?.send(.deviceInBackground(!model.active))
        for notice in pendingDismissals { connection?.send(.handleNotice(id: notice, how: .dismissed)) }
        pendingDismissals.removeAll()
        model.switches.connected(mac: id)
        sendPendingAnswers()
        failedAttempts = 0
        reattachAfterConnect = true
        connection?.send(.agents(refresh: false))
    }

    private func sendPendingAnswers() {
        for answer in pendingAnswers { connection?.send(.answer(session: answer.session, to: answer.state, text: answer.text, picked: answer.picked)) }
        pendingAnswers.removeAll()
    }

    /// The computer said its sessions as they are now.
    private func heard(_ list: [SessionInfo]) {
        if let controller, model.active {
            let open = controller.session
            model.reader.stateChanged(from: session(open)?.state, to: list.first { $0.id == open }?.state, isDriving: controller.isDriver)
        }
        sessions = list
        sessionsKnown = true
        // Back after a while away: what was handled meanwhile goes from
        // Notification Center.
        if !sessionsFresh {
            model.notifications.remove(mac: id) { PushNotice.isOver(session: $0, digest: $1, sessions: list) }
        }
        sessionsFresh = true
        model.stateChanged(of: self)
        model.updateWidgets(of: self)
        errands.heard(list)
        if !pendingPushAnswers.isEmpty { sendPushAnswers() }
        sendPendingAnswers()
        if let pendingOpen { openNotified(pendingOpen) }
        openPendingHandoff()
        model.pruneDrafts(of: id, keeping: list)
        syncSessionLayout()
        if let open = openSessionID, !list.contains(where: { $0.id == open }) {
            // The session ended: back to the screen it was opened from.
            model.path.removeLast()
            controller = nil
            foreignSize = nil
        } else if let open = openSessionID, model.active {
            // Done or asking while its terminal is on screen: seen (#67).
            sawNotice(of: open)
        }
        if reattachAfterConnect {
            reattachAfterConnect = false
            // The connection was lost while a terminal was on screen.
            if let open = openSessionID {
                if let controller, controller.session == open, let have = controller.position, hostVersion >= 6 {
                    // The terminal is still here with all it was sent:
                    // only what the session wrote since is asked for.
                    connection?.send(.attach(session: open, size: session(open)?.size ?? .default, have: have, history: controller.historyAsked))
                } else {
                    controller = nil
                    self.open(open)
                }
            }
        }
    }

    /// A session's output comes here from now on, one just started too.
    private func attached(to info: SessionInfo) {
        if !sessions.contains(where: { $0.id == info.id }) { sessions.append(info) }
        if openCreatedSession {
            openCreatedSession = false
            controller = makeController(for: info.id)
            // Started here: the host sends all of it, as for any create.
            controller?.historyAsked = nil
            foreignSize = nil
            model.open(info.id, of: self)
        }
        // What follows is the session's earlier output, until `replayed`.
        if controller?.session == info.id {
            controller?.beginReplay(size: info.size)
            // Earlier lines asked for show in a strip; the screen stays.
            if controller?.loadingHistory != true { replaying = info.id }
        }
    }

    /// A session's earlier output is about to come, from this place in it.
    func replaying(_ id: SessionID, from: Int, above: Int?) {
        if let above, controller?.session == id { controller?.historyKept = above }
        guard let current = controller, current.session == id, current.position != from else { return }
        if current.position != nil, !current.loadingHistory {
            // The Mac could not go on from where this terminal stopped
            // and sends all it keeps: that is for a terminal that starts empty.
            controller = makeController(for: id)
            controller?.beginReplay(size: session(id)?.size)
        }
        controller?.position = from
    }

    /// All of a session's earlier output is here.
    private func replayed(_ id: SessionID) {
        if replaying == id { replaying = nil }
        if controller?.session == id {
            // Earlier lines brought in are not the phone coming back: the
            // session is in use here already, and taking it again would
            // draw it for the screen's size, leaving the lines just read.
            let paging = controller?.loadingHistory == true
            controller?.endReplay()
            // Open here is in use here: the session takes this screen's
            // size, also when the phone comes back after it was away
            // and the Mac had it at its own, without a button.
            if !paging { controller?.claimSize() }
        }
    }

    /// A session has another size: this screen's when it is the driver.
    private func resized(_ id: SessionID, to size: TermSize, driver: Bool, by: SizeDriver?) {
        if let index = sessions.firstIndex(where: { $0.id == id }) { sessions[index].size = size }
        guard let controller, controller.session == id else { return }
        controller.hostResized(to: size, driver: driver)
        foreignSize = controller.foreignSize
        sizeDriver = driver ? nil : by
    }

    /// It could not do what it was asked, or lets this iPhone in no longer.
    private func refused(_ text: String) {
        // Refused while Siri or the watch waits to hear: said there.
        if errands.refused(text) { return }
        switch text {
        case "invalid token":
            model.forget(self, isToldToStop: false)
            model.say("\(name) removed this \(ThisDevice.name) from its paired devices. Pair it again to reconnect.")
        case "malformed message":
            // A computer from before 0.4.0 does not know what was asked and
            // will never answer it.
            openCreatedSession = false
            model.say(HostErrorWords.olderHost, of: self)
        case HostErrorWords.unknownDevice:
            // Said once, not at every try to connect again.
            guard !saidUnknown else { return }
            saidUnknown = true
            model.say(HostErrorWords.words(for: text), of: self)
        default:
            // A request that was going to open a session failed.
            openCreatedSession = false
            model.say(HostErrorWords.words(for: text), of: self)
        }
    }
}

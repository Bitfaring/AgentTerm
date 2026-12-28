import AgentTermClient
import AgentTermProtocol
import AgentTermTelemetry
import AgentTermTerminal
import SwiftUI

/// What the Mac says: `handle` says whose it is, and what takes more than a
/// few lines has a function of its own.
extension PhoneModel {
    func handle(_ message: ServerMessage) {
        #if DEBUG
        TouchLog.received(message)
        #endif
        // While pairing, the host asked is not the Mac on screen: only its
        // answer to the code is taken, nothing it says of sessions, folders
        // or the Mac on screen's notices (#279).
        if isPairing {
            switch message {
            case .paired, .error: break
            default: return
            }
        }
        switch message {
        case .welcome(let version, _, _, _):
            welcomed(by: version)
            connection?.send(.routes)
        case .routes(let routes):
            reached(by: routes)
        case .sessions(let list):
            listed(list)
        case .agents(let list):
            agents = list
            agentsLoaded = true
        case .startAtLogin(let on):
            startAtLogin = on
        case .noticeSeen(let session, let state):
            // Seen on the Mac or on another device, perhaps while this one
            // was away and could not be told its notice was handled.
            let digest = PushNotice.digest(state)
            if let mac = pairing?.id { notifications.remove(mac: mac) { $0 == session && $1 == digest } }
        case .shellSettings(let settings, let loginShell, let shells):
            shellSettings = MacShellSettings(settings: settings, loginShell: loginShell, shells: shells)
        case .macInUse:
            liveActivity.update()
        case .pushState(let state):
            switches.hostSaid(state)
            // Registered: the Live Activity's tokens with it (#168).
            if state == .on { liveActivity.registered() }
        case .notice(let notice):
            told(notice)
        case .noticeAlert(let id, let notice):
            alerted(id, notice)
        case .noticeHandled(let id, _):
            noticeHandled(id)
        case .keepAwake(let on):
            keepAwake = on
        case .keepAwakeOptions(let options):
            keepAwakeOptions = options
        case .agentSetup(let report):
            // Set up from here too (#155), as in the Mac's Settings > Agent Hooks.
            agentSetup = report
        case .tabLayout(let layout):
            layoutKnown = true
            applyingHostLayout = true
            sessionLayout = layout
            applyingHostLayout = false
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
        case .paired(_, let token):
            paired(token: token)
        case .error(let text, _):
            refused(text)
        case .directory(let listing):
            self.listing = listing
        case .accountUsage(let list):
            accountUsage = Dictionary(list.map { ($0.agent, $0) }, uniquingKeysWith: { $1 })
            updateWidgets()
        case .failures(let list):
            failures = list
            // What stopped is counted in the Live Activity (#168).
            liveActivity.update()
            updateWidgets()
        case .pairingCode, .devices, .remoteWays:
            break
        }
    }

    /// The Mac let this iPhone in.
    private func welcomed(by version: Int) {
        hostMatch = ProtocolMatch(host: version)
        saidUnknown = nil
        if hostMatch != .same { Telemetry.shared.record(.versionMismatch(hostIsOlder: hostMatch == .hostOlder)) }
        status = .connected
        // In front or in the background, from the start (#190).
        connection?.send(.deviceInBackground(!active))
        if let mac = pairing?.id {
            for id in pendingDismissals[mac] ?? [] { connection?.send(.handleNotice(id: id, how: .dismissed)) }
            pendingDismissals[mac] = nil
        }
        switches.connected()
        for answer in pendingAnswers { connection?.send(.answer(session: answer.session, to: answer.state, text: answer.text)) }
        pendingAnswers.removeAll()
        failedAttempts = 0
        reattachAfterConnect = true
        connection?.send(.agents(refresh: false))
        hostVersion = version
    }

    /// The Mac said its sessions as they are now.
    private func listed(_ list: [SessionInfo]) {
        if let controller, active {
            let open = controller.session
            reader.stateChanged(from: session(open)?.state, to: list.first { $0.id == open }?.state, isDriving: controller.isDriver)
        }
        sessions = list
        sessionsKnown = true
        // Back after a while away: what was handled meanwhile goes from
        // Notification Center.
        if !sessionsFresh, let mac = pairing?.id {
            notifications.remove(mac: mac) { PushNotice.isOver(session: $0, digest: $1, sessions: list) }
        }
        sessionsFresh = true
        liveActivity.update()
        updateWidgets()
        errands.heard(list)
        if !pendingPushAnswers.isEmpty { sendPushAnswers() }
        for answer in pendingAnswers { connection?.send(.answer(session: answer.session, to: answer.state, text: answer.text)) }
        pendingAnswers.removeAll()
        if let pendingOpen { openNotified(pendingOpen) }
        openPendingHandoff()
        if let pairing { pruneDrafts(of: pairing.id, keeping: list) }
        syncSessionLayout()
        if let open = openSessionID, !list.contains(where: { $0.id == open }) {
            // The session ended: back to the screen it was opened from.
            path.removeLast()
            controller = nil
            foreignSize = nil
        } else if let open = openSessionID, active {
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
            showsFolderPicker = false
            // On top of wherever it was started from, so Back returns there.
            path.removeAll { if case .session = $0 { return true } else { return false } }
            path.append(.session(info.id))
            // The terminal is in the Sessions tab, wherever it was started from.
            tab = "sessions"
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

    /// The Mac took the code, and gave this iPhone a token of its own.
    func paired(token: String) {
        Telemetry.shared.record(.devicePaired)
        guard let info = pendingPairing else { return }
        let saved = SavedHost(id: UUID().uuidString, host: info.host, port: info.port, name: info.name, token: token, way: info.way, routes: info.routes)
        // Pairing again with a Mac replaces what was saved for it, and
        // what was kept under its former id goes (#283).
        for old in hosts where old.isSame(as: saved) {
            PushKeys.delete(mac: old.id)
            PrivateFiles.remove(Self.inboxKey(old.id))
            pruneDrafts(of: old.id, keeping: [])
        }
        hosts.removeAll { $0.isSame(as: saved) }
        hosts.append(saved)
        PairingStore.shared.save(hosts)
        clearHostState()
        setCurrent(saved)
        pendingPairing = nil
        isPairing = false
        showPairSheet = false
        // Paired: iOS is asked now whether the app may notify, rather
        // than when the first agent is told of, which is shown with the
        // app open too (#66).
        if switches.tellsOfAgents { notifications.askOnce() }
        // A Mac that was just paired is the one to look at.
        path = []
        tab = "sessions"
        entered = true
    }

    /// The Mac could not do what it was asked, or lets this iPhone in no longer.
    private func refused(_ text: String) {
        // Refused while Siri or the watch waits to hear: said there.
        if errands.refused(text) { return }
        if isPairing, !pairingFailureCounted {
            pairingFailureCounted = true
            let reason: TelemetryEvent.PairingFailure
            switch text {
            case "invalid pairing code": reason = .expired
            case "malformed message": reason = .olderHost
            default: reason = .refused
            }
            Telemetry.shared.record(.pairingFailed(reason: reason))
        }
        if text == "invalid token", !isPairing {
            // Of the Mac on screen, never of one being paired (#279):
            // that one was not asked with a token of this iPhone's.
            let name = pairing?.name ?? "The computer"
            forgetMac()
            self.message = "\(name) removed this \(ThisDevice.name) from its paired devices. Pair it again to reconnect."
        } else if text == HostErrorWords.unknownDevice, saidUnknown == pairing?.id {
            // Said once, not at every try to connect again.
            return
        } else if text == "invalid pairing code" {
            self.message = "That pairing code has expired or was already used. Show a new one on the computer and try again."
        } else if text == "malformed message" {
            // A Mac from before 0.4.0 does not know what was asked and
            // will never answer it.
            openCreatedSession = false
            self.message = HostErrorWords.olderHost
        } else {
            // A request that was going to open a session failed.
            openCreatedSession = false
            if text == HostErrorWords.unknownDevice { saidUnknown = pairing?.id }
            self.message = HostErrorWords.words(for: text)
        }
    }
}

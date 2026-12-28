import AgentTermClient
import AgentTermProtocol
import AgentTermTelemetry
import AgentTermTerminal
import SwiftUI

/// The connection to the Mac on screen: made, lost and made again.
extension PhoneModel {
    /// Opens the session a notification is about, on its Mac.
    func open(session: SessionID, onMac mac: String) {
        guard show(mac: mac) else { return }
        if sessionsFresh {
            openNotified(session)
        } else {
            pendingOpen = session
            askForSessions()
        }
    }

    /// Goes on with the session the Mac's app had in front.
    func open(_ handoff: SessionHandoff) {
        guard let host = pairing?.name == handoff.mac ? pairing : hosts.first(where: { $0.name == handoff.mac }) else {
            message = HandoffWords.notPaired(handoff.mac)
            return
        }
        guard show(mac: host.id) else { return }
        pendingHandoff = handoff
        if sessionsFresh { openPendingHandoff() } else { askForSessions() }
    }

    /// The app left the front: iOS lets it run a little longer, during
    /// which the connection lives. The Mac is told, and tells this iPhone
    /// through Apple from now on, as it does while the app sleeps (#190):
    /// a suspended app's connection may stay open, and what is sent over
    /// it is not seen until the app is in front again.
    func enteredBackground() {
        updateWidgets(leaving: true)
        active = false
        // What it lists may be old by the time a notification is answered.
        sessionsFresh = false
        if status == .connected { connection?.send(.deviceInBackground(true)) }
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Agents") { [weak self] in
            guard let self else { return }
            UIApplication.shared.endBackgroundTask(self.backgroundTask)
            self.backgroundTask = .invalid
        }
    }

    /// The list of sessions, said again by the Mac: asked of a connection
    /// that is up, or said on connecting (#276).
    func askForSessions() {
        if status == .connected, let connection {
            connection.send(.list)
            connection.check()
        } else {
            reachMac()
        }
    }

    /// Connects to the Mac on screen, or makes sure its connection is alive,
    /// without saying the app is in front: an answer from a notification
    /// is given from the background, and the Mac goes on telling this
    /// iPhone through Apple (#278).
    func reachMac() {
        if pairing != nil, connection == nil {
            connect()
        } else {
            connection?.check()
        }
    }

    /// Called when the app comes to the front.
    func resume() {
        active = true
        // Changed in the iPhone's Settings while the app was away.
        liveActivity.readPermission()
        switches.readPermission()
        if status == .connected { connection?.send(.deviceInBackground(false)) }
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        if pairing != nil, connection == nil {
            connect()
        } else {
            // The connection the app left behind may have died while it
            // was away. Ask, so a dead one is replaced within seconds.
            connection?.check()
        }
    }

    func retry() {
        if connection == nil { connect() }
    }

    func connect() {
        guard let pairing else { return }
        open(routes: pairing.waysToReach, paired: pairing.way, port: pairing.port, credential: .token(pairing.token))
    }

    func open(routes: [MacRoute], paired: RemoteWay?, port: UInt16, credential: AgentTermConnection.Credential) {
        status = .connecting
        let connection = RoutedConnection(
            routes: routes, paired: paired, port: port, credential: credential, clientName: UIDevice.current.name,
            kind: UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone)
        self.connection = connection
        connection.onState = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connection === connection else { return }
                self.connectionChanged(state)
            }
        }
        connection.onMessage = { [weak self, weak connection] message in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connection === connection else { return }
                self.handle(message)
            }
        }
        connection.onOutput = { [weak self] session, data in
            MainActor.assumeIsolated {
                guard let controller = self?.controller, controller.session == session else { return }
                controller.feed(data)
            }
        }
        connection.connect()
    }

    func disconnect() {
        connection?.close()
        connection = nil
        controller = nil
        foreignSize = nil
        path = []
        showsFolderPicker = false
        status = .offline(nil)
    }

    private func connectionChanged(_ state: AgentTermConnection.State) {
        switch state {
        case .connecting:
            break
        case .connected:
            // Wait for `welcome`: a wrong token is only known after that.
            break
        case .closed(let reason):
            connection = nil
            sessionsFresh = false
            openCreatedSession = false
            replaying = nil
            status = .offline(reason)
            if isPairing {
                // Pairing did not work out: the Mac refused the code, or
                // could not be reached at all.
                isPairing = false
                let ways = pendingPairing?.routes.map(\.way) ?? []
                pendingPairing = nil
                if !pairingFailureCounted { Telemetry.shared.record(.pairingFailed(reason: .unreachable)) }
                pairingFailureCounted = false
                if message == nil {
                    message =
                        reason == AgentTermConnection.localNetworkNotAllowed
                        ? reason : "Could not reach the computer. \(RemoteWay.advice(ways, device: "this \(ThisDevice.name)", mac: "the computer"))"
                }
                // Back to the Mac that was on screen before, if there was one.
                if pairing != nil { connect() }
            } else {
                errands.lost(pairing?.name) { connect() }
                if connection == nil { scheduleRetry() }
            }
        }
    }

    /// Keeps trying while the app is in front, so walking back into coverage
    /// reconnects without a tap.
    private func scheduleRetry() {
        guard !retryScheduled, pairing != nil else { return }
        retryScheduled = true
        // At once the first time, since most drops are over as soon as they
        // are noticed; then every few seconds while the Mac stays out of reach.
        let delay: TimeInterval = failedAttempts == 0 ? 0.5 : 3
        failedAttempts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.retryScheduled = false
            if self.connection == nil, self.pairing != nil, UIApplication.shared.applicationState == .active {
                self.connect()
            }
        }
    }

    /// Attaches to a session so its terminal can be shown.
    func open(_ id: SessionID) {
        guard controller?.session != id else { return }
        controller = makeController(for: id)
        foreignSize = nil
        // Attach with the size the session already has; ours follows after layout.
        connection?.send(.attach(session: id, size: session(id)?.size ?? .default, history: controller?.historyAsked ?? Self.historyToStartWith))
    }
}

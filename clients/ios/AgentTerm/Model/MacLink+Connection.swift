import AgentTermClient
import AgentTermProtocol
import SwiftUI

extension RoutedConnection {
    /// One from this device, not connected yet.
    static func fromHere(routes: [MacRoute], paired: RemoteWay?, port: UInt16, credential: AgentTermConnection.Credential) -> RoutedConnection {
        RoutedConnection(
            routes: routes, paired: paired, port: port, credential: credential, clientName: UIDevice.current.name,
            kind: UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone)
    }

    static func fromHere(to host: SavedHost) -> RoutedConnection {
        fromHere(routes: host.waysToReach, paired: host.way, port: host.port, credential: .token(host.token))
    }
}

/// The connection to one computer: made, lost and made again.
extension MacLink {
    /// - Parameter quietly: tried again by itself; that it is not reachable
    ///   stays said meanwhile.
    func connect(quietly: Bool = false) {
        guard connection == nil, !isGone else { return }
        if !quietly { status = .connecting }
        let connection = RoutedConnection.fromHere(to: host)
        self.connection = connection
        connection.onState = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connection === connection else { return }
                // Connected is said by `welcome`: a wrong token is only known after that.
                if case .closed(let reason) = state { self.closed(reason) }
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
        connection.onTunnel = { [ports] in ports.heard($0) }
        connection.connect()
    }

    private func closed(_ reason: String?) {
        connection = nil
        sessionsFresh = false
        openCreatedSession = false
        replaying = nil
        if status == .connected { sawItNow() } else { isLost = true }
        status = .offline(reason)
        files.lost()
        errands.lost(name) { connect() }
        if connection == nil { scheduleRetry() }
    }

    /// Keeps trying while the app is in front, so walking back into coverage
    /// reconnects without a tap.
    private func scheduleRetry() {
        guard !retryScheduled, !isGone else { return }
        retryScheduled = true
        let delay = RetryPace.delay(after: failedAttempts, isWatched: openSessionID != nil)
        failedAttempts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.retryScheduled = false
            if UIApplication.shared.applicationState == .active { self.connect(quietly: self.isLost) }
        }
    }

    /// The user asks for it, or looks at it: now, and said so.
    func retry() {
        failedAttempts = 0
        if connection == nil { connect() } else if status != .connected { status = .connecting }
    }

    /// Connects, or makes sure the connection is alive, without saying the
    /// app is in front: an answer from a notification is given from the
    /// background, and the computer goes on telling this iPhone through
    /// Apple (#278).
    func reach() {
        if let connection { connection.check() } else { connect() }
    }

    /// The list of sessions, said again: asked of a connection that is up, or
    /// said on connecting (#276).
    func askForSessions() {
        if status == .connected { connection?.send(.list) }
        reach()
    }

    /// The app left the front: the computer is told, and tells this iPhone
    /// through Apple from now on, as it does while the app sleeps (#190). A
    /// suspended app's connection may stay open, and what is sent over it is
    /// not seen until the app is in front again.
    func appLeft() {
        // What it lists may be old by the time a notification is answered.
        sessionsFresh = false
        guard status == .connected else { return }
        sawItNow()
        connection?.send(.deviceInBackground(true))
    }

    func appCameBack() {
        if status == .connected { connection?.send(.deviceInBackground(false)) }
        failedAttempts = 0
        // The connection the app left behind may have died while it was
        // away. Asked, so a dead one is replaced within seconds.
        reach()
    }

    /// For good: the computer is forgotten, or paired anew.
    func letGo() {
        isGone = true
        files.lost()
        connection?.close()
        connection = nil
        controller = nil
        foreignSize = nil
        status = .offline(nil)
    }
}

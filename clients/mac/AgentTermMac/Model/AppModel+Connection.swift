import AgentTermClient
import AgentTermHost
import AgentTermProtocol
import AgentTermTerminal
import AppKit
import SwiftUI

/// The connection to the host on screen: made, lost and made again.
extension AppModel {
    struct OtherBuildOfHost: Equatable {
        let release: String?
        let match: ProtocolMatch
    }

    static func otherBuild(release: String?, revision: String?, own: String? = AppVersion.hostRevision) -> OtherBuildOfHost? {
        guard let revision, let own, revision != own else { return nil }
        return OtherBuildOfHost(release: release, match: AppVersion.match(host: release))
    }

    /// Stops the host that is running and starts this app's own in its
    /// place. Its sessions end with it.
    func restartHost() {
        hostMatch = .same
        otherBuildOfHost = nil
        connectAttempts = 0
        host.restart { [weak self] in self?.notice = $0 }
    }

    /// The same for the host of another copy of the app.
    func replaceOtherHost() {
        if host.replaceOther() { connectAttempts = 0 }
    }

    /// Whichever of the two is meant by Restart Host, and a host that is
    /// not there is started: nothing would by itself once it was given up on.
    func restartHostInUse() {
        if case .otherCopysHost = host.other { replaceOtherHost() } else if !host.isBroken { restartHost() }
        if case .failed = status { reconnect() }
    }

    func connect() {
        let connection: RoutedConnection
        if let remote {
            connection = RoutedConnection(
                routes: remote.waysToReach, paired: remote.way, port: remote.port, credential: .token(remote.token), clientName: Self.ownName, kind: .mac)
        } else {
            guard let token = try? HostEnvironment.loadOrCreateToken() else {
                status = .failed("Could not read the pairing token.")
                return
            }
            connection = RoutedConnection(AgentTermConnection(host: "127.0.0.1", port: host.port, token: token, clientName: "Mac", kind: .mac))
        }
        self.connection = connection
        connection.onState = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connection === connection else { return }
                self.connectionChanged(state)
            }
        }
        // Only from the connection in use: one that was left for another
        // Mac may still have something on its way.
        connection.onMessage = { [weak self, weak connection] message in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connection === connection else { return }
                self.handle(message)
            }
        }
        connection.onOutput = { [weak self, weak connection] session, data in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connection === connection else { return }
                self.controllers[session]?.feed(data)
            }
        }
        connection.connect()
    }

    /// What is known about the host that was connected, which the next
    /// one says again for itself.
    func forgetHostState() {
        controllers.removeAll()
        replaying = []
        sessionsKnown = false
        keepAwake = nil
        startAtLogin = nil
        // The next host says its own; until then none of this one's shows.
        keepAwakeOptions = KeepAwakeOptions()
        hostVersion = 0
        hostMatch = .same
        otherBuildOfHost = nil
        failures = []
        notices.empty()
        tabLayoutKnown = false
        sessions = []
        stopPartWaits()
        foreignSizes = [:]
        sizeDrivers = [:]
        attachedInFull = []
        selectedSession = nil
    }

    private func connectionChanged(_ state: AgentTermConnection.State) {
        switch state {
        case .connecting:
            break
        case .connected:
            connectAttempts = 0
            status = .connected
            connection?.send(.agents(refresh: false))
            // Which program the host is can only be looked at on this Mac.
            if !isRemote { host.checkWhose() }
        case .closed(let reason):
            // Another Mac going out of reach is not its host dying.
            host.connectionClosed(wasInUse: wasConnected && !isRemote)
            wasConnected = false
            connection = nil
            forgetHostState()
            retryConnection(reason: reason)
        }
    }

    /// The daemon may simply not be running yet: start it, then keep trying
    /// for a few seconds before giving up.
    private func retryConnection(reason: String?) {
        if let remote {
            // Another Mac's host is not this app's to start. A few tries,
            // since most drops are over at once, then it is said.
            connectAttempts += 1
            guard connectAttempts <= 5 else {
                status = .failed(
                    "\(remote.name) cannot be reached\(reason.map { ": \($0)" } ?? ".") \(StateWords.reachAdvice(remote.name, ways: remote.waysToReach.map(\.way), device: "this Mac"))")
                return
            }
            status = .connecting
            DispatchQueue.main.asyncAfter(deadline: .now() + (connectAttempts == 1 ? 0.5 : 2)) { [weak self] in
                guard let self, self.connection == nil, self.remote?.id == remote.id else { return }
                self.connect()
            }
            return
        }
        if let why = host.startIfNeeded() {
            status = .failed(why)
            return
        }
        connectAttempts += 1
        guard connectAttempts <= 20 else {
            status = .failed(host.noAnswer(reason))
            return
        }
        status = .connecting
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.connection == nil else { return }
            self.connect()
        }
    }

    func reconnect() {
        connectAttempts = 0
        host.startOver(isOnScreen: !isRemote)
        status = .connecting
        connect()
    }
}

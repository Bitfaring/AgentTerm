import AgentTermClient
import AgentTermProtocol
import AgentTermTelemetry
import SwiftUI

/// The paired Macs: pairing with one, picking one, forgetting one.
extension PhoneModel {
    static let currentHostKey = "currentHost"

    /// A link from outside the app: asked first.
    func askToPair(with url: URL) {
        guard let info = PairingInfo(url: url) else { return pair(with: url, via: .link) }
        pairingAsked = info
    }

    /// The link that was asked about, said yes to.
    func pairAsked() {
        guard let info = pairingAsked else { return }
        pairingAsked = nil
        pair(with: info, via: .link)
    }

    /// A code scanned in the pairing screen, or a link from elsewhere.
    func pair(with url: URL, via way: TelemetryEvent.PairingWay = .scan) {
        guard let info = PairingInfo(url: url) else {
            Telemetry.shared.record(.pairingFailed(reason: .notACode))
            message = "That is not an AgentTerm pairing code. Show a new one on the computer and try again."
            return
        }
        pair(with: info, via: way)
    }

    /// Opens the pairing screen for one more Mac, or the offer of Pro.
    func pairAnother() {
        if ProStore.shared.isPro || hosts.isEmpty { showPairSheet = true } else { ProStore.shared.offer(from: .secondMac) }
    }

    private func pair(with info: PairingInfo, via way: TelemetryEvent.PairingWay) {
        guard ProPlan.mayPair(info.name, with: hosts.map(\.name), isPro: ProStore.shared.isPro) else {
            showPairSheet = false
            return ProStore.shared.offer(from: .secondMac)
        }
        Telemetry.shared.record(.pairingStarted(via: way))
        pairingFailureCounted = false
        // Another Mac comes on screen once paired (#282).
        liveActivity.leave()
        disconnect()
        message = nil
        pendingPairing = info
        isPairing = true
        // The code is only good for getting a token of our own, once.
        open(routes: MacRoute.inOrder(info.routes), paired: info.way, port: info.port, credential: .pairingCode(info.code))
    }

    func pair(withText text: String) {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            Telemetry.shared.record(.pairingFailed(reason: .notACode))
            message = "That is not an AgentTerm pairing code."
            return
        }
        pair(with: url, via: .pasted)
    }

    /// Shows another paired Mac. The connection moves with it.
    func select(_ host: SavedHost) {
        guard host.id != pairing?.id else { return }
        liveActivity.leave()
        disconnect()
        clearHostState()
        setCurrent(host)
        connect()
    }

    /// Picks a Mac from the list and goes into its tabs.
    func enter(_ host: SavedHost) {
        select(host)
        if connection == nil { connect() }
        path = []
        tab = "sessions"
        entered = true
    }

    /// Back to the list of Macs. The Mac that was on screen stays connected
    /// until another is picked, so coming back to it is instant.
    func showMacs() {
        entered = false
    }

    /// Forgets the Mac on screen and goes back to the list of Macs.
    func forgetMac() {
        if let pairing { forget(pairing) }
    }

    /// Forgets a paired Mac: its token is thrown away, and pairing again is
    /// the only way back to it.
    func forget(_ host: SavedHost) {
        let wasCurrent = host.id == pairing?.id
        // Its pushes would no longer open: the Mac is asked to stop them,
        // the one connected over its connection, another over one of its
        // own for the purpose; one that cannot be reached is said (#283).
        if wasCurrent, status == .connected { connection?.send(.pushUnregister) } else { tellToStopPushes(host) }
        PushKeys.delete(mac: host.id)
        widgets.forget(mac: host.id)
        PrivateFiles.remove(Self.inboxKey(host.id))
        hosts.removeAll { $0.id == host.id }
        PairingStore.shared.save(hosts)
        pruneDrafts(of: host.id, keeping: [])
        guard wasCurrent else { return }
        liveActivity.leave()
        disconnect()
        clearHostState()
        pendingPairing = nil
        isPairing = false
        entered = false
        setCurrent(hosts.first)
        if pairing != nil { connect() }
    }

    /// Connects to a Mac that is not on screen, with its token, only to ask
    /// it to stop its pushes to this iPhone (#283); said when it cannot be
    /// reached in a few seconds.
    private func tellToStopPushes(_ host: SavedHost) {
        let connection = RoutedConnection(
            routes: host.waysToReach, paired: host.way, port: host.port, credential: .token(host.token), clientName: UIDevice.current.name,
            kind: UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone)
        farewells[host.id] = connection
        connection.onMessage = { [weak self, weak connection] message in
            MainActor.assumeIsolated {
                guard case .welcome = message, let self, let connection, self.farewells[host.id] === connection else { return }
                connection.send(.pushUnregister)
                self.farewells[host.id] = nil
                // Time for it to go before the connection closes.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { connection.close() }
            }
        }
        connection.connect()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, let left = self.farewells[host.id], left === connection else { return }
            self.farewells[host.id] = nil
            left.close()
            self.message = PushWords.notToldToStop(host.name)
        }
    }

    /// Where the Mac on screen says it is reached, kept for when one of the
    /// ways does not work.
    func reached(by routes: [MacRoute]) {
        guard !routes.isEmpty, let index = hosts.firstIndex(where: { $0.id == pairing?.id }), hosts[index].routes != routes else { return }
        hosts[index].routes = routes
        pairing = hosts[index]
        PairingStore.shared.save(hosts)
    }

    func setCurrent(_ host: SavedHost?) {
        pairing = host
        resetSessionLayout()
        UserDefaults.standard.set(host?.id, forKey: Self.currentHostKey)
    }

    /// What was shown belongs to the Mac that is being left.
    func clearHostState() {
        // What was kept to send to the Mac left, or of it, is not the next
        // one's (#284): answers and opens wait for that Mac's sessions.
        pendingAnswers = []
        pendingPushAnswers = []
        pendingOpen = nil
        noticesTold = [:]
        keepAwake = nil
        startAtLogin = nil
        keepAwakeOptions = KeepAwakeOptions()
        hostVersion = 0
        hostMatch = .same
        failures = []
        sessions = []
        folders = []
        agents = []
        agentsLoaded = false
        accountUsage = [:]
        listing = nil
    }
}

import AgentTermClient
import AgentTermProtocol
import AgentTermTelemetry
import SwiftUI

/// Pairing with a computer, and forgetting one. The computers paired already
/// stay connected and on screen meanwhile.
extension PhoneModel {
    var isPairing: Bool { pairing != nil }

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
            return say("That is not an AgentTerm pairing code. Show a new one on the computer and try again.")
        }
        pair(with: info, via: way)
    }

    func pair(withText text: String) {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            Telemetry.shared.record(.pairingFailed(reason: .notACode))
            return say("That is not an AgentTerm pairing code.")
        }
        pair(with: url, via: .pasted)
    }

    /// Opens the pairing screen for one more computer, or the offer of Pro.
    func pairAnother() {
        if ProStore.shared.isPro || links.count < ProPlan.freeComputers { showPairSheet = true } else { ProStore.shared.offer(from: .oneMoreComputer) }
    }

    /// Does `show` once what closes over the app is gone: the question about
    /// a link, or the pairing sheet. iOS drops a sheet or an alert shown
    /// while another still closes, and then nothing would have been said.
    private func onceClear(_ show: @escaping @MainActor () -> Void) {
        Task {
            let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(100))
                let shown = sequence(first: window?.rootViewController) { $0?.presentedViewController }.prefix { $0 != nil }.compactMap { $0 }.dropFirst()
                if !shown.contains(where: { $0 is UIAlertController || $0.isBeingDismissed }) { break }
            }
            show()
        }
    }

    private func pair(with info: PairingInfo, via way: TelemetryEvent.PairingWay) {
        guard ProPlan.mayPair(info.name, with: links.map(\.name), isPro: ProStore.shared.isPro) else {
            showPairSheet = false
            return onceClear { ProStore.shared.offer(from: .oneMoreComputer) }
        }
        Telemetry.shared.record(.pairingStarted(via: way))
        wasRead()
        pairingConnection?.close()
        // The code is only good for getting a token of our own, once.
        let connection = RoutedConnection.fromHere(routes: MacRoute.inOrder(info.routes), paired: info.way, port: info.port, credential: .pairingCode(info.code))
        pairing = info
        pairingConnection = connection
        connection.onMessage = { [weak self, weak connection] message in
            MainActor.assumeIsolated {
                guard let self, let connection, self.pairingConnection === connection else { return }
                // Only its answer to the code is taken (#279).
                switch message {
                case .paired(_, let token): self.paired(with: info, token: token)
                case .error(let text, _): self.pairingRefused(text)
                default: break
                }
            }
        }
        connection.onState = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, self.pairingConnection === connection, case .closed(let reason) = state else { return }
                self.endPairing()
                Telemetry.shared.record(.pairingFailed(reason: .unreachable))
                let words =
                    reason == AgentTermConnection.localNetworkNotAllowed
                    ? AgentTermConnection.localNetworkNotAllowed
                    : "Could not reach the computer. \(RemoteWay.advice(info.routes.map(\.way), device: "this \(ThisDevice.name)", mac: "the computer"))"
                self.onceClear { self.say(words) }
            }
        }
        connection.connect()
    }

    private func endPairing() {
        let connection = pairingConnection
        pairingConnection = nil
        pairing = nil
        connection?.close()
    }

    private func pairingRefused(_ text: String) {
        endPairing()
        let reason: TelemetryEvent.PairingFailure
        switch text {
        case "invalid pairing code": reason = .expired
        case "malformed message": reason = .olderHost
        default: reason = .refused
        }
        Telemetry.shared.record(.pairingFailed(reason: reason))
        let words =
            reason == .expired
            ? "That pairing code has expired or was already used. Show a new one on the computer and try again." : HostErrorWords.words(for: text)
        onceClear { self.say(words) }
    }

    /// The computer took the code, and gave this iPhone a token of its own.
    private func paired(with info: PairingInfo, token: String) {
        endPairing()
        Telemetry.shared.record(.devicePaired)
        let saved = SavedHost(id: UUID().uuidString, host: info.host, port: info.port, name: info.name, token: token, way: info.way, routes: info.routes)
        // Pairing again with a computer replaces what was saved for it, and
        // what was kept under its former id goes (#283).
        for old in links where old.host.isSame(as: saved) { drop(old) }
        let link = add(saved)
        savePaired()
        showPairSheet = false
        link.connect()
        // Paired: iOS is asked now whether the app may notify, rather
        // than when the first agent is told of, which is shown with the
        // app open too (#66).
        if switches.tellsOfAgents { notifications.askOnce() }
        // One that was just paired is the one to look at, among the others.
        use(link)
        path = []
        tab = "sessions"
        filter = nil
    }

    /// Forgets a paired computer: its token is thrown away, and pairing again
    /// is the only way back to it.
    /// - Parameter isToldToStop: not one that forgot this iPhone itself.
    func forget(_ link: MacLink, isToldToStop: Bool = true) {
        // Its pushes would no longer open: it is asked to stop them, over its
        // connection or one made for the purpose; one that cannot be reached
        // is said (#283).
        if link.status == .connected {
            link.connection?.send(.pushUnregister)
        } else if isToldToStop {
            tellToStopPushes(link.host)
        }
        drop(link)
    }

    /// Connects to a computer, with its token, only to ask it to stop its
    /// pushes to this iPhone (#283); said when it cannot be reached in a few
    /// seconds.
    private func tellToStopPushes(_ host: SavedHost) {
        let connection = RoutedConnection.fromHere(to: host)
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
            self.say(PushWords.notToldToStop(host.name))
        }
    }
}

import AgentTermClient
import AgentTermProtocol
import AppKit
import SwiftUI

/// Other Macs, and the devices that reach this one.
extension AppModel {
    /// Opens the session a notice is about.
    func open(_ notice: AgentNotice) {
        notices.change { $0.remove(session: notice.session) }
        guard let session = sessions.first(where: { $0.id == notice.session }) else { return }
        // The session is in Sessions, wherever the window was.
        show(.sessions, toggling: false)
        select(session: session)
    }

    /// The session in front, for the iPhone to go on with.
    var handoff: SessionHandoff? {
        guard place == .sessions, let session = sessions.first(where: { $0.id == selectedSession }) else { return nil }
        return SessionHandoff(mac: remote?.name ?? Self.ownName, session: session)
    }

    /// Goes on with the session the iPhone had in front.
    func open(_ handoff: SessionHandoff) {
        pendingHandoff = handoff
        if handoff.mac != (remote?.name ?? Self.ownName) {
            if handoff.mac == Self.ownName {
                switchTo(nil)
            } else if let mac = remoteMacs.first(where: { $0.name == handoff.mac }) {
                switchTo(mac)
            }
        }
        if sessionsKnown { openPendingHandoff() }
    }

    func openPendingHandoff() {
        guard let handoff = pendingHandoff else { return }
        pendingHandoff = nil
        guard let session = handoff.session(in: sessions) else {
            notice = PushWords.sessionEnded
            return
        }
        if place != .sessions { show(.sessions) }
        select(session: session)
    }

    var isRemote: Bool { remote != nil }

    /// The name of the Mac on screen, for where "this Mac" would be wrong.
    var macName: String { remote?.name ?? "this Mac" }

    static let currentMacKey = "currentMac"

    /// Asked of the system once: it takes a while, and is asked for with
    /// every change of the window (`handoff`).
    static let ownName = Host.current().localizedName ?? "Mac"

    /// Shows another Mac, or this one again (nil). What was on screen
    /// belongs to the Mac that is left and goes with it.
    func switchTo(_ mac: RemoteMac?) {
        guard mac != remote else { return }
        let old = connection
        connection = nil
        old?.close()
        // The left Mac's notifications can no longer be answered from here (#301).
        macNotifications.removeAll(of: remote?.id ?? MacNotifications.thisMac)
        remote = mac
        UserDefaults.standard.set(mac?.id, forKey: Self.currentMacKey)
        forgetHostState()
        // Each Mac's tabs are its own: this Mac's are the ones saved here,
        // another Mac's come from its host. Not sent on, and not saved
        // over this Mac's.
        applyingHostLayout = true
        tabLayout = mac == nil ? Self.savedTabLayout() : TabLayout()
        applyingHostLayout = false
        // Each Mac's panes are kept here, apart (#69).
        workspaces = Self.savedWorkspaces(for: mac?.id)
        splits = Self.savedSplits(for: mac?.id)
        shownProject = ""
        folders = []
        selectedFolder = nil
        agents = []
        agentsLoaded = false
        accountUsage = [:]
        devices = []
        remoteWays = []
        host.left()
        lastError = nil
        browseListing = nil
        connectAttempts = 0
        status = .connecting
        connect()
    }

    /// Pairs with another Mac from the link its pairing window shows, and
    /// goes to it. The link holds a code that is traded for a token of
    /// this Mac's own.
    func pairMac(link: String) {
        guard !isPairingMac else { return }
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)), let info = PairingInfo(url: url) else {
            pairMacError = "That is not a pairing link. On the other computer, open Pair Device and copy the link under the code."
            return
        }
        pairMacError = nil
        isPairingMac = true
        let connection = RoutedConnection(
            routes: MacRoute.inOrder(info.routes), paired: info.way, port: info.port, credential: .pairingCode(info.code), clientName: Self.ownName, kind: .mac)
        pairingConnection = connection
        connection.onMessage = { [weak self, weak connection] message in
            MainActor.assumeIsolated {
                guard let self, let connection, self.pairingConnection === connection else { return }
                switch message {
                case .paired(_, let token):
                    self.pairingConnection = nil
                    connection.close()
                    self.isPairingMac = false
                    let mac = RemoteMac(id: UUID().uuidString, name: info.name, host: info.host, port: info.port, token: token, way: info.way, routes: info.routes)
                    // Pairing again with a Mac replaces what was kept for it.
                    self.remoteMacs.removeAll { $0.isSame(as: mac) }
                    self.remoteMacs.append(mac)
                    RemoteMacStore.save(self.remoteMacs)
                    self.showPairMac = false
                    self.switchTo(mac)
                case .error(let text, _):
                    self.pairMacError =
                        text == "invalid pairing code" ? "That link has expired or was already used. Show a new one on the other computer and try again." : text
                default:
                    break
                }
            }
        }
        connection.onState = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, self.pairingConnection === connection, case .closed = state else { return }
                self.pairingConnection = nil
                self.isPairingMac = false
                if self.pairMacError == nil {
                    self.pairMacError = "Could not reach \(info.name). \(RemoteWay.advice(info.routes.map(\.way), device: "this Mac", mac: info.name))"
                }
            }
        }
        connection.connect()
    }

    /// Where the other Mac on screen says it is reached, kept for when one
    /// of the ways does not work.
    func reached(by routes: [MacRoute]) {
        guard !routes.isEmpty, let id = remote?.id, let index = remoteMacs.firstIndex(where: { $0.id == id }), remoteMacs[index].routes != routes else { return }
        remoteMacs[index].routes = routes
        remote?.routes = routes
        RemoteMacStore.save(remoteMacs)
    }

    func cancelPairingMac() {
        let connection = pairingConnection
        pairingConnection = nil
        connection?.close()
        isPairingMac = false
        pairMacError = nil
    }

    /// Forgets a paired Mac: its token is thrown away, and pairing again
    /// is the only way back to it.
    func forget(_ mac: RemoteMac) {
        remoteMacs.removeAll { $0.id == mac.id }
        RemoteMacStore.save(remoteMacs)
        if remote?.id == mac.id { switchTo(nil) }
    }

    func browse(_ path: String?) {
        connection?.send(.listDirectory(path: path))
    }

    func addRemoteFolder(_ path: String) {
        connection?.send(.addFolder(path: path))
        pendingFolderSelection = path
        showBrowseFolders = false
    }

    /// Asks the host for a fresh pairing code. Earlier codes stop working.
    func requestPairingCode() {
        justPaired = nil
        pairingCode = nil
        connection?.send(.createPairingCode)
    }

    /// Asks the host what each way is like now.
    func checkRemoteWays() {
        connection?.send(.checkRemoteWays)
    }

    func setRemoteWay(_ way: RemoteWay, on: Bool) {
        connection?.send(.setRemoteWay(way, on: on))
    }

    /// Called when the pairing sheet closes: a code nobody is looking at
    /// should not keep working.
    func cancelPairingCode() {
        pairingCode = nil
        justPaired = nil
        connection?.send(.cancelPairingCode)
    }

    /// Takes a device's access away. It has to be paired again to come back.
    func revoke(_ device: DeviceInfo) {
        connection?.send(.revokeDevice(id: device.id))
    }

    var hostPort: UInt16 { host.port }
}

#if os(macOS)
import AgentTermProtocol
import Foundation
import Network

extension HostServer {
    /// An app connected to the host. Used on the host's queue.
    final class Client {
        let id: ClientID
        let connection: NWConnection
        /// The way it came; nil on the loopback interface.
        let way: RemoteWay?
        /// It asked where else this Mac is reached, and what it was told last.
        var asksForRoutes = false
        var routesTold: [MacRoute]?
        var isLocal: Bool { way == nil }
        /// Opens what it says and seals what it is told, once it has a
        /// channel (`SecureChannel`).
        var receiver: SecureReceiver?
        var sender: SecureSender?
        /// Its connections to web servers of this Mac, by its numbers.
        var tunnels: [UInt32: WebTunnelEnd] = [:]
        var filesBeingRead = 0
        /// What it called itself when it said hello: "Mac" for the Mac's own
        /// app, a device's name for a device.
        var name = ""
        /// It was refused and is being let go: nothing more of it is read.
        var refused = false
        /// What the device said it is (#157); nil when it did not.
        var kind: DeviceKind?
        var identity: DeviceRegistry.Identity?
        var attached: Set<SessionID> = []
        /// Sessions whose screen is being written out for this client, with
        /// the output that came since, sent once the screen is.
        var awaitingScreen: [SessionID: (attach: Int, output: [DataFrame])] = [:]
        /// A Mac app that says it is in front: someone is at the Mac.
        var inFront = false
        /// A device that says its app went to the background
        /// (`deviceInBackground`, #190): away, though iOS may keep its
        /// connection open while it is suspended. What it is told goes
        /// through Apple until it is in front again.
        var inBackground = false
        /// The same device connected again since (#233): this connection
        /// may be one the device left behind, say when it changed networks,
        /// which nothing told the host is gone. The newest one says whether
        /// the device is in front; this one counts as away.
        var superseded = false
        /// Away, as far as notices and the Live Activity go.
        var away: Bool { inBackground || superseded }
        /// Numbers the large messages sent in pieces.
        var nextMessage: UInt32 = 0
        /// Joins a large message the client sends in pieces (#289).
        var joiner = MessageParts.Joiner()
        /// A message of the client's refused as too large: its pieces left.
        var refusedMessage: UInt32?
        /// Bytes handed to the connection and not yet sent (#270).
        var unsent = 0
        /// The sessions whose output it is not sent while it does not read,
        /// with how far into each it has all (#270): it is caught up from
        /// there once it reads again.
        var behind: [SessionID: Int] = [:]

        var authenticated: Bool { identity != nil }
        /// The Mac's own apps may pair and revoke devices.
        var isAdmin: Bool { identity == .local }
        /// A paired device: the user's, from afar.
        var isDevice: Bool { if case .device = identity { return true } else { return false } }

        init(id: ClientID, connection: NWConnection, way: RemoteWay?) {
            self.id = id
            self.connection = connection
            self.way = way
        }
    }
}
#endif

#if os(macOS)
import AgentTermProtocol
import Foundation
import Network

/// The web servers of this Mac, looked at from a device: each connection the
/// device's browser makes is one the host makes here, its bytes carried over
/// the connection the device has already.
extension HostServer {
    func openWeb(port: Int, id: Int, for client: Client) {
        if let problem = refusal(of: port) { return send(.web(id: id, ports: [], problem: problem), to: client) }
        let roots = sessions.values.map(\.process.pid), own = Int(remote.port)
        let name = Host.current().localizedName ?? "the Mac"
        // Reached first as the page's own connections are.
        var end: WebTunnelEnd?
        var answered = false
        end = WebTunnelEnd(port: port, queue: queue) { [weak self, weak client] event in
            guard !answered else { return }
            switch event {
            case .connected, .closed:
                // Also once the device has gone, or it would stay open.
                answered = true
                end?.close()
                end = nil
            case .received, .took: return
            }
            guard let self, let client else { return }
            switch event {
            case .connected:
                self.work(for: client, { ListeningPorts.of(descendantsOf: roots).subtracting([port, own]).filter { $0 >= 1_024 }.sorted() }) { server, client, ports in
                    server.send(.web(id: id, ports: Array(ports.prefix(WebTunnel.mostPorts)), problem: nil), to: client)
                }
            case .closed: self.send(.web(id: id, ports: [], problem: WebWords.nothingListens(port, on: name)), to: client)
            case .received, .took: break
            }
        }
        end?.start()
    }

    /// This host's own port is not for a page: from here, it would be this
    /// Mac itself that connects.
    private func refusal(of port: Int) -> String? {
        guard (1...65_535).contains(port) else { return WebWords.nothingListens(port, on: "this computer") }
        return port == Int(remote.port) ? WebWords.notAllowed : nil
    }

    func openTunnel(_ id: UInt32, to port: Int, for client: Client) {
        guard client.tunnels[id] == nil, refusal(of: port) == nil, client.tunnels.count < WebTunnel.mostOpen else {
            return send(.tunnelClosed(id: id), to: client)
        }
        let end = WebTunnelEnd(port: port, queue: queue) { [weak self, weak client] event in
            guard let self, let client, client.tunnels[id] != nil else { return }
            switch event {
            case .connected: break
            case .received(let data): self.send(DataFrame(kind: .tunnel, session: id, payload: data), to: client)
            case .took(let bytes): self.send(.tunnelTook(id: id, bytes: bytes), to: client)
            case .closed:
                client.tunnels[id] = nil
                self.send(.tunnelClosed(id: id), to: client)
            }
        }
        // A terminal comes first on a slow network.
        end.mayRead = { [weak client] in (client?.unsent ?? 0) < WebTunnel.window }
        client.tunnels[id] = end
        end.start()
    }
}

/// One connection to a server on this Mac. Used on the host's queue.
final class WebTunnelEnd {
    enum Event {
        case connected
        case received(Data)
        case took(Int)
        case closed
    }

    private let port: NWEndpoint.Port
    private let queue: DispatchQueue
    private let tell: (Event) -> Void
    private var connection: NWConnection?
    /// A server may listen on one of the two only: Vite on ::1, as
    /// "localhost" is that first.
    private var addresses = ["127.0.0.1", "::1"]
    private var isConnected = false
    private var isReading = false
    private var isClosed = false
    /// Sent to the device and not said to be taken yet.
    private var untaken = 0
    /// Taken by the server and not told yet.
    private var untold = 0
    /// Came before there was a connection.
    private var early: [Data] = []
    var mayRead: () -> Bool = { true }

    init(port: Int, queue: DispatchQueue, tell: @escaping (Event) -> Void) {
        self.port = NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? 1
        self.queue = queue
        self.tell = tell
    }

    func start() {
        guard !isClosed else { return }
        guard !addresses.isEmpty else { return end() }
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        options.connectionTimeout = 5
        let connection = NWConnection(host: NWEndpoint.Host(addresses.removeFirst()), port: port, using: NWParameters(tls: nil, tcp: options))
        self.connection = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, connection === self.connection else { return }
            switch state {
            case .ready:
                self.isConnected = true
                self.tell(.connected)
                let early = self.early
                self.early = []
                for data in early { self.write(data) }
                self.goOn()
            // Refused.
            case .waiting, .failed:
                if self.isConnected { return self.end() }
                connection.cancel()
                self.start()
            default: break
            }
        }
        connection.start(queue: queue)
    }

    /// Bytes of the device's for the server.
    func send(_ data: Data) {
        guard !isClosed else { return }
        if isConnected { write(data) } else { early.append(data) }
    }

    private func write(_ data: Data) {
        connection?.send(
            content: data,
            completion: .contentProcessed { [weak self] error in
                guard let self, !self.isClosed else { return }
                if error != nil { return self.end() }
                self.untold += data.count
                guard self.untold >= WebTunnel.tellAfter else { return }
                self.tell(.took(self.untold))
                self.untold = 0
            })
    }

    func took(_ bytes: Int) {
        untaken = max(0, untaken - max(0, bytes))
        goOn()
    }

    /// Reads on from the server, when it may.
    func goOn() {
        guard isConnected, !isClosed, !isReading, untaken < WebTunnel.window, mayRead() else { return }
        isReading = true
        connection?.receive(minimumIncompleteLength: 1, maximumLength: min(WebTunnel.piece, WebTunnel.window - untaken)) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed else { return }
            self.isReading = false
            if let data, !data.isEmpty {
                self.untaken += data.count
                self.tell(.received(data))
            }
            if isComplete || error != nil { return self.end() }
            self.goOn()
        }
    }

    /// The server closed it, or there is none.
    private func end() {
        guard !isClosed else { return }
        close()
        tell(.closed)
    }

    func close() {
        isClosed = true
        connection?.cancel()
        connection = nil
        early = []
    }
}
#endif

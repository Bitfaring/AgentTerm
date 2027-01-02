import AgentTermProtocol
import Foundation
import Network

/// The computer's own web servers, on this device: while a page of one is
/// open, this device listens on its loopback, on the same port, and carries
/// each connection through the one it has with the computer.
///
/// On the same port, so that a page is at the address it was made for
/// ("localhost:3000"): its own links, its live reload and its calls to
/// another port of the computer work as they do there. WebKit asks no proxy
/// for "localhost", and development servers refuse a name they do not know
/// (both tried 2027-01-02). Nothing outside this device reaches a loopback
/// address, and it listens only until `close`.
public final class ComputerPorts: @unchecked Sendable {
    /// A connection of the page's, and its bytes on the way.
    private final class End {
        let id: UInt32
        let local: NWConnection
        /// Sent to the computer and not said to be taken yet.
        var untaken = 0
        /// Given to the page and not told yet.
        var untold = 0
        var isReading = false
        /// The server is done: closed once the page has it all.
        var isEnding = false
        var unwritten = 0

        init(id: UInt32, local: NWConnection) {
            self.id = id
            self.local = local
        }
    }

    private let computer: AgentTermConnection
    private let queue = DispatchQueue(label: "agentterm.ports")
    private var listeners: [Int: NWListener] = [:]
    private var ends: [UInt32: End] = [:]
    private var nextID = UInt32.random(in: 1...(1 << 30))
    private var isClosed = false

    /// Its `onTunnel` is to call `heard`.
    public init(through computer: AgentTermConnection) { self.computer = computer }

    /// Listens for a port of the computer's. Tells which one here has it: the
    /// same, or another when something on this device has that; nil when
    /// none could be had, or only the same would do.
    ///
    /// - Parameter before: The one that had it until now, which a page that
    ///   is open goes on with.
    public func open(_ port: Int, before: Int? = nil, onlyTheSame: Bool = false, then: @escaping @Sendable (Int?) -> Void) {
        queue.async { self.listen(on: before ?? port, for: port, orAnother: !onlyTheSame, then: then) }
    }

    public func open(_ port: Int, before: Int? = nil, onlyTheSame: Bool = false) async -> Int? {
        await withCheckedContinuation { told in open(port, before: before, onlyTheSame: onlyTheSame) { told.resume(returning: $0) } }
    }

    private func listen(on local: Int, for port: Int, orAnother: Bool, then: @escaping @Sendable (Int?) -> Void) {
        guard !isClosed, let number = NWEndpoint.Port(rawValue: UInt16(clamping: local)) else { return then(nil) }
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: options)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: number)
        guard let listener = try? NWListener(using: parameters) else { return then(nil) }
        listener.newConnectionHandler = { [weak self] in self?.accept($0, for: port) }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener else { return }
            switch state {
            case .ready:
                listener.stateUpdateHandler = nil
                if self.isClosed {
                    listener.cancel()
                    return then(nil)
                }
                self.listeners[port] = listener
                then(listener.port.map { Int($0.rawValue) })
            case .waiting, .failed:
                listener.stateUpdateHandler = nil
                listener.cancel()
                if orAnother { self.listen(on: 0, for: port, orAnother: false, then: then) } else { then(nil) }
            default: break
            }
        }
        listener.start(queue: queue)
    }

    private func accept(_ local: NWConnection, for port: Int) {
        guard !isClosed, ends.count < WebTunnel.mostOpen else { return local.cancel() }
        nextID &+= 1
        let end = End(id: nextID, local: local)
        ends[end.id] = end
        computer.send(.tunnelOpen(id: end.id, port: port))
        local.stateUpdateHandler = { [weak self, weak end] state in
            guard let self, let end else { return }
            switch state {
            case .ready: self.read(end)
            case .failed, .cancelled: self.drop(end)
            default: break
            }
        }
        local.start(queue: queue)
    }

    /// Reads on from the page, when the computer took enough.
    private func read(_ end: End) {
        guard !end.isReading, end.untaken < WebTunnel.window, ends[end.id] != nil else { return }
        end.isReading = true
        end.local.receive(minimumIncompleteLength: 1, maximumLength: min(WebTunnel.piece, WebTunnel.window - end.untaken)) { [weak self] data, _, isComplete, error in
            guard let self, self.ends[end.id] != nil else { return }
            end.isReading = false
            if let data, !data.isEmpty {
                end.untaken += data.count
                self.computer.sendTunnel(data, of: end.id)
            }
            if isComplete || error != nil { return self.drop(end) }
            self.read(end)
        }
    }

    /// Something of a connection, from the computer.
    public func heard(_ event: AgentTermConnection.TunnelEvent) {
        queue.async {
            switch event {
            case .received(let id, let data): if let end = self.ends[id] { self.write(data, to: end) }
            case .took(let id, let bytes):
                guard let end = self.ends[id] else { return }
                end.untaken = max(0, end.untaken - max(0, bytes))
                self.read(end)
            case .closed(let id):
                guard let end = self.ends[id] else { return }
                end.isEnding = true
                if end.unwritten == 0 { self.finish(end) }
            }
        }
    }

    private func write(_ data: Data, to end: End) {
        end.unwritten += data.count
        end.local.send(
            content: data,
            completion: .contentProcessed { [weak self] error in
                guard let self, self.ends[end.id] != nil else { return }
                end.unwritten -= data.count
                if error != nil { return self.drop(end) }
                if end.isEnding { return end.unwritten == 0 ? self.finish(end) : () }
                end.untold += data.count
                guard end.untold >= WebTunnel.tellAfter else { return }
                self.computer.send(.tunnelTook(id: end.id, bytes: end.untold))
                end.untold = 0
            })
    }

    /// The server closed it, and the page has all it said.
    private func finish(_ end: End) {
        guard ends.removeValue(forKey: end.id) != nil else { return }
        end.local.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in end.local.cancel() })
    }

    /// The page closed it.
    private func drop(_ end: End) {
        guard ends.removeValue(forKey: end.id) != nil else { return }
        end.local.cancel()
        computer.send(.tunnelClose(id: end.id))
    }

    public func close() {
        queue.async {
            self.isClosed = true
            for listener in self.listeners.values { listener.cancel() }
            self.listeners = [:]
            for end in self.ends.values { self.drop(end) }
        }
    }
}

/// Hands what comes of a computer's web servers to the page that is open, on
/// the thread it comes on.
public final class PortsInUse: @unchecked Sendable {
    private let lock = NSLock()
    private var ports: ComputerPorts?

    public init() {}

    /// What was in use until now is closed.
    public func use(_ ports: ComputerPorts?) {
        let before = lock.withLock {
            defer { self.ports = ports }
            return self.ports
        }
        if before !== ports { before?.close() }
    }

    public func heard(_ event: AgentTermConnection.TunnelEvent) { lock.withLock { ports }?.heard(event) }
}

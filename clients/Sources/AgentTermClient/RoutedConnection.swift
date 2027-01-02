import AgentTermProtocol
import Foundation

/// A connection to a Mac that may be reached by several ways: it takes the
/// one that works where the device is. They are tried in their order, each
/// with a head start over the next, and the first whose host proves to be the
/// paired Mac is used. Only that one is told the token or the pairing code.
///
/// Used on the main queue, where its callbacks come too.
public final class RoutedConnection: @unchecked Sendable {
    public var onState: ((AgentTermConnection.State) -> Void)?
    public var onMessage: ((ServerMessage) -> Void)?
    public var onOutput: ((SessionID, Data) -> Void)?
    /// As `AgentTermConnection.onTunnel`. Set before `connect`.
    public var onTunnel: ((AgentTermConnection.TunnelEvent) -> Void)?
    /// The connection itself, for what goes through it off the main queue (a
    /// tunnel's bytes). Nil until a way was found.
    public var direct: AgentTermConnection? { inUse }
    /// The way in use, once connected.
    public private(set) var route: MacRoute?

    /// How long a way has before the next is tried as well. A Mac on the same
    /// network answers well within it.
    var headStart: TimeInterval = 1

    private struct Attempt {
        let route: MacRoute?
        let connection: AgentTermConnection
        /// Its word that the device is not known is the Mac's own: nobody
        /// else can be on the way.
        let isTrusted: Bool
    }

    private let attempts: [Attempt]
    private var started = 0
    private var failed: Set<Int> = []
    private var inUse: AgentTermConnection?
    private var closed = false
    /// Sent before a way was found.
    private var waiting: [(AgentTermConnection) -> Void] = []
    /// Why the ways that failed did, said only when all have.
    private var error: (message: ServerMessage, isTrusted: Bool)?
    private var reasons: [Int: String] = [:]

    /// The one way there is: the host of this Mac.
    public init(_ connection: AgentTermConnection) {
        attempts = [Attempt(route: nil, connection: connection, isTrusted: true)]
    }

    /// - Parameter paired: how the Mac was paired. That way is spoken to as it
    ///   allows; the others the Mac named itself, so it can seal them all.
    public init(routes: [MacRoute], paired: RemoteWay?, port: UInt16, credential: AgentTermConnection.Credential, clientName: String, kind: DeviceKind?) {
        let paired = paired ?? .tailscale
        attempts = routes.map { route in
            let security: AgentTermConnection.Security = route.way == paired ? .init(way: route.way) : .required
            return Attempt(
                route: route,
                connection: AgentTermConnection(host: route.host, port: port, credential: credential, clientName: clientName, kind: kind, security: security),
                isTrusted: security == .whenKnown)
        }
    }

    public func connect() {
        onState?(.connecting)
        startNext()
    }

    private func startNext() {
        guard !closed, inUse == nil, started < attempts.count else { return }
        let index = started
        started += 1
        let connection = attempts[index].connection
        connection.onState = { [weak self] in self?.changed($0, at: index) }
        connection.onMessage = { [weak self] in self?.heard($0, at: index) }
        connection.onOutput = { [weak self] in self?.onOutput?($0, $1) }
        connection.onTunnel = onTunnel
        if attempts.count > 1 { connection.onReady = { [weak self] in self?.found(index) } }
        connection.connect()
        DispatchQueue.main.asyncAfter(deadline: .now() + headStart) { [weak self] in
            // Unless a failure has started it already.
            if let self, self.started == index + 1 { self.startNext() }
        }
    }

    /// The Mac answered this way: the others are let go.
    private func found(_ index: Int) {
        guard !closed, inUse == nil else { return }
        use(index)
        attempts[index].connection.proceed()
    }

    private func use(_ index: Int) {
        let chosen = attempts[index]
        inUse = chosen.connection
        route = chosen.route
        for (other, attempt) in attempts.enumerated() where other != index { letGo(attempt.connection) }
        for send in waiting { send(chosen.connection) }
        waiting = []
    }

    private func letGo(_ connection: AgentTermConnection) {
        connection.onState = nil
        connection.onMessage = nil
        connection.onOutput = nil
        connection.close()
    }

    private func changed(_ state: AgentTermConnection.State, at index: Int) {
        guard !closed else { return }
        switch state {
        case .connecting:
            break
        case .connected:
            if inUse == nil { use(index) }
            onState?(.connected)
        case .closed(let reason):
            if inUse != nil {
                closed = true
                onState?(.closed(reason: reason))
                return
            }
            failed.insert(index)
            reasons[index] = reason
            if failed.count == attempts.count {
                closed = true
                if let error { onMessage?(error.message) }
                onState?(.closed(reason: attempts.indices.lazy.compactMap { self.reasons[$0] }.first))
            } else if started == failed.count {
                startNext()
            }
        }
    }

    private func heard(_ message: ServerMessage, at index: Int) {
        guard !closed else { return }
        if inUse != nil || attempts.count == 1 { onMessage?(message); return }
        // Another way may still reach the Mac: on a network with others, one
        // of them may have answered in its place.
        if error == nil || (attempts[index].isTrusted && error?.isTrusted == false) { error = (message, attempts[index].isTrusted) }
    }

    private func whenFound(_ send: @escaping (AgentTermConnection) -> Void) {
        if let inUse { send(inUse) } else if !closed { waiting.append(send) }
    }

    public func send(_ message: ClientMessage) { whenFound { $0.send(message) } }

    public func sendInput(_ data: Data, to session: SessionID) { whenFound { $0.sendInput(data, to: session) } }

    public func check() { inUse?.check() }

    public func deliverWaiting() { attempts.first?.connection.deliverWaiting() }

    public func close() {
        guard !closed else { return }
        closed = true
        for attempt in attempts { letGo(attempt.connection) }
        DispatchQueue.main.async { self.onState?(.closed(reason: nil)) }
    }
}

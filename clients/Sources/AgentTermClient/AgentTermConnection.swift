import AgentTermProtocol
import Foundation
import Network

/// A WebSocket connection to an AgentTerm host. Works on macOS and iOS.
///
/// Built on Network.framework rather than URLSession: the host speaks plain
/// `ws://`, which App Transport Security would refuse for URLSession on iOS.
/// Beyond loopback, what it carries is sealed (`Security`, `SecureChannel`).
///
/// Callbacks are delivered on the main queue.
public final class AgentTermConnection: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case connecting
        case connected
        case closed(reason: String?)
    }

    /// How the connection introduces itself.
    public enum Credential: Equatable, Sendable {
        /// A token the host already knows: a paired device's, or the Mac's own.
        case token(String)
        /// A pairing code, to be traded for a token. The host answers with `paired`.
        case pairingCode(String)
    }

    /// Whether what is said is sealed by a channel of AgentTerm's own.
    public enum Security: Equatable, Sendable {
        /// Never: the Mac's own app, over loopback.
        case none
        /// When the host can: one of an earlier release is talked to as
        /// before. Only where nobody else can be on the way (Tailscale).
        case whenKnown
        /// Always, or not at all.
        case required

        public init(way: RemoteWay?) {
            self = (way ?? .tailscale).needsChannel ? .required : .whenKnown
        }
    }

    public var onState: ((State) -> Void)?
    public var onMessage: ((ServerMessage) -> Void)?
    public var onOutput: ((SessionID, Data) -> Void)?
    /// Bytes of a connection to a web server of the computer's. Called where
    /// they came, not on the main queue: they are many, and not the app's.
    public var onTunnel: ((TunnelEvent) -> Void)?

    /// Something of a connection to a web server of the computer's, by the
    /// number it was opened with.
    public enum TunnelEvent: Equatable, Sendable {
        case received(UInt32, Data)
        case took(UInt32, bytes: Int)
        case closed(UInt32)
    }

    private let credential: Credential
    private let clientName: String
    /// What this device is, said to the host (#157).
    private let kind: DeviceKind?
    private let security: Security
    private let connection: NWConnection
    /// The greeting sent and not answered yet. On `queue`.
    private var handshake: NoiseHandshake?
    /// Opens what the host sends, once there is a channel. On `queue`.
    private var receiver: SecureReceiver?
    /// Seals what is sent, once there is a channel. Under `waitingLock`, so
    /// that messages go in the order they were sealed.
    private var sender: SecureSender?
    /// How long a host has to answer the greeting before it is taken for one
    /// of an earlier release (`whenKnown`), which does not. Tests shorten it.
    var answerTimeout: TimeInterval = 3
    /// Held back by the system until the user lets the app use the local
    /// network. On `queue`.
    private var isHeldBack = false
    /// How long the user has to answer, and whether they are being asked.
    /// Set before `connect`, and only by tests.
    var permissionTimeout: TimeInterval = 45
    var asksForLocalNetwork: (NWConnection) -> Bool = { $0.currentPath?.unsatisfiedReason == .localNetworkDenied }
    private let queue = DispatchQueue(label: "agentterm.client")
    /// Set before `connect` when the same Mac is tried by several ways at
    /// once (`RoutedConnection`): told once the host could be greeted, and
    /// neither the token nor the code is said until `proceed`.
    var onReady: (() -> Void)?
    /// `proceed` was called. On `queue`.
    private var mayIntroduce = false
    /// Touched on the main queue only.
    private var closed = false
    /// It was said on this connection that a message could not be read.
    private var saidUnreadable = false
    /// Joins a large message sent in pieces (`MessageParts`).
    private var joiner = MessageParts.Joiner()

    /// What was sent before the host was greeted. An app asks for things
    /// on a timer, also while it is connecting, and the host closes a
    /// client whose first word is anything but its hello or its code: so
    /// these wait, and follow the greeting in the order they were sent.
    private var waiting: [(data: Data, opcode: NWProtocolWebSocket.Opcode)]? = []
    private let waitingLock = NSLock()
    /// Numbers the large messages sent in pieces; under `waitingLock`.
    private var nextMessage: UInt32 = 0
    /// The protocol the host said it is at, in its welcome; nil until then.
    /// Under `waitingLock`.
    private var hostProtocol: Int?

    /// Keeps what the host's welcome says of its protocol, before the
    /// welcome is handed on: what is sent in answer to it already goes by it.
    private func noteProtocol(of message: ServerMessage) {
        guard case .welcome(let version, _, _, _) = message else { return }
        waitingLock.lock()
        hostProtocol = version
        waitingLock.unlock()
    }

    // A connection that died without a word is the common case on a phone:
    // the network changed, the tunnel dropped, the app was asleep. Nothing
    // says so; what is sent simply goes nowhere, and TCP takes minutes to
    // give up. So the host is asked for a sign of life whenever it has been
    // quiet, and a connection that does not answer is closed here, which is
    // what lets the app connect again. All of this is on `queue`.
    private var heartbeat: DispatchSourceTimer?
    private var lastHeard = DispatchTime.now()
    private var lastTick = DispatchTime.now()
    private var pingSentAt: DispatchTime?
    /// Counts the bytes that arrive between two looks at the connection.
    private var arriving: NWConnection.PendingDataTransferReport?
    /// How often the connection is looked at, how long a quiet host is left
    /// alone, and how long it has to answer.
    /// Set before `connect`, and only by tests, which cannot wait this long.
    /// The host of the Mac the app runs on is asked far less often (`init`).
    var heartbeatInterval: TimeInterval = 2
    var quietBeforePing: TimeInterval = 4
    var pongTimeout: TimeInterval = 6

    private static let thisMac = "127.0.0.1"

    public convenience init(host: String, port: UInt16, token: String, clientName: String, kind: DeviceKind? = nil) {
        self.init(host: host, port: port, credential: .token(token), clientName: clientName, kind: kind)
    }

    public init(host: String, port: UInt16, credential: Credential, clientName: String, kind: DeviceKind? = nil, security: Security = .none) {
        self.security = security
        self.credential = credential
        self.clientName = clientName
        self.kind = kind
        // On this Mac there is no network to drop: a host that ends closes
        // the connection at once. Only one that hangs is still asked after,
        // seldom, so that an app nobody touches is left asleep.
        if host == Self.thisMac { (heartbeatInterval, quietBeforePing) = (10, 9) }

        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 8
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        tcp.noDelay = true
        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        webSocket.maximumMessageSize = 4 * 1024 * 1024
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
        // A URL endpoint, not host and port: the WebSocket handshake needs
        // the host header and path that only the URL form provides.
        var components = URLComponents()
        components.scheme = "ws"
        // An IPv6 address needs its brackets in a URL.
        components.host = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        components.port = Int(port)
        components.path = "/"
        connection = NWConnection(to: .url(components.url ?? URL(string: "ws://127.0.0.1/")!), using: parameters)
    }

    public func connect() {
        deliver { self.onState?(.connecting) }
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.isHeldBack = false
                if self.security == .none { self.introduce() } else { self.greet() }
                self.receive()
                self.startHeartbeat()
            case .waiting(let error), .failed(let error):
                if case .waiting = state, self.asksForLocalNetwork(self.connection) { return self.waitForPermission() }
                // `.waiting` covers "connection refused" and "no route". The
                // caller decides when to retry, so do not linger here.
                self.finish(reason: ConnectionReason.words(for: error))
            case .cancelled:
                self.finish(reason: nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    /// The first time an app reaches for the local network the system asks
    /// the user, and holds the connection back until they have answered.
    /// Closed then, pairing over the local network failed the first time
    /// while the question was still on screen. It is tried again until it is
    /// let through, or for `permissionTimeout`: a refusal is not told apart
    /// from a question that was not answered yet.
    private func waitForPermission() {
        if !isHeldBack {
            isHeldBack = true
            queue.asyncAfter(deadline: .now() + permissionTimeout) { [weak self] in
                guard let self, self.isHeldBack else { return }
                self.finish(reason: Self.localNetworkNotAllowed)
            }
        }
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.isHeldBack, case .waiting = self.connection.state else { return }
            self.connection.restart()
        }
    }

    public static let localNetworkNotAllowed =
        "AgentTerm may not use the local network on this device. Allow it in Settings, under Privacy & Security > Local Network, then try again."

    /// Asks the host for a channel. What says who this is, the token or the
    /// code, waits until there is one.
    private func greet() {
        let key: ChannelKey
        switch credential {
        case .token(let token): key = ChannelKey(token: token)
        case .pairingCode(let code): key = ChannelKey(pairingCode: code)
        }
        guard let started = try? SecureGreeting.start(key) else { return finish(reason: Self.notSecured) }
        handshake = started.handshake
        waitingLock.lock()
        transmit(started.message, opcode: .binary)
        waitingLock.unlock()
        queue.asyncAfter(deadline: .now() + answerTimeout) { [weak self] in
            guard let self, self.handshake != nil else { return }
            self.handshake = nil
            if self.security == .whenKnown { self.introduce() } else { self.finish(reason: Self.notSecured) }
        }
    }

    private static let notSecured = "A secure connection to the computer could not be made. Check that AgentTerm there is up to date, then try again."

    /// The host's answer to the greeting.
    private func answered(_ answer: Data, to handshake: NoiseHandshake) {
        self.handshake = nil
        do {
            let channel = try SecureGreeting.finish(handshake, answer: answer)
            receiver = SecureReceiver(channel)
            waitingLock.lock()
            sender = SecureSender(channel)
            waitingLock.unlock()
            introduce()
        } catch SecureGreeting.Failure.unknownKey {
            // Said in the open, so on a network with others anyone could
            // have said it: it is told, and nothing is forgotten for it.
            let text: String
            switch (credential, security) {
            case (.pairingCode, _): text = "invalid pairing code"
            case (.token, .whenKnown): text = "invalid token"
            case (.token, _): text = HostErrorWords.unknownDevice
            }
            deliver { if !self.closed { self.onMessage?(.error(text)) } }
            finish(reason: nil)
        } catch {
            finish(reason: Self.notSecured)
        }
    }

    /// Says who this is, then what was sent meanwhile.
    private func introduce() {
        if onReady != nil, !mayIntroduce { return deliver { if !self.closed { self.onReady?() } } }
        let greeting: ClientMessage
        switch credential {
        case .token(let token): greeting = .hello(token: token, client: clientName, kind: kind)
        case .pairingCode(let code): greeting = .pair(code: code, device: clientName, kind: kind)
        }
        // Under the lock, so nothing sent meanwhile gets in between.
        waitingLock.lock()
        transmit(MessageCoding.encode(greeting), opcode: .text)
        for message in waiting ?? [] { transmit(message.data, opcode: message.opcode) }
        waiting = nil
        waitingLock.unlock()
        deliver { if !self.closed { self.onState?(.connected) } }
    }

    /// Says who this is, after `onReady`.
    func proceed() {
        queue.async {
            self.mayIntroduce = true
            self.introduce()
        }
    }

    /// A host of an earlier release is sent nothing it does not have (#214):
    /// it would answer "malformed message", which says nothing the user can
    /// act on beyond what the apps already say of a host of another
    /// release. What it does not have is left unsent, here, for both apps.
    public func send(_ message: ClientMessage) {
        waitingLock.lock()
        let host = hostProtocol
        waitingLock.unlock()
        if let host, !message.isKnown(toHostAt: host) { return }
        let data = MessageCoding.encode(message)
        // Larger than a frame may be: in pieces, one after the other, as
        // the host sends its own (#289); a frame over the host's 4 MB
        // closed the connection without a word.
        waitingLock.lock()
        let id = nextMessage
        nextMessage &+= 1
        waitingLock.unlock()
        if let frames = MessageParts.frames(for: data, id: id) {
            for frame in frames { send(frame.encoded(), opcode: .binary) }
            return
        }
        send(data, opcode: .text)
    }

    public func sendInput(_ data: Data, to session: SessionID) {
        send(DataFrame(kind: .input, session: session, payload: data).encoded(), opcode: .binary)
    }

    public func sendTunnel(_ data: Data, of connection: UInt32) {
        send(DataFrame(kind: .tunnel, session: connection, payload: data).encoded(), opcode: .binary)
    }

    public func close() {
        finish(reason: nil)
    }

    /// Asks the host for a sign of life now. For when the app comes back to
    /// the front: the connection it left may no longer be one.
    public func check() {
        queue.async { [weak self] in
            guard let self, self.heartbeat != nil else { return }
            self.pingSentAt = nil
            self.ping()
        }
    }

    private func startHeartbeat() {
        lastHeard = .now()
        lastTick = .now()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + heartbeatInterval, repeating: heartbeatInterval, leeway: .milliseconds(Int(heartbeatInterval * 100)))
        timer.setEventHandler { [weak self] in self?.beat() }
        heartbeat = timer
        timer.resume()
    }

    private func beat() {
        let now = DispatchTime.now()
        let sinceTick = Self.seconds(from: lastTick, to: now)
        lastTick = now
        // A message is only heard of once all of it is here, and the answer
        // to a ping waits in line behind whatever the host is already
        // sending. Over a slow link a large message, a replay or a file,
        // takes longer than a ping is given, with the host alive all the
        // while. Bytes that keep arriving say so.
        let counted = arriving
        arriving = connection.startDataTransferReport()
        counted?.collect(queue: queue) { [weak self] report in
            guard let self, self.heartbeat != nil else { return }
            // So does a picture that is still going out: the ping waits
            // behind it. Once nobody answers, no more goes out than fits on
            // the way, and far more than a ping is asked for here.
            guard report.aggregatePathReport.receivedTransportByteCount > 0 || report.aggregatePathReport.sentTransportByteCount > Self.stillSending
            else { return }
            self.heard()
        }
        if sinceTick > heartbeatInterval * 3 {
            // The app was suspended in between. How long the host has been
            // quiet says nothing then: ask afresh and give it its time.
            pingSentAt = nil
            ping()
            return
        }
        if let sent = pingSentAt {
            if Self.seconds(from: sent, to: now) > pongTimeout { finish(reason: "The connection to the computer was lost.") }
        } else if Self.seconds(from: lastHeard, to: now) > quietBeforePing {
            ping()
        }
    }

    private static let stillSending: UInt64 = 4_096

    private func ping() {
        pingSentAt = .now()
        let metadata = NWProtocolWebSocket.Metadata(opcode: .ping)
        metadata.setPongHandler(queue) { [weak self] error in
            guard let self, error == nil else { return }
            self.heard()
        }
        let context = NWConnection.ContentContext(identifier: "ping", metadata: [metadata])
        connection.send(content: Data(), contentContext: context, completion: .idempotent)
    }

    /// Anything from the host is a sign of life, also a part of a message.
    /// A message from the host that could not be read is said, once a
    /// connection, as an error both apps show in their banner (#292):
    /// before, it was dropped and nothing said so.
    private func couldNotRead() {
        guard !saidUnreadable else { return }
        saidUnreadable = true
        deliver { if !self.closed { self.onMessage?(.error(HostErrorWords.unreadableMessage)) } }
    }

    private func heard() {
        lastHeard = .now()
        pingSentAt = nil
    }

    private static func seconds(from start: DispatchTime, to end: DispatchTime) -> TimeInterval {
        end.uptimeNanoseconds > start.uptimeNanoseconds ? TimeInterval(end.uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000_000 : 0
    }

    private func send(_ data: Data, opcode: NWProtocolWebSocket.Opcode) {
        waitingLock.lock()
        defer { waitingLock.unlock() }
        if waiting != nil {
            waiting?.append((data, opcode))
        } else {
            transmit(data, opcode: opcode)
        }
    }

    /// Under `waitingLock`: sealed messages open only in their order.
    private func transmit(_ data: Data, opcode: NWProtocolWebSocket.Opcode) {
        guard sender != nil else { return transmitAsIs(data, opcode: opcode) }
        do {
            for piece in try sender!.seal(data, isText: opcode == .text) { transmitAsIs(piece, opcode: .binary) }
        } catch {
            finish(reason: Self.notSecured)
        }
    }

    private func transmitAsIs(_ data: Data, opcode: NWProtocolWebSocket.Opcode) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: opcode)
        let context = NWConnection.ContentContext(identifier: "message", metadata: [metadata])
        connection.send(content: data, contentContext: context, completion: .idempotent)
    }

    private func receive() {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            if let error {
                self.finish(reason: ConnectionReason.words(for: error))
                return
            }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            self.heard()
            switch metadata?.opcode {
            case .text:
                // Nothing in the open is listened to where a channel is
                // needed: whoever is on the way could have put it there.
                guard self.receiver == nil, self.handshake == nil, self.security != .required else { break }
                self.received(data, isText: true)
            case .binary:
                if let handshake = self.handshake {
                    self.answered(data ?? Data(), to: handshake)
                } else if self.receiver != nil {
                    do {
                        if let message = try self.receiver!.open(data ?? Data()) { self.received(message.data, isText: message.isText) }
                    } catch {
                        return self.finish(reason: Self.notSecured)
                    }
                } else if self.security != .required {
                    self.received(data, isText: false)
                }
            case .close:
                self.finish(reason: nil)
                return
            default:
                // No metadata means the stream ended.
                if data == nil && context == nil {
                    self.finish(reason: nil)
                    return
                }
            }
            self.receive()
        }
    }

    private func received(_ data: Data?, isText: Bool) {
        if isText {
            if let data, let message = MessageCoding.decode(ServerMessage.self, from: data) {
                // In their order with the bytes, which do not wait for the main queue.
                if case .tunnelTook(let id, let bytes) = message { onTunnel?(.took(id, bytes: bytes)) }
                if case .tunnelClosed(let id) = message { onTunnel?(.closed(id)) }
                noteProtocol(of: message)
                deliver { if !self.closed { self.onMessage?(message) } }
            } else {
                couldNotRead()
            }
            return
        }
        guard let data, let frame = DataFrame(decoding: data) else { return }
        if frame.kind == .output {
            deliver { if !self.closed { self.onOutput?(frame.session, frame.payload) } }
        } else if frame.kind == .tunnel {
            onTunnel?(.received(frame.session, frame.payload))
        } else if let whole = joiner.add(frame) {
            // A large message, sent in pieces.
            if let message = MessageCoding.decode(ServerMessage.self, from: whole) {
                deliver { if !self.closed { self.onMessage?(message) } }
            } else {
                couldNotRead()
            }
        }
    }

    private func finish(reason: String?) {
        queue.async { [weak self] in
            self?.heartbeat?.cancel()
            self?.heartbeat = nil
        }
        deliver {
            guard !self.closed else { return }
            self.closed = true
            self.connection.cancel()
            self.onState?(.closed(reason: reason))
        }
    }

    /// What waits for the main thread, in order.
    private var undelivered: [() -> Void] = []
    private let undeliveredLock = NSLock()

    private func deliver(_ block: @escaping () -> Void) {
        let isFirst = undeliveredLock.withLock {
            undelivered.append(block)
            return undelivered.count == 1
        }
        if isFirst { DispatchQueue.main.async { self.deliverWaiting() } }
    }

    /// Delivers now what came already and waits for its turn on the main
    /// queue. Called on the main thread by an app that is about to draw its
    /// first window: what the window is to show may be here. What comes
    /// meanwhile has its own turn, so that a flood holds nothing up.
    public func deliverWaiting() {
        dispatchPrecondition(condition: .onQueue(.main))
        // One that delivers from within another's turn goes on where it is.
        if turn.isEmpty {
            turn = undeliveredLock.withLock {
                defer { undelivered = [] }
                return undelivered[...]
            }
        }
        while let next = turn.popFirst() { next() }
        // A slice keeps what was taken off it, and those hold the connection
        // and its last messages: a closed one never went (#374).
        turn = []
    }
    private var turn: ArraySlice<() -> Void> = []
}

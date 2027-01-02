#if os(macOS)
import AgentTermProtocol
import Foundation
import Network

/// The apps connected to the host: how one gets in, what it is sent, and how
/// one that does not read is kept from filling the host's memory.
extension HostServer {
    func accept(_ connection: NWConnection, way: RemoteWay?) {
        let client = Client(id: nextClientID, connection: connection, way: way)
        nextClientID += 1
        clients[client.id] = client
        connection.stateUpdateHandler = { [weak self, weak client] state in
            guard let self, let client else { return }
            switch state {
            case .failed, .cancelled: self.drop(client)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(from: client)

        // A client that never authenticates is not kept around.
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak client] in
            guard let self, let client, !client.authenticated else { return }
            self.close(client)
        }
    }

    /// Says in the host's log which message could not be read (#214): who
    /// sent it and its name, never what it held. Until then nothing told
    /// which message an app of another release had sent.
    static func logUnread(_ data: Data?, from client: String) {
        let key = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?.keys.first ?? ""
        let name = key.count <= 40 && !key.isEmpty && key.allSatisfy { $0.isLetter && $0.isASCII } ? key : "not a message"
        // The client's name as it gave it, on one line of the log (#266).
        let who = String(client.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }.prefix(40).map(Character.init))
        FileHandle.standardError.write(Data("agenttermd: a message from \(who.isEmpty ? "a client" : who) could not be read: \(name)\n".utf8))
    }

    private func receive(from client: Client) {
        client.connection.receiveMessage { [weak self, weak client] data, context, _, error in
            guard let self, let client else { return }
            if error != nil {
                self.drop(client)
                return
            }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            switch metadata?.opcode {
            case .text:
                // Once there is a channel nothing in the open is listened
                // to, nor where one is needed: let go without a word.
                if client.receiver != nil || client.way?.needsChannel == true {
                    self.close(client)
                    return
                }
                self.received(data, isText: true, from: client)
            case .binary:
                if client.receiver != nil {
                    do {
                        if let message = try client.receiver!.open(data ?? Data()) { self.received(message.data, isText: message.isText, from: client) }
                    } catch {
                        // Changed, repeated or out of its place.
                        self.close(client)
                        return
                    }
                } else if !client.authenticated, let data, let id = SecureGreeting.keyID(of: data) {
                    self.greeted(with: data, key: id, by: client)
                } else if client.way?.needsChannel == true {
                    self.close(client)
                    return
                } else {
                    self.received(data, isText: false, from: client)
                }
            case .close:
                self.drop(client)
                return
            default:
                break
            }
            if self.clients[client.id] != nil { self.receive(from: client) }
        }
    }

    /// A device asks for a channel, naming its key.
    private func greeted(with greeting: Data, key id: Data, by client: Client) {
        guard !client.refused else { return }
        guard let key = registry.channelKey(id: id) else {
            client.refused = true
            transmitAsIs(SecureGreeting.unknownKey, opcode: .binary, to: client)
            queue.asyncAfter(deadline: .now() + 0.2) { [weak self, weak client] in
                if let self, let client { self.close(client) }
            }
            return
        }
        guard let answer = try? SecureGreeting.answer(greeting, key: key) else { return close(client) }
        transmitAsIs(answer.message, opcode: .binary, to: client)
        client.receiver = SecureReceiver(answer.channel)
        client.sender = SecureSender(answer.channel)
    }

    private func received(_ data: Data?, isText: Bool, from client: Client) {
        guard isText else {
            if let data, let frame = DataFrame(decoding: data) { handle(frame, from: client) }
            return
        }
        // A host told to be of an earlier protocol (`--protocol-version`,
        // for tests) does not have what came after it, as the real
        // one of that release would not (#214).
        if let data, let message = MessageCoding.decode(ClientMessage.self, from: data), message.isKnown(toHostAt: configuration.protocolVersion) {
            handle(message, from: client)
        } else if !client.authenticated {
            // A peer that has not signed in is let go at once, and
            // nothing of it is written in the log (#266).
            refuse(client, "malformed message")
        } else {
            Self.logUnread(data, from: client.name)
            send(.error("malformed message"), to: client)
        }
    }

    func close(_ client: Client) {
        client.connection.cancel()
        drop(client)
    }

    private func drop(_ client: Client) {
        guard clients.removeValue(forKey: client.id) != nil else { return }
        client.connection.cancel()
        for tunnel in client.tunnels.values { tunnel.close() }
        client.tunnels = [:]
        if client.inFront { updateMacInUse() }
        for id in client.attached {
            guard let session = sessions[id] else { continue }
            arbitrate(session) { $0.remove(client.id) }
        }
        client.attached.removeAll()
        if case .device(let id) = client.identity {
            broadcastDevices()
            activity.wentAway(id)
        }
    }

    func send(_ message: ServerMessage, to client: Client) {
        let data = MessageCoding.encode(message)
        // Larger than a frame may be: in pieces, one after the other (#21).
        if let frames = MessageParts.frames(for: data, id: client.nextMessage) {
            client.nextMessage &+= 1
            for frame in frames { send(frame, to: client) }
            return
        }
        transmit(data, opcode: .text, to: client)
    }

    func send(_ frame: DataFrame, to client: Client) {
        transmit(frame.encoded(), opcode: .binary, to: client)
    }

    /// Past this much output waiting for a session's mirror, the program's
    /// output is no longer read until the mirror took half of it.
    static let mirrorMostBehind = 4 * 1024 * 1024

    /// How long after a session wrote its lines are packed.
    static let packingDelay = 3.0

    /// A client is no longer sent a session's output once this much is
    /// waiting to go to it, and is caught up once less than `caughtUpBelow`
    /// is (#270): a client that does not read, an iPhone suspended with its
    /// connection open, made the host keep all of it, 460 MB in 10 seconds
    /// of a program that prints, until the host was stopped.
    static let mostUnsent = 8 * 1024 * 1024

    static let caughtUpBelow = 1024 * 1024

    private func transmit(_ data: Data, opcode: NWProtocolWebSocket.Opcode, to client: Client) {
        guard client.sender != nil else { return transmitAsIs(data, opcode: opcode, to: client) }
        guard let pieces = try? client.sender!.seal(data, isText: opcode == .text) else { return close(client) }
        for piece in pieces { transmitAsIs(piece, opcode: .binary, to: client) }
    }

    private func transmitAsIs(_ data: Data, opcode: NWProtocolWebSocket.Opcode, to client: Client) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: opcode)
        let context = NWConnection.ContentContext(identifier: opcode == .text ? "text" : "binary", metadata: [metadata])
        let count = data.count
        client.unsent += count
        mostEverUnsent = max(mostEverUnsent, client.unsent)
        // Called on `queue`, which the connection runs on.
        client.connection.send(
            content: data, contentContext: context,
            completion: .contentProcessed { [weak self, weak client] _ in
                guard let self, let client else { return }
                client.unsent -= count
                if client.unsent < WebTunnel.window { for tunnel in client.tunnels.values { tunnel.goOn() } }
                if client.unsent < Self.caughtUpBelow, !client.behind.isEmpty { self.catchUp(client) }
            })
    }

    /// A client that reads again is sent what it missed of each session it
    /// fell behind in, from where it has all: nothing twice, nothing lost.
    /// What is no longer kept is sent as the screen, as on attaching.
    private func catchUp(_ client: Client) {
        let behind = client.behind
        client.behind = [:]
        for (id, have) in behind {
            guard let session = sessions[id], client.attached.contains(id) else { continue }
            if have >= 0, have <= session.written, session.written - have <= session.scrollback.count {
                sendReplay(session.scrollback.suffix(session.written - have), of: session, from: have, above: nil, to: client)
            } else {
                sendScreen(of: session, history: nil, to: client)
            }
        }
    }

    /// Who a client is, before anything else it asks: false when the
    /// message is about something else.
    func letIn(_ client: Client, with message: ClientMessage) -> Bool {
        if case .hello(let token, let name, let kind) = message {
            client.name = name
            client.kind = kind
            guard let identity = registry.authenticate(token: token, isLocal: client.isLocal, kind: kind) else {
                refuse(client, "invalid token")
                return true
            }
            admit(client, as: identity)
            return true
        }
        if case .pair(let code, let device, let kind) = message {
            client.kind = kind
            guard !client.authenticated, let paired = registry.redeem(code: code, deviceName: device, kind: kind) else {
                refuse(client, "invalid pairing code")
                return true
            }
            // The token is sent once, here. Only its hash is kept.
            send(.paired(device: paired.device.id, token: paired.token), to: client)
            admit(client, as: .device(id: paired.device.id))
            return true
        }
        return false
    }

    /// A device's access is taken away, and it is let go at once.
    func revoke(_ id: String) {
        guard registry.revoke(id) else { return }
        push.unregister(device: id)
        notices.forget(device: id)
        for other in clients.values where other.identity == .device(id: id) { close(other) }
        broadcastDevices()
    }

    /// Runs `job` off the server queue and hands its result back on it, if
    /// the client that asked is still connected.
    func work<T>(for client: Client, _ job: @escaping () -> T, then: @escaping (HostServer, Client, T) -> Void) {
        let id = client.id
        workQueue.async { [weak self] in
            let result = job()
            self?.queue.async {
                guard let self, let client = self.clients[id] else { return }
                then(self, client, result)
            }
        }
    }

    /// Tells the client why, then closes once the message had time to arrive.
    func refuse(_ client: Client, _ reason: String) {
        guard !client.refused else { return }
        client.refused = true
        send(.error(reason), to: client)
        queue.asyncAfter(deadline: .now() + 0.2) { [weak self, weak client] in
            if let self, let client { self.close(client) }
        }
    }

    private func admit(_ client: Client, as identity: DeviceRegistry.Identity) {
        client.identity = identity
        // A device is as its newest connection says (#233).
        if case .device = identity {
            for other in clients.values where other !== client && other.identity == identity { other.superseded = true }
        }
        send(
            .welcome(
                version: configuration.protocolVersion, host: Host.current().localizedName ?? "Mac", release: configuration.release,
                revision: configuration.revision), to: client)
        if case .device(let id) = identity {
            send(.pushState(push.state(of: id)), to: client)
        }
        send(.sessions(sessions.values.map(\.info).sorted { $0.id < $1.id }), to: client)
        // What it was not told of yet,
        // here or through Apple (#66).
        if noticeKey(of: client) != nil {
            tellUntold(client)
        }
        // What stopped before this client came, until someone has seen it.
        send(.failures(failures), to: client)
        if !accounts.list.isEmpty { send(.accountUsage(accounts.list), to: client) }
        send(.folders(folders), to: client)
        send(.tabLayout(tabLayout), to: client)
        send(.keepAwake(awake.isOn), to: client)
        send(.keepAwakeOptions(awake.options), to: client)
        send(.macInUse(macInUse), to: client)
        // What was seen on another device while this one was away, as far
        // as its agent still says it.
        noticesSeen = noticesSeen.filter { sessions[$0.key]?.info.state == $0.value }
        for (id, state) in noticesSeen { send(.noticeSeen(session: id, state: state), to: client) }
        send(shellSettingsMessage, to: client)
        if let item = configuration.loginItem { send(.startAtLogin(item.isOn), to: client) }
        if client.isAdmin {
            send(.devices(deviceList()), to: client)
        } else {
            broadcastDevices()
        }
    }

    func deviceList() -> [DeviceInfo] {
        let connected = Set(
            clients.values.compactMap { client -> String? in
                if case .device(let id) = client.identity { return id }
                return nil
            })
        return registry.devices(connected: connected)
    }

    /// Paired devices are the Mac's business only.
    private func broadcastDevices() {
        let list = deviceList()
        for client in clients.values where client.isAdmin {
            send(.devices(list), to: client)
        }
    }
}
#endif

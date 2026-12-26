import AgentTermProtocol
import Network
import XCTest

@testable import AgentTermClient
@testable import AgentTermHost

/// REMOTE-40..46: the ways a device reaches this Mac, and that what goes
/// over a network with others on it is sealed or does not go. ::1 stands in
/// for the Mac's address on the local network.
final class RemoteWaysTests: XCTestCase {
    private let token = "test-token-0123456789abcdef0123456789"
    private var folder: URL!
    private var server: HostServer!
    private var port: UInt16 = 0

    private final class Peer {
        let connection: AgentTermConnection
        var messages: [ServerMessage] = []
        var output = Data()
        var closed = false
        init(_ connection: AgentTermConnection) {
            self.connection = connection
            connection.onMessage = { [weak self] in self?.messages.append($0) }
            connection.onOutput = { [weak self] in self?.output.append($1) }
            connection.onState = { [weak self] in if case .closed = $0 { self?.closed = true } }
            connection.connect()
        }
        var welcomed: Bool { messages.contains { if case .welcome = $0 { return true } else { return false } } }
        var errors: [String] { messages.compactMap { if case .error(let text, _) = $0 { return text } else { return nil } } }
        var ways: [RemoteWayState]? { messages.reversed().lazy.compactMap { if case .remoteWays(let ways) = $0 { return ways } else { return nil } }.first }
        var code: String? { messages.reversed().lazy.compactMap { if case .pairingCode(let code, _) = $0 { return code } else { return nil } }.first }
        var token: String? { messages.lazy.compactMap { if case .paired(_, let token) = $0 { return token } else { return nil } }.first }
    }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("remote-ways-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try startHost()
    }

    override func tearDown() {
        server.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    private func startHost() throws {
        var configuration = HostServer.Configuration(port: 0, token: token, listenOnTailscale: true, detectAgents: { [] })
        configuration.tailscaleInterval = 0.3
        configuration.tailscaleAddress = { nil }
        configuration.localAddresses = { ["::1"] }
        configuration.remoteWaysFile = folder.appendingPathComponent("remote-ways.json")
        configuration.devicesFile = folder.appendingPathComponent("devices.json")
        server = HostServer(configuration: configuration)
        port = try server.start()
    }

    private func wait(_ what: String, timeout: TimeInterval = 8, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)")
    }

    private func mac() -> Peer {
        let peer = Peer(AgentTermConnection(host: "127.0.0.1", port: port, token: token, clientName: "Mac"))
        wait("the Mac's app connected") { peer.welcomed }
        return peer
    }

    private func device(_ credential: AgentTermConnection.Credential, security: AgentTermConnection.Security = .required) -> Peer {
        Peer(AgentTermConnection(host: "[::1]", port: port, credential: credential, clientName: "iPhone", kind: .iphone, security: security))
    }

    private func turnOn(_ mac: Peer) {
        mac.connection.send(.setRemoteWay(.local, on: true))
        wait("the way is on") { mac.ways?.first { $0.way == .local }?.on == true }
    }

    private func pair(_ mac: Peer) throws -> (device: Peer, token: String) {
        mac.connection.send(.createPairingCode)
        wait("a code") { mac.code != nil }
        let phone = device(.pairingCode(try XCTUnwrap(mac.code)))
        wait("paired") { phone.token != nil && phone.welcomed }
        return (phone, try XCTUnwrap(phone.token))
    }

    func testTheLocalNetworkIsListenedOnOnlyOnceTheUserChoseIt() throws {
        let mac = mac()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let early = device(.token("any"))
        wait("nobody there") { early.closed }
        mac.connection.send(.checkRemoteWays)
        wait("the ways told") { mac.ways != nil }
        let local = try XCTUnwrap(mac.ways?.first { $0.way == .local })
        XCTAssertFalse(local.on)
        XCTAssertEqual(local.readiness, .ready)
        XCTAssertEqual(mac.ways?.map(\.way), RemoteWay.allCases)
        XCTAssertEqual(mac.ways?.first { $0.way == .tailscale }?.on, true, "the way there was before a choice")
    }

    func testADevicePairsAndComesBackOverTheLocalNetwork() throws {
        let mac = mac()
        turnOn(mac)
        let (phone, deviceToken) = try pair(mac)
        phone.connection.close()

        // Again with its token, and a session's output larger than one of
        // the channel's messages, whole and in order.
        let back = device(.token(deviceToken))
        wait("back") { back.welcomed }
        back.connection.send(.create(CreateRequest(command: "seq 1 60000; sleep 30", cwd: folder.path, title: "numbers")))
        wait("a session") { mac.messages.contains { if case .sessions(let list) = $0 { return !list.isEmpty } else { return false } } }
        let session = try XCTUnwrap(mac.messages.compactMap { message -> SessionInfo? in if case .sessions(let list) = message { return list.first } else { return nil } }.first)
        back.connection.send(.attach(session: session.id, size: TermSize(cols: 80, rows: 24)))
        wait("the last number", timeout: 15) { String(decoding: back.output.suffix(400), as: UTF8.self).contains("60000") }
        // It may do no more than over Tailscale.
        back.connection.send(.setRemoteWay(.mesh, on: true))
        wait("refused") { back.errors.contains("not allowed") }
    }

    /// What a paired device's token opens on Tailscale it does not open in
    /// the open on a network with others.
    func testNothingInTheOpenIsAnsweredOnTheLocalNetwork() throws {
        let mac = mac()
        turnOn(mac)
        let (_, deviceToken) = try pair(mac)
        for credential in [AgentTermConnection.Credential.token(deviceToken), .token(token)] {
            let open = device(credential, security: .none)
            wait("let go") { open.closed }
            XCTAssertTrue(open.messages.isEmpty, "answered: \(open.messages)")
        }
        // The Mac's own token is no device's, sealed or not.
        let own = device(.token(token))
        wait("not known") { own.closed }
        XCTAssertFalse(own.welcomed)
    }

    func testADeviceThatWasRemovedIsToldAndForgetsNothingByItself() throws {
        let mac = mac()
        turnOn(mac)
        let (phone, deviceToken) = try pair(mac)
        wait("listed") { mac.messages.contains { if case .devices(let list) = $0 { return !list.isEmpty } else { return false } } }
        let listed = try XCTUnwrap(mac.messages.reversed().compactMap { message -> DeviceInfo? in if case .devices(let list) = message { return list.first } else { return nil } }.first)
        mac.connection.send(.revokeDevice(id: listed.id))
        wait("let go") { phone.closed }
        let back = device(.token(deviceToken))
        wait("told") { back.closed }
        XCTAssertEqual(back.errors, [HostErrorWords.unknownDevice])
        let used = device(.pairingCode(try XCTUnwrap(mac.code)))
        wait("told of the code") { used.closed }
        XCTAssertEqual(used.errors, ["invalid pairing code"])
    }

    func testTurningAWayOffLetsItsDevicesGoAndIsKept() throws {
        let mac = mac()
        turnOn(mac)
        let (phone, deviceToken) = try pair(mac)
        server.stop()
        try startHost()
        let again = self.mac()
        var back = device(.token(deviceToken))
        let deadline = Date().addingTimeInterval(6)
        while !back.welcomed, Date() < deadline {
            if back.closed { back = device(.token(deviceToken)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(back.welcomed, "the way was not kept over a restart")
        again.connection.send(.setRemoteWay(.local, on: false))
        wait("let go") { back.closed }
        let late = device(.token(deviceToken))
        wait("nobody there") { late.closed }
        XCTAssertFalse(late.welcomed)
        withExtendedLifetime(phone) {}
    }

    /// A host of an earlier release does not answer a greeting: over
    /// Tailscale it is then talked to as before, and elsewhere not at all.
    func testAHostOfAnEarlierReleaseIsStillReachedOverTailscaleOnly() throws {
        let webSocket = NWProtocolWebSocket.Options()
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
        let listener = try NWListener(using: parameters)
        let lock = NSLock()
        var heard: [String] = []
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            func next() {
                connection.receiveMessage { data, context, _, error in
                    guard error == nil, let data else { return }
                    let opcode = (context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata)?.opcode
                    lock.lock()
                    heard.append(opcode == .text ? "hello" : "greeting")
                    lock.unlock()
                    next()
                }
            }
            next()
        }
        listener.start(queue: .global())
        defer { listener.cancel() }
        wait("listening") { (listener.port?.rawValue ?? 0) != 0 }
        func said() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return heard
        }
        for (security, expected) in [(AgentTermConnection.Security.required, ["greeting"]), (.whenKnown, ["greeting", "hello"])] {
            lock.lock()
            heard = []
            lock.unlock()
            let connection = AgentTermConnection(
                host: "127.0.0.1", port: try XCTUnwrap(listener.port?.rawValue), credential: .token("secret"), clientName: "iPhone", security: security)
            connection.answerTimeout = 0.4
            let peer = Peer(connection)
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            XCTAssertEqual(said(), expected)
            XCTAssertEqual(peer.closed, security == .required)
            connection.close()
        }
    }

    func testWhichAddressIsWhichWays() {
        func at(_ interface: String, _ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> InterfaceAddress {
            InterfaceAddress(interface: interface, value: a << 24 | b << 16 | c << 8 | d)
        }
        let found = [
            at("lo0", 127, 0, 0, 1), at("en0", 192, 168, 1, 3), at("en5", 10, 0, 0, 7), at("en6", 172, 20, 0, 2), at("en7", 203, 0, 113, 9),
            at("en8", 169, 254, 3, 3), at("utun3", 10, 8, 0, 2), at("utun4", 100, 109, 201, 17), at("utun6", 100, 96, 0, 12),
        ]
        XCTAssertEqual(LocalNetwork.addresses(among: found), ["192.168.1.3", "10.0.0.7", "172.20.0.2"], "a public address or a tunnel's was taken")
        func mesh(own: Set<String>?, installed: Bool = true, tailscale: Bool = true) -> String? {
            CloudflareMesh.address(among: found, installed: installed, tailscaleOwn: own, tailscaleInstalled: tailscale)
        }
        XCTAssertEqual(mesh(own: ["100.109.201.17"]), "100.96.0.12")
        XCTAssertNil(mesh(own: nil), "whose address it is was guessed")
        XCTAssertNil(mesh(own: ["100.109.201.17"], installed: false))
        XCTAssertEqual(CloudflareMesh.address(among: [found[8]], installed: true, tailscaleOwn: nil, tailscaleInstalled: false), "100.96.0.12")
    }
}

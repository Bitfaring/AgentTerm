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

    private func startHost(tailscale: @escaping () -> String? = { nil }) throws {
        var configuration = HostServer.Configuration(port: 0, token: token, listenOnTailscale: true, detectAgents: { [] })
        configuration.tailscaleInterval = 0.3
        configuration.tailscaleAddress = tailscale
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

    /// REMOTE-40: nothing has to be turned on to pair.
    func testEveryWayIsOnUntilTheUserTurnsItOff() throws {
        let mac = mac()
        mac.connection.send(.checkRemoteWays)
        wait("the ways told") { mac.ways != nil }
        XCTAssertEqual(mac.ways?.map(\.way), RemoteWay.allCases)
        XCTAssertEqual(mac.ways?.map(\.on), [true, true])
        XCTAssertEqual(mac.ways?.first?.route, MacRoute(way: .local, host: "::1"))
        // Unknown, it is told so and gets nothing else.
        wait("it listens") {
            let early = device(.token("any"))
            wait("an end", timeout: 2) { early.closed }
            return early.errors == [HostErrorWords.unknownDevice]
        }
    }

    /// What protocol 46 kept: the ways that were on, Tailscale alone from the start.
    func testWhatAnEarlierReleaseKeptOfTheWays() throws {
        for (kept, expected) in [(#"["local","mesh"]"#, [true, false]), (#"["tailscale"]"#, [true, true]), (#"{"local":false}"#, [false, true])] {
            server.stop()
            try Data(kept.utf8).write(to: folder.appendingPathComponent("remote-ways.json"))
            try startHost()
            let mac = mac()
            mac.connection.send(.checkRemoteWays)
            wait("the ways told") { mac.ways != nil }
            XCTAssertEqual(mac.ways?.map(\.on), expected, kept)
        }
    }

    // MARK: Several ways at once

    private final class Routed {
        let connection: RoutedConnection
        var messages: [ServerMessage] = []
        var states: [AgentTermConnection.State] = []
        init(_ connection: RoutedConnection) {
            self.connection = connection
            connection.onMessage = { [weak self] in self?.messages.append($0) }
            connection.onState = { [weak self] in self?.states.append($0) }
            connection.connect()
        }
        var welcomes: Int { messages.filter { if case .welcome = $0 { return true } else { return false } }.count }
        var isClosed: Bool { states.contains { if case .closed = $0 { return true } else { return false } } }
        var errors: [String] { messages.compactMap { if case .error(let text, _) = $0 { return text } else { return nil } } }
        var token: String? { messages.lazy.compactMap { if case .paired(_, let token) = $0 { return token } else { return nil } }.first }
        var routes: [MacRoute]? { messages.reversed().lazy.compactMap { if case .routes(let routes) = $0 { return routes } else { return nil } }.first }
    }

    /// 127.0.0.1 stands in for the Mac's address on Tailscale.
    private let near = MacRoute(way: .local, host: "::1")
    private let far = MacRoute(way: .tailscale, host: "127.0.0.1")
    /// Kept for documentation (RFC 5737): nothing ever answers there.
    private let nowhere = MacRoute(way: .local, host: "192.0.2.1")

    private func routed(_ routes: [MacRoute], _ credential: AgentTermConnection.Credential) -> Routed {
        Routed(RoutedConnection(routes: routes, paired: .local, port: port, credential: credential, clientName: "iPhone", kind: .iphone))
    }

    /// REMOTE-48: the local network is used where it reaches the Mac, and the
    /// other way by itself where it does not.
    func testADeviceTakesTheWayThatWorks() throws {
        let mac = mac()
        turnOn(mac)
        let (first, token) = try pair(mac)
        first.connection.close()

        let home = routed([near, far], .token(token))
        wait("welcomed at home") { home.welcomes == 1 }
        XCTAssertEqual(home.connection.route, near)
        home.connection.close()

        let away = routed([nowhere, far], .token(token))
        wait("welcomed away", timeout: 4) { away.welcomes == 1 }
        XCTAssertEqual(away.connection.route, far)
        // The way left behind says nothing later on.
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(away.states, [.connecting, .connected])
        // What was sent while it looked arrives, once.
        let early = routed([nowhere, far], .token(token))
        early.connection.send(.routes)
        wait("an answer to what was sent early") { early.routes != nil }

        // Turned off on the Mac: nobody listens there, and the other is taken at once.
        mac.connection.send(.setRemoteWay(.local, on: false))
        wait("off") { mac.ways?.first?.on == false }
        let after = routed([near, far], .token(token))
        wait("welcomed once it is off", timeout: 2) { after.welcomes == 1 }
        XCTAssertEqual(after.connection.route, far)
    }

    /// REMOTE-49: one code holds every way, and works once whichever is taken.
    func testACodePairsByTheWayThatWorks() throws {
        let mac = mac()
        for routes in [[nowhere, far], [near, far], [far]] {
            mac.messages = []
            mac.connection.send(.createPairingCode)
            wait("a code") { mac.code != nil }
            let code = try XCTUnwrap(mac.code)
            let phone = routed(routes, .pairingCode(code))
            wait("paired") { phone.token != nil && phone.welcomes == 1 }
            XCTAssertEqual(phone.errors, [])
            let again = routed(routes, .pairingCode(code))
            wait("refused", timeout: 20) { again.isClosed }
            XCTAssertNil(again.token)
            XCTAssertEqual(again.errors, ["invalid pairing code"], "said once, however many ways said it")
        }
    }

    /// REMOTE-50: on a network with others one of them may be at the Mac's
    /// name. It is told neither token nor code, and does not keep the device
    /// from the Mac.
    func testAnotherMachineAtTheMacsAddressIsPassedBy() throws {
        let mac = mac()
        mac.connection.send(.setRemoteWay(.local, on: false))
        wait("off") { mac.ways?.first?.on == false }
        mac.connection.send(.createPairingCode)
        wait("a code") { mac.code != nil }
        let phone = routed([far], .pairingCode(try XCTUnwrap(mac.code)))
        wait("paired") { phone.token != nil }
        let token = try XCTUnwrap(phone.token)

        for answer in [SecureGreeting.unknownKey, Data(repeating: 7, count: 48), nil] {
            let lock = NSLock()
            var heard: [Data] = []
            let impostor = try RemoteListeners.listener(on: "::1", port: port) { connection in
                connection.start(queue: .global())
                func next() {
                    connection.receiveMessage { data, _, _, error in
                        guard error == nil, let data else { return }
                        lock.withLock { heard.append(data) }
                        if let answer {
                            let context = NWConnection.ContentContext(identifier: "answer", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])
                            connection.send(content: answer, contentContext: context, completion: .idempotent)
                        }
                        next()
                    }
                }
                next()
            }
            impostor.start(queue: .global())
            wait("the other machine listens") { impostor.state == .ready }
            let back = routed([near, far], .token(token))
            wait("the Mac itself", timeout: 4) { back.welcomes == 1 }
            XCTAssertEqual(back.connection.route, far)
            XCTAssertEqual(back.errors, [])
            XCTAssertEqual(lock.withLock { heard.count }, 1, "more than the greeting was said to it")
            XCTAssertFalse(lock.withLock { heard.contains { $0.range(of: Data(token.utf8)) != nil } })
            back.connection.close()
            impostor.cancel()
            wait("it is gone") { impostor.state == .cancelled }
        }
    }

    /// REMOTE-51: a connected device is told where else the Mac is, and again
    /// when that changes.
    func testADeviceIsToldWhereElseTheMacIs() throws {
        let mac = mac()
        turnOn(mac)
        let (phone, _) = try pair(mac)
        var told: [[MacRoute]] { phone.messages.compactMap { if case .routes(let routes) = $0 { return routes } else { return nil } } }
        phone.connection.send(.routes)
        wait("told") { told.count == 1 }
        XCTAssertEqual(told, [[near]])
        // Asked by the Mac's app every few seconds: nothing new, nothing said.
        mac.connection.send(.checkRemoteWays)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        XCTAssertEqual(told.count, 1)
        // The Mac's own app has no use for it.
        mac.connection.send(.routes)
        wait("refused") { mac.errors.contains("not allowed") }

        // Tailscale connects on the Mac while nobody asks for anything.
        server.stop()
        let lock = NSLock()
        var tailscale: String?
        try startHost { lock.withLock { tailscale } }
        let again = self.mac()
        again.connection.send(.setRemoteWay(.local, on: false))
        again.connection.send(.createPairingCode)
        wait("a code") { again.code != nil }
        let away = routed([far], .pairingCode(try XCTUnwrap(again.code)))
        away.connection.send(.routes)
        wait("told there is none") { away.routes == [] }
        lock.withLock { tailscale = "::1" }
        wait("told of it") { away.routes == [MacRoute(way: .tailscale, host: "::1")] }
        withExtendedLifetime(phone) {}
    }

    /// A Mac paired over Cloudflare Mesh, which 0.16.0's betas had, does not
    /// take the others with it.
    func testAListWithAMacOfAWayThatIsGoneStillReads() {
        let list = """
            [{"id":"1","host":"a.local","port":1,"name":"A","token":"t","way":"local"},{"id":"2","host":"100.96.0.1","port":1,"name":"B","token":"t","way":"mesh"},
             {"id":"3","host":"c.ts.net","port":1,"name":"C","token":"t"}]
            """
        XCTAssertEqual(PairedMacList.decode(SavedHost.self, from: Data(list.utf8))?.map(\.name), ["A", "C"])
        XCTAssertNil(PairedMacList.decode(SavedHost.self, from: Data("{}".utf8)))
    }

    func testWhichPairedMacIsTheSame() {
        func saved(_ way: RemoteWay?, _ host: String, _ routes: [MacRoute]? = nil, port: UInt16 = 1) -> SavedHost {
            SavedHost(id: UUID().uuidString, host: host, port: port, name: "Mac", token: "t", way: way, routes: routes)
        }
        let local = MacRoute(way: .local, host: "mac.local"), tailscale = MacRoute(way: .tailscale, host: "mac.ts.net")
        let both = saved(.local, "mac.local", [tailscale, local])
        XCTAssertEqual(both.waysToReach, [local, tailscale])
        XCTAssertEqual(saved(.local, "old.local", [local]).waysToReach, [local], "a name the Mac no longer has")
        XCTAssertEqual(saved(.local, "mac.local", [tailscale]).waysToReach, [local, tailscale], "where it was paired is kept")
        XCTAssertEqual(saved(nil, "mac.ts.net").waysToReach, [tailscale], "paired before there was a choice")
        XCTAssertTrue(both.isSame(as: saved(nil, "mac.ts.net")))
        XCTAssertFalse(both.isSame(as: saved(nil, "mac.ts.net", port: 2)))
        XCTAssertFalse(both.isSame(as: saved(.local, "mac.local", [MacRoute(way: .tailscale, host: "work.ts.net")])), "two Macs of one name on two networks")
        XCTAssertFalse(saved(.local, "a.local").isSame(as: saved(nil, "a.ts.net")))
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
        back.connection.send(.setRemoteWay(.tailscale, on: true))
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
    }
}

import AgentTermClient
import AgentTermProtocol
import Network
import XCTest

@testable import AgentTermHost

/// A web server of the computer seen from a device (WEB-1 to WEB-5): a real
/// server, a real host, and the device's side as the iPhone's app has it.
final class WebTunnelTests: XCTestCase {
    private var folder: ReviewCore.Folder!
    private var server: HostServer!
    private var hostPort: UInt16 = 0
    private var client: ReviewCore.Client!
    private var ports: ComputerPorts!

    override func setUpWithError() throws {
        folder = try ReviewCore.Folder("web")
        server = HostServer(configuration: folder.configuration())
        hostPort = try server.start()
        client = ReviewCore.Client(port: hostPort, name: "phone", kind: .iphone)
        ports = ComputerPorts(through: client.connection)
        client.connection.onTunnel = { [ports] in ports?.heard($0) }
    }

    override func tearDown() {
        ports?.close()
        client?.connection.close()
        server?.stop()
        folder?.remove()
    }

    /// Answers each connection with what `answer` makes of what it was sent.
    private func serve(on host: String = "127.0.0.1", _ accept: @escaping (NWConnection) -> Void) throws -> (NWListener, Int) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            accept(connection)
        }
        listener.start(queue: .global())
        XCTAssertTrue(ReviewCore.spin { (listener.port?.rawValue ?? 0) != 0 })
        return (listener, Int(listener.port?.rawValue ?? 0))
    }

    private static func answer(_ connection: NWConnection, with body: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
            let head = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + body, isComplete: true, completion: .contentProcessed { _ in })
        }
    }

    private func open(_ port: Int, before: Int? = nil) throws -> Int {
        var here: Int??
        ports.open(port, before: before) { local in DispatchQueue.main.async { here = .some(local) } }
        XCTAssertTrue(ReviewCore.spin { here != nil })
        return try XCTUnwrap(here ?? nil)
    }

    private func get(_ url: String, body: Data? = nil) -> (data: Data?, error: Error?) {
        var request = URLRequest(url: URL(string: url)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        if let body { (request.httpMethod, request.httpBody) = ("POST", body) }
        var result: (Data?, Error?)?
        URLSession.shared.dataTask(with: request) { data, _, error in DispatchQueue.main.async { result = (data, error) } }.resume()
        ReviewCore.spin(25) { result != nil }
        return result ?? (nil, nil)
    }

    private func web(_ port: Int) -> (ports: [Int], problem: String?)? {
        client.messages = []
        client.connection.send(.openWeb(id: 4, port: port))
        ReviewCore.spin { client.messages.contains { if case .web = $0 { return true } else { return false } } }
        return client.messages.lazy.compactMap { if case .web(4, let ports, let problem) = $0 { return (ports, problem) } else { return nil } }.first
    }

    /// WEB-1: a page, one far larger than the window, several at once, and a
    /// large upload come whole.
    func testAPageComesWhole() throws {
        let large = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 >> 9) })
        let (listener, port) = try serve { Self.answer($0, with: large) }
        defer { listener.cancel() }
        let here = try open(port)
        XCTAssertNotEqual(here, port, "the server has that port on this device too: another is taken")
        XCTAssertEqual(get("http://localhost:\(here)/").data, large)

        var received = 0
        let (taking, upload) = try serve { connection in
            func more() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, end, error in
                    DispatchQueue.main.async { received += data?.count ?? 0 }
                    if data?.suffix(3) == Data("END".utf8) {
                        connection.send(content: Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8), completion: .contentProcessed { _ in })
                    } else if !end, error == nil {
                        more()
                    }
                }
            }
            more()
        }
        defer { taking.cancel() }
        let there = try open(upload)
        XCTAssertEqual(get("http://localhost:\(there)/", body: large + Data("END".utf8)).data, Data("ok".utf8))
        XCTAssertTrue(ReviewCore.spin { received > large.count }, "\(received)")
    }

    /// WEB-2: a device that says nothing of what it took is sent no more than
    /// the window, and then goes on where it was.
    func testWhatIsNotTakenIsNotSentOn() throws {
        let (listener, port) = try serve { Self.answer($0, with: Data(count: 2_000_000)) }
        defer { listener.cancel() }
        let lock = NSLock()
        var received = 0
        client.connection.onTunnel = { event in if case .received(_, let data) = event { lock.withLock { received += data.count } } }
        func count() -> Int { lock.withLock { received } }
        client.connection.send(.tunnelOpen(id: 7, port: port))
        client.connection.sendTunnel(Data("GET / HTTP/1.1\r\n\r\n".utf8), of: 7)
        XCTAssertTrue(ReviewCore.spin { count() == WebTunnel.window }, "\(count())")
        ReviewCore.spin(0.5) { false }
        XCTAssertEqual(count(), WebTunnel.window)
        client.connection.send(.tunnelTook(id: 7, bytes: 100_000))
        XCTAssertTrue(ReviewCore.spin { count() == WebTunnel.window + 100_000 }, "\(count())")
        // Closed by the device, it goes on no more, whatever is said of it.
        client.connection.send(.tunnelClose(id: 7))
        client.connection.send(.tunnelTook(id: 7, bytes: 100_000))
        ReviewCore.spin(0.5) { false }
        XCTAssertEqual(count(), WebTunnel.window + 100_000)
    }

    /// WEB-3: a server that listens on ::1 only, as Vite does, is reached.
    func testAServerOnTheOtherLoopbackIsReached() throws {
        let (listener, port) = try serve(on: "::1") { Self.answer($0, with: Data("vite".utf8)) }
        defer { listener.cancel() }
        XCTAssertNil(web(port)?.problem)
        XCTAssertEqual(get("http://127.0.0.1:\(try open(port))/").data, Data("vite".utf8))
    }

    /// WEB-4: where nothing answers it is said, and the host's own port is
    /// for no page. Too many connections are refused, and none outlives the
    /// device's own.
    func testWhatIsNotReachedIsSaid() throws {
        let (listener, port) = try serve { _ in }
        listener.cancel()
        XCTAssertTrue(ReviewCore.spin { web(port)?.problem?.contains("port \(port)") == true })
        XCTAssertEqual(web(Int(hostPort))?.problem, WebWords.notAllowed)
        var closed: Set<UInt32> = []
        client.connection.onTunnel = { event in if case .closed(let id) = event { DispatchQueue.main.async { closed.insert(id) } } }
        client.connection.send(.tunnelOpen(id: 1, port: Int(hostPort)))
        client.connection.send(.tunnelOpen(id: 2, port: port))
        client.connection.send(.tunnelOpen(id: 3, port: 0))
        client.connection.send(.tunnelOpen(id: 4, port: 99_999))
        XCTAssertTrue(ReviewCore.spin { closed == [1, 2, 3, 4] }, "\(closed)")

        var open = 0
        let (waiting, kept) = try serve { connection in
            DispatchQueue.main.async { open += 1 }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in DispatchQueue.main.async { open -= 1 } }
        }
        defer { waiting.cancel() }
        for id in 100..<UInt32(100 + WebTunnel.mostOpen + 2) { client.connection.send(.tunnelOpen(id: id, port: kept)) }
        XCTAssertTrue(ReviewCore.spin { open == WebTunnel.mostOpen && closed.count == 6 }, "\(open) open, \(closed.count) refused")
        client.connection.close()
        XCTAssertTrue(ReviewCore.spin { open == 0 }, "\(open) connections outlive the device's")
    }

    /// WEB-8: a page goes on at the port it had, once the app is back, though
    /// connections of it were just closed there.
    func testThePortIsTheSameAfterAWhileAway() throws {
        let (listener, port) = try serve { Self.answer($0, with: Data("page".utf8)) }
        defer { listener.cancel() }
        let here = try open(port)
        for _ in 0..<5 { XCTAssertEqual(get("http://127.0.0.1:\(here)/").data, Data("page".utf8)) }
        for _ in 0..<3 {
            let again = ComputerPorts(through: client.connection)
            ports.close()
            ports = again
            client.connection.onTunnel = { again.heard($0) }
            XCTAssertEqual(try open(port, before: here), here)
            XCTAssertEqual(get("http://127.0.0.1:\(here)/").data, Data("page".utf8))
        }
    }

    /// WEB-9: a port the page asks for by its number is that one or none; the
    /// page itself may be at another. Here the server itself is at it.
    func testAPortThatIsTaken() throws {
        let (listener, port) = try serve { Self.answer($0, with: Data("page".utf8)) }
        defer { listener.cancel() }
        let told = expectation(description: "told")
        ports.open(port, onlyTheSame: true) {
            XCTAssertNil($0)
            told.fulfill()
        }
        wait(for: [told], timeout: 10)
        let here = try open(port)
        XCTAssertNotEqual(here, port)
        XCTAssertEqual(get("http://127.0.0.1:\(here)/").data, Data("page".utf8))
    }

    /// WEB-5: the ports other programs of the sessions listen on are told,
    /// and no others of this computer's.
    func testTheOtherPortsOfTheSessionsAreTold() throws {
        let (listener, port) = try serve { _ in }
        let (strange, strangePort) = try serve { _ in }
        defer { listener.cancel(); strange.cancel() }
        let said = folder.root.appendingPathComponent("port")
        let script = "import socket,time\ns=socket.socket()\ns.bind(('127.0.0.1',0))\ns.listen()\nopen('\(said.path)','w').write(str(s.getsockname()[1]))\ntime.sleep(60)"
        client.connection.send(.create(CreateRequest(command: "/usr/bin/python3 -c \(shellQuote(script)) & wait", cwd: folder.root.path)))
        XCTAssertTrue(ReviewCore.spin(20) { (try? String(contentsOf: said, encoding: .utf8)).flatMap(Int.init) != nil })
        let other = try XCTUnwrap(Int(String(contentsOf: said, encoding: .utf8)))
        XCTAssertEqual(web(port)?.ports, [other])
        XCTAssertNotEqual(other, strangePort)
    }
}

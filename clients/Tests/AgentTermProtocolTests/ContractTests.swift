import CryptoKit
import XCTest

@testable import AgentTermProtocol

/// docs/CONTRACT.md is what an app or a host in another language is written
/// from, so it must not fall behind the code: these fail when a message, a
/// field or the channel is no longer what the contract says.
///
/// After a change that is meant, `AGENTTERM_WRITE_CONTRACT=1 swift test
/// --filter ContractTests` writes the files of docs/contract again; the
/// tables of CONTRACT.md are changed by hand.
final class ContractTests: XCTestCase {
    private static let docs = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }.appendingPathComponent("docs")
    private static let isWriting = ProcessInfo.processInfo.environment["AGENTTERM_WRITE_CONTRACT"] != nil

    // MARK: The messages

    /// Every message, by its name. One added to the protocol does not
    /// compile here until it is named, and then needs a sample below and a
    /// row in CONTRACT.md.
    private static func name(_ message: ClientMessage) -> String {
        switch message {
        case .hello: return "hello"
        case .pair: return "pair"
        case .createPairingCode: return "createPairingCode"
        case .cancelPairingCode: return "cancelPairingCode"
        case .listDevices: return "listDevices"
        case .revokeDevice: return "revokeDevice"
        case .setRemoteWay: return "setRemoteWay"
        case .checkRemoteWays: return "checkRemoteWays"
        case .routes: return "routes"
        case .list: return "list"
        case .agents: return "agents"
        case .create: return "create"
        case .attach: return "attach"
        case .detach: return "detach"
        case .resize: return "resize"
        case .takeControl: return "takeControl"
        case .kill: return "kill"
        case .addFolder: return "addFolder"
        case .removeFolder: return "removeFolder"
        case .moveFolder: return "moveFolder"
        case .accountUsage: return "accountUsage"
        case .setTabLayout: return "setTabLayout"
        case .setStartAtLogin: return "setStartAtLogin"
        case .setKeepAwake: return "setKeepAwake"
        case .setKeepAwakeOptions: return "setKeepAwakeOptions"
        case .agentSetupStatus: return "agentSetupStatus"
        case .runAgentSetup: return "runAgentSetup"
        case .listDirectory: return "listDirectory"
        case .dismissFailure: return "dismissFailure"
        case .setShellSettings: return "setShellSettings"
        case .answer: return "answer"
        case .appInFront: return "appInFront"
        case .deviceInBackground: return "deviceInBackground"
        case .noticeSeen: return "noticeSeen"
        case .used: return "used"
        case .pushRegister: return "pushRegister"
        case .pushUnregister: return "pushUnregister"
        case .handleNotice: return "handleNotice"
        case .liveActivity: return "liveActivity"
        case .savePicture: return "savePicture"
        case .readFile: return "readFile"
        case .openWeb: return "openWeb"
        case .tunnelOpen: return "tunnelOpen"
        case .tunnelTook: return "tunnelTook"
        case .tunnelClose: return "tunnelClose"
        }
    }
    private static let clientNames: Set<String> = [
        "savePicture", "readFile", "openWeb", "tunnelOpen", "tunnelTook", "tunnelClose",
        "hello", "pair", "createPairingCode", "cancelPairingCode", "listDevices", "revokeDevice", "setRemoteWay", "checkRemoteWays", "routes", "list",
        "agents", "create", "attach", "detach", "resize", "takeControl", "kill", "addFolder", "removeFolder", "moveFolder", "accountUsage", "setTabLayout",
        "setStartAtLogin", "setKeepAwake", "setKeepAwakeOptions", "agentSetupStatus", "runAgentSetup", "listDirectory", "dismissFailure",
        "setShellSettings", "answer", "appInFront", "deviceInBackground", "noticeSeen", "used", "pushRegister", "pushUnregister", "handleNotice",
        "liveActivity",
    ]

    private static func name(_ message: ServerMessage) -> String {
        switch message {
        case .welcome: return "welcome"
        case .sessions: return "sessions"
        case .agents: return "agents"
        case .folders: return "folders"
        case .attached: return "attached"
        case .replaying: return "replaying"
        case .replayed: return "replayed"
        case .resized: return "resized"
        case .exited: return "exited"
        case .error: return "error"
        case .paired: return "paired"
        case .pairingCode: return "pairingCode"
        case .remoteWays: return "remoteWays"
        case .routes: return "routes"
        case .devices: return "devices"
        case .directory: return "directory"
        case .accountUsage: return "accountUsage"
        case .tabLayout: return "tabLayout"
        case .keepAwake: return "keepAwake"
        case .keepAwakeOptions: return "keepAwakeOptions"
        case .agentSetup: return "agentSetup"
        case .startAtLogin: return "startAtLogin"
        case .failures: return "failures"
        case .shellSettings: return "shellSettings"
        case .macInUse: return "macInUse"
        case .noticeSeen: return "noticeSeen"
        case .pushState: return "pushState"
        case .notice: return "notice"
        case .noticeAlert: return "noticeAlert"
        case .noticeHandled: return "noticeHandled"
        case .pictureSaved: return "pictureSaved"
        case .fileRead: return "fileRead"
        case .web: return "web"
        case .tunnelTook: return "tunnelTook"
        case .tunnelClosed: return "tunnelClosed"
        }
    }
    private static let serverNames: Set<String> = [
        "pictureSaved", "fileRead", "web", "tunnelTook", "tunnelClosed",
        "welcome", "sessions", "agents", "folders", "attached", "replaying", "replayed", "resized", "exited", "error", "paired", "pairingCode",
        "remoteWays", "routes", "devices", "directory", "accountUsage", "tabLayout", "keepAwake", "keepAwakeOptions", "agentSetup", "startAtLogin",
        "failures", "shellSettings", "macInUse", "noticeSeen", "pushState", "notice", "noticeAlert", "noticeHandled",
    ]

    private static let at = Date(timeIntervalSince1970: 1_766_900_000)
    private static let size = TermSize(cols: 80, rows: 24)
    private static let question = AgentQuestion(text: "Which one?", choices: ["Red", "Blue"])

    private static let layout: TabLayout = {
        var layout = TabLayout()
        layout.sync(with: ["s:3:1766900000", "s:4:1766900100"])
        layout.setPinned("s:3:1766900000", true)
        return layout
    }()

    /// Every field said once: a session as an agent's is.
    private static let session: SessionInfo = {
        var session = SessionInfo(
            id: 3, title: "claude", cwd: "/Users/me/app", size: size, createdAt: at, agent: "claude", summary: "Fix the build", conversationID: "c-1",
            usage: SessionUsage(
                model: "Opus", contextTokens: 42_000, contextWindow: 200_000, limits: [UsageLimit(windowMinutes: 300, usedPercent: 12.5, resetsAt: at)],
                premiumRequests: 2, effort: "high"),
            state: .working(since: at), stateNote: "A note.")
        session.unseen = false
        session.typedAgent = "codex"
        session.link = AgentLink(hooks: true)
        session.running = true
        session.activity = AgentActivity(kind: .command, subagents: 2)
        return session
    }()
    private static let shell = SessionInfo(id: 4, title: "zsh", cwd: "/Users/me", size: size, createdAt: at)

    private static let severalQuestion = AgentQuestion(text: "Which toppings?", choices: ["Ham", "Corn", "Olive"], number: 2, of: 3, several: true, details: ["Smoked", "", "Black ones"])
    private static let failure = PartFailure(
        id: "f-1", part: .session, name: "Fix the build", at: at, ended: [EndedSession(name: "Fix the build", cwd: "/Users/me/app", agent: "claude")],
        restarted: false, reason: "It was killed.")
    private static let notice = Notice(
        id: 12, at: at, session: 3, name: "Fix the build", folder: "/Users/me/app", kind: .agent(.waitingForAnswer(question)),
        handled: Notice.Handled(at: at, how: .answered))

    private static let fromClients: [ClientMessage] = [
        .hello(token: "token", client: "My phone", kind: .iphone),
        .hello(token: "token", client: "My phone"),
        .hello(token: "token", client: "My phone", kind: DeviceKind(rawValue: "android")),
        .pair(code: "code", device: "My phone", kind: .ipad),
        .createPairingCode, .cancelPairingCode, .listDevices, .revokeDevice(id: "d-1"),
        .setRemoteWay(.local, on: true), .checkRemoteWays, .routes, .list, .agents(refresh: false),
        .create(CreateRequest(command: "claude", cwd: "/Users/me/app", title: "claude", size: size, typed: "hello", requestID: 7)),
        .create(CreateRequest(size: size)),
        .attach(session: 3, size: size, have: 1024, history: 500),
        .attach(session: 3, size: size),
        .detach(session: 3), .resize(session: 3, size: size), .takeControl(session: 3, size: size), .kill(session: 3),
        .addFolder(path: "/Users/me/app"), .removeFolder(path: "/Users/me/app"),
        .moveFolder(path: "/Users/me/app", before: "/Users/me/web"), .moveFolder(path: "/Users/me/app", before: nil),
        .accountUsage(refresh: true), .setTabLayout(layout), .setStartAtLogin(true), .setKeepAwake(true),
        .setKeepAwakeOptions(KeepAwakeOptions(display: true, onlyOnPower: true, minutes: 60, until: at, onlyWhileWorking: true)),
        .agentSetupStatus, .runAgentSetup(agent: "claude", remove: false), .runAgentSetup(agent: nil, remove: true),
        .listDirectory(path: "/Users/me"), .listDirectory(path: nil), .dismissFailure(id: "f-1"),
        .setShellSettings(ShellSettings(program: "/bin/zsh", startup: "ls")),
        .answer(session: 3, to: .waitingForAnswer(question), text: "Red", picked: nil),
        .answer(session: 3, to: .waitingForAnswer(severalQuestion), text: "Basil", picked: ["Ham", "Olive"]),
        .appInFront(true), .deviceInBackground(true), .noticeSeen(session: 3, state: .done(said: "Done.")), .used,
        .pushRegister(PushRegistration(token: "abcd", key: Data(repeating: 7, count: 32), mac: "mac-1")), .pushUnregister,
        .handleNotice(id: 12, how: .dismissed), .liveActivity(token: "abcd", startToken: "ef01"), .liveActivity(token: nil, startToken: nil),
        .savePicture(id: 1, session: 3, data: Data([0xFF, 0xD8, 0xFF])), .readFile(id: 2, session: 3, path: "docs/plan.md"), .openWeb(id: 3, port: 3000),
        .tunnelOpen(id: 9, port: 3000), .tunnelTook(id: 9, bytes: 65536), .tunnelClose(id: 9),
    ]

    private static let fromHosts: [ServerMessage] = [
        .welcome(version: agenttermProtocolVersion, host: "Studio", release: "0.16.0", revision: "abc123"),
        .sessions([session, shell]),
        .agents([AgentInfo(id: "claude", name: "Claude Code", path: "/opt/homebrew/bin/claude"), AgentInfo(id: "codex", name: "Codex", path: nil)]),
        .folders(["/Users/me/app"]),
        .attached(shell, request: 7), .attached(shell),
        .replaying(session: 3, from: 1024, above: 2000), .replayed(session: 3),
        .resized(session: 3, size: size, driver: false, by: SizeDriver(name: "Studio", kind: .mac)), .resized(session: 3, size: size, driver: true),
        .exited(session: 3, status: 0), .error("no such session"), .error("no such folder", request: 7),
        .paired(device: "d-1", token: "token"), .pairingCode(code: "code", expiresAt: at),
        .remoteWays([
            RemoteWayState(way: .local, on: true, readiness: .ready, host: "studio.local"), RemoteWayState(way: .tailscale, on: false, readiness: .needsLogin),
        ]),
        .routes([MacRoute(way: .local, host: "studio.local"), MacRoute(way: .tailscale, host: "100.101.102.103")]),
        .devices([DeviceInfo(id: "d-1", name: "My phone", pairedAt: at, lastSeenAt: at, isConnected: true, kind: .iphone)]),
        .directory(DirectoryListing(path: "/Users/me", parent: "/Users", folders: ["app"], isHome: true)),
        .accountUsage([
            AccountUsage(
                agent: "claude", plan: "Max 5x", showsRemaining: false,
                groups: [
                    AccountUsageGroup(
                        title: "All models", note: "A note.",
                        limits: [AccountLimit(id: "week", title: "Current week", shortTitle: "Week", usedPercent: 55, resetsAt: at, detail: "A detail.")])
                ], notes: [AccountUsageNote(label: "Reset credits", value: "2 available")], fetchedAt: at, problem: "A problem.")
        ]),
        .tabLayout(layout), .keepAwake(true), .keepAwakeOptions(KeepAwakeOptions()),
        .agentSetup(
            AgentSetupReport(
                agents: [
                    AgentSetupState(
                        agent: "claude", name: "Claude Code", installed: true, hooks: true, oldServer: false, statusLine: true, sharedServerOff: true,
                        steps: [AgentSetupStep(title: "Its hooks:", command: "agenttermd setup claude")],
                        removeSteps: [AgentSetupStep(title: "Its hooks:", command: "agenttermd setup claude --remove")], note: "A note.", problem: "A problem.")
                ], busy: ["codex"])),
        .startAtLogin(true), .failures([failure]),
        .shellSettings(ShellSettings(), loginShell: "/bin/zsh", shells: ["/bin/zsh", "/bin/bash"]), .macInUse(true),
        .noticeSeen(session: 3, state: .waitingForPermission(PermissionChoice.question(command: "rm -rf build"))),
        .pushState(.on), .pushState(.off), .pushState(.unavailable(reason: "No relay.")),
        .notice(notice), .notice(Notice(id: 13, at: at, session: nil, name: "session", folder: "", kind: .failure(failure))),
        .noticeAlert(id: 12, notice: notice), .noticeHandled(id: 12, handled: Notice.Handled(at: at, how: .movedOn)),
        .pictureSaved(id: 1, path: "/tmp/agentterm-pictures-7717/3-0A1B2C3D.jpg", problem: nil), .pictureSaved(id: 1, path: nil, problem: "A problem."),
        .fileRead(id: 2, file: FileRead(path: "/Users/me/app/docs/plan.md", data: Data("# Plan".utf8), modifiedAt: at)),
        .fileRead(id: 2, file: FileRead(path: "/Users/me/app/docs/plan.md", problem: "A problem.")),
        .web(id: 3, ports: [8080], problem: nil), .web(id: 3, ports: [], problem: "A problem."), .tunnelTook(id: 9, bytes: 65536), .tunnelClosed(id: 9),
    ]

    func testTheMessagesAreAsTheContractHasThem() throws {
        XCTAssertEqual(Set(Self.fromClients.map(Self.name)), Self.clientNames, "a client's message has no sample here")
        XCTAssertEqual(Set(Self.fromHosts.map(Self.name)), Self.serverNames, "a host's message has no sample here")
        func json<T: Encodable>(_ message: T) throws -> Any { try JSONSerialization.jsonObject(with: MessageCoding.encode(message)) }
        try check(
            "messages.json", is: ["protocol": agenttermProtocolVersion, "client": try Self.fromClients.map(json), "host": try Self.fromHosts.map(json)])

        // And what the file holds is read as what was meant.
        let file = try XCTUnwrap(try read("messages.json"))
        func decoded<T: Decodable>(_ key: String, as type: T.Type) throws -> [T] {
            try XCTUnwrap(file[key] as? [Any]).map {
                let data = try JSONSerialization.data(withJSONObject: $0)
                return try XCTUnwrap(MessageCoding.decode(T.self, from: data), "not read: \(String(decoding: data, as: UTF8.self))")
            }
        }
        XCTAssertEqual(try decoded("client", as: ClientMessage.self), Self.fromClients)
        XCTAssertEqual(try decoded("host", as: ServerMessage.self), Self.fromHosts)
    }

    /// What another implementation counts on when the two are not of one
    /// release (CONTRACT.md, "What may differ").
    func testWhatIsNotKnownIsReadAsTheContractSays() {
        func client(_ text: String) -> ClientMessage? { MessageCoding.decode(ClientMessage.self, from: Data(text.utf8)) }
        XCTAssertEqual(client(#"{"list":{"later":1}}"#), .list, "a field that is not known is left")
        XCTAssertEqual(client(#"{"hello":{"token":"t","client":"c","kind":null}}"#), .hello(token: "t", client: "c"), "null is as left out")
        XCTAssertNil(client(#"{"later":{}}"#), "a message that is not known is not read")
        XCTAssertNil(client(#"{"list":null}"#), "a message without fields still has its object")
        XCTAssertEqual(
            client(#"{"hello":{"token":"t","client":"c","kind":"toaster"}}"#), .hello(token: "t", client: "c", kind: DeviceKind(rawValue: "toaster")),
            "a kind that is not known is kept as it is")
        XCTAssertNil(client(#"{"setRemoteWay":{"_0":"later","on":true}}"#), "a way that is not known makes the message unreadable")
    }

    // MARK: The bytes

    private static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    private static func bytes(_ hex: String) throws -> Data {
        var data = Data()
        var rest = Substring(hex)
        while !rest.isEmpty {
            data.append(try XCTUnwrap(UInt8(rest.prefix(2), radix: 16)))
            rest = rest.dropFirst(2)
        }
        return data
    }

    /// A whole connection with keys that are given, so that each of its
    /// bytes can be compared.
    func testTheChannelIsAsTheContractHasIt() throws {
        let code = "contract-pairing-code"
        let key = ChannelKey(pairingCode: code)
        let deviceKey = Data(repeating: 0x11, count: 32), hostKey = Data(repeating: 0x22, count: 32)
        let mark = Data("ATS1".utf8)
        var device = try NoiseHandshake(initiator: true, sharedKey: key.sharedKey, prologue: mark + key.id, ephemeral: .init(rawRepresentation: deviceKey))
        var host = try NoiseHandshake(initiator: false, sharedKey: key.sharedKey, prologue: mark + key.id, ephemeral: .init(rawRepresentation: hostKey))
        let first = try device.writeFirst()
        _ = try host.readFirst(first)
        let answer = try host.writeSecond()
        var fromDevice = SecureSender(try device.readSecond(answer.message).channel)
        var fromHost = SecureSender(answer.channel)

        let hello = #"{"pair":{"code":"contract-pairing-code","device":"My phone"}}"#
        let input = DataFrame(kind: .input, session: 3, payload: Data("ls\r".utf8)).encoded()
        let long = Data(repeating: 0x61, count: NoiseChannel.longestPayload)
        try check(
            "channel.json",
            is: [
                "secret": code, "keyID": Self.hex(key.id),
                "deviceEphemeral": Self.hex(deviceKey), "hostEphemeral": Self.hex(hostKey),
                "greeting": Self.hex(mark + key.id + first), "answer": Self.hex(answer.message),
                "fromDevice": [
                    ["isText": true, "plain": Self.hex(Data(hello.utf8)), "sealed": try fromDevice.seal(Data(hello.utf8), isText: true).map(Self.hex)],
                    ["isText": false, "plain": Self.hex(input), "sealed": try fromDevice.seal(input, isText: false).map(Self.hex)],
                ],
                "fromHost": [
                    ["isText": true, "plain": Self.hex(Data(#"{"list":{}}"#.utf8)), "sealed": try fromHost.seal(Data(#"{"list":{}}"#.utf8), isText: true).map(Self.hex)]
                ],
                // Too long to write out: what its pieces are is said by their lengths and hashes.
                "inPieces": [
                    "byte": "61", "count": long.count,
                    "sealed": try fromHost.seal(long, isText: false).map { ["count": $0.count, "sha256": Self.hex(Data(SHA256.hash(data: $0)))] as [String: Any] },
                ] as [String: Any],
            ])
    }

    func testFramesLinksAndDigestsAreAsTheContractHasThem() throws {
        func frame(_ kind: DataFrame.Kind, _ session: SessionID, _ payload: String) -> [String: Any] {
            [
                "kind": Int(kind.rawValue), "session": Int(session), "payload": Self.hex(Data(payload.utf8)),
                "frame": Self.hex(DataFrame(kind: kind, session: session, payload: Data(payload.utf8)).encoded()),
            ]
        }
        let links = [
            "agentterm://pair?host=studio.local&port=7717&code=abc&name=My%20Mac&way=local&also=tailscale:100.101.102.103",
            "agentterm://pair?host=100.101.102.103&port=7717&code=abc&name=Studio",
        ]
        let states: [AgentState] = [
            .done(said: "Đã sửa a/b \"x\"\n"), .done(said: nil), .waitingForPermission(PermissionChoice.question(command: "rm -rf build/")), .waitingForAnswer(Self.question),
            .waitingForAnswer(Self.severalQuestion), .done(said: "API Error", stopped: .limit),
        ]
        try check(
            "bytes.json",
            is: [
                "frames": [frame(.output, 3, "hi\r\n"), frame(.input, 0x0102_0304, "ls\r"), frame(.messagePart, 9, "{\"li"), frame(.messageEnd, 9, "st\":{}}")],
                "links": try links.map { link -> [String: Any] in
                    let info = try XCTUnwrap(URL(string: link).flatMap(PairingInfo.init(url:)))
                    return [
                        "link": link, "port": Int(info.port), "code": info.code, "name": info.name,
                        "routes": info.routes.map { ["way": $0.way.rawValue, "host": $0.host] },
                    ]
                },
                "stateDigests": try states.map { ["state": try JSONSerialization.jsonObject(with: MessageCoding.encode($0)), "digest": PushNotice.digest($0)] },
            ])
    }

    /// What a host writes for the push of a device: its own seal has a
    /// nonce of its own, so the one kept is opened instead of compared.
    func testAPushOpensAsTheContractHasIt() throws {
        let key = Data(repeating: 7, count: 32), identifier = PushNotice.identifier(mac: "mac-1", notice: 12)
        if Self.isWriting {
            let sealed = try PushSeal.seal(PushNotice(Self.notice), identifier: identifier, key: key)
            try write("push.json", ["key": Self.hex(key), "identifier": identifier, "sealed": sealed])
        }
        let file = try XCTUnwrap(try read("push.json"))
        let opened = try PushSeal.open(
            try XCTUnwrap(file["sealed"] as? String), identifier: try XCTUnwrap(file["identifier"] as? String),
            key: try Self.bytes(try XCTUnwrap(file["key"] as? String)))
        XCTAssertEqual(opened, PushNotice(Self.notice))
    }

    // MARK: The words

    func testTheContractNamesEveryMessageAndTheVersion() throws {
        let text = try String(contentsOf: Self.docs.appendingPathComponent("CONTRACT.md"), encoding: .utf8)
        XCTAssertTrue(text.contains("Protocol version: **\(agenttermProtocolVersion)**"), "CONTRACT.md is of another protocol")
        func rows(_ heading: String) throws -> Set<String> {
            let start = try XCTUnwrap(text.range(of: "\n## \(heading)\n"), "no section \(heading)").upperBound
            let section = text[start...].prefix(upTo: text[start...].range(of: "\n## ")?.lowerBound ?? text.endIndex)
            return Set(section.split(separator: "\n").filter { $0.hasPrefix("| `") }.compactMap { $0.split(separator: "`").dropFirst().first.map(String.init) })
        }
        XCTAssertEqual(try rows("Messages from a client"), Self.clientNames)
        XCTAssertEqual(try rows("Messages from a host"), Self.serverNames)
    }

    // MARK: The files

    private func read(_ name: String) throws -> [String: Any]? {
        try JSONSerialization.jsonObject(with: Data(contentsOf: Self.docs.appendingPathComponent("contract/\(name)"))) as? [String: Any]
    }

    private func write(_ name: String, _ content: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: content, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try (data + Data("\n".utf8)).write(to: Self.docs.appendingPathComponent("contract/\(name)"))
    }

    private func check(_ name: String, is content: [String: Any]) throws {
        if Self.isWriting { try write(name, content) }
        let kept = try XCTUnwrap(try read(name))
        XCTAssertEqual(Set(kept.keys), Set(content.keys), name)
        for key in content.keys.sorted() {
            if let now = content[key] as? [Any], let then = kept[key] as? [Any], now.count == then.count {
                for (index, pair) in zip(now, then).enumerated() { same(pair.0, pair.1, "\(name): \(key)[\(index)]") }
            } else {
                same(content[key]!, kept[key] ?? NSNull(), "\(name): \(key)")
            }
        }
    }

    private func same(_ now: Any, _ then: Any, _ place: String) {
        XCTAssertTrue(
            (now as AnyObject).isEqual(then),
            "\(place) is no longer what the contract says. If that is meant, raise the protocol, change CONTRACT.md and write the files again (AGENTTERM_WRITE_CONTRACT=1).\nnow: \(now)\nkept: \(then)"
        )
    }
}

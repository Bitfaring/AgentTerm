import AgentTermProtocol
import XCTest

final class ProtocolTests: XCTestCase {
    func testAHostOfAnotherVersionIsToldApart() {
        XCTAssertEqual(ProtocolMatch(host: agenttermProtocolVersion), .same)
        XCTAssertEqual(ProtocolMatch(host: agenttermProtocolVersion - 1), .hostOlder)
        XCTAssertEqual(ProtocolMatch(host: agenttermProtocolVersion + 1), .hostNewer)
    }

    /// HOST-12 (#121): a host left running from an earlier release is told
    /// apart by the release it says it is from, whatever the protocol.
    func testAHostOfAnEarlierReleaseIsToldApart() {
        XCTAssertEqual(AppVersion.match(host: "0.10.0", own: "0.10.1"), .hostOlder)
        XCTAssertEqual(AppVersion.match(host: "0.9.0", own: "0.10.0"), .hostOlder)
        XCTAssertEqual(AppVersion.match(host: "0.10.0", own: "0.9.0"), .hostNewer)
        XCTAssertEqual(AppVersion.match(host: "0.10.0", own: "0.10.0"), .same)
        XCTAssertEqual(AppVersion.match(host: "0.10.0-beta.2", own: "0.10.0"), .hostOlder)
        XCTAssertEqual(AppVersion.match(host: "0.10.0-beta.2", own: "0.10.0-beta.10"), .hostOlder)
        // Not known: a host before protocol 23, a build outside an app bundle.
        XCTAssertEqual(AppVersion.match(host: nil, own: "0.10.0"), .same)
        XCTAssertEqual(AppVersion.match(host: "dev", own: "0.10.0"), .same)
        XCTAssertEqual(AppVersion.match(host: "0.9.0", own: "dev"), .same)
    }

    /// A host before protocol 23 sends no release: its welcome is still
    /// read, for the app to tell its protocol apart.
    func testAWelcomeWithoutAReleaseIsRead() {
        let old = Data(#"{"welcome":{"version":22,"host":"Mac"}}"#.utf8)
        XCTAssertEqual(MessageCoding.decode(ServerMessage.self, from: old), .welcome(version: 22, host: "Mac", release: nil, revision: nil))
    }

    /// PUSH-13 (#190): a device's app going to the background and coming
    /// back is a message of its own, `deviceInBackground`, not the Mac
    /// app's `appInFront`, which says only that the Mac is in use.
    func testADevicesAppInTheBackgroundIsAMessageOfItsOwn() {
        for away in [true, false] {
            let message = ClientMessage.deviceInBackground(away)
            let wire = MessageCoding.encode(message)
            XCTAssertEqual(MessageCoding.decode(ClientMessage.self, from: wire), message)
            XCTAssertNotEqual(MessageCoding.decode(ClientMessage.self, from: wire), .appInFront(!away))
        }
        let sent = Data(#"{"deviceInBackground":{"_0":true}}"#.utf8)
        XCTAssertEqual(MessageCoding.decode(ClientMessage.self, from: sent), .deviceInBackground(true))
        XCTAssertEqual(MessageCoding.decode(ClientMessage.self, from: Data(#"{"appInFront":{"_0":true}}"#.utf8)), .appInFront(true))
    }

    func testClientMessagesRoundTrip() {
        let messages: [ClientMessage] = [
            .hello(token: "secret", client: "iPhone", kind: .iphone),
            .hello(token: "secret", client: "Studio"),
            .list,
            .agents(refresh: true),
            .create(CreateRequest(command: "claude", cwd: "/tmp", title: "Claude", size: TermSize(cols: 48, rows: 30))),
            // A launch of the client's own, by its number (#189).
            .create(CreateRequest(cwd: "/tmp", requestID: 7)),
            .attach(session: 7, size: TermSize(cols: 120, rows: 40)),
            .detach(session: 7),
            .resize(session: 7, size: TermSize(cols: 50, rows: 20)),
            .takeControl(session: 7, size: TermSize(cols: 50, rows: 20)),
            .kill(session: 7),
            .pair(code: "c0de", device: "iPhone của Mạnh", kind: .ipad),
            .createPairingCode,
            .cancelPairingCode,
            .listDevices,
            .revokeDevice(id: "d-1"),
            .accountUsage(refresh: true),
            .setTabLayout(TabLayout()),
            .setKeepAwake(true),
            .moveFolder(path: "/Users/me/app", before: "/Users/me/web"),
            .moveFolder(path: "/Users/me/app", before: nil),
            .listDirectory(path: nil),
            .addFolder(path: "/Users/me/dự án"),
            .removeFolder(path: "/Users/me/dự án"),
            .dismissFailure(id: "f-1"),
        ]
        for message in messages {
            let decoded = MessageCoding.decode(ClientMessage.self, from: MessageCoding.encode(message))
            XCTAssertEqual(decoded, message)
        }
    }

    func testServerMessagesRoundTrip() {
        let info = SessionInfo(id: 3, title: "zsh", cwd: "/Users/me", size: .default, createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        let messages: [ServerMessage] = [
            .welcome(version: agenttermProtocolVersion, host: "Mac"),
            .welcome(version: agenttermProtocolVersion, host: "Mac", release: "0.10.0", revision: "1f3a9c0d2b4e6f70"),
            .sessions([info]),
            .noticeAlert(id: 9),
            .noticeAlert(id: 9, notice: Notice(id: 9, at: Date(timeIntervalSince1970: 1_800_000_000), session: 3, name: "fix", folder: "/p", kind: .agent(.done(said: "Done.")))),
            .agents([AgentInfo(id: "claude", name: "Claude Code", path: "/usr/local/bin/claude"), AgentInfo(id: "agy", name: "Antigravity", path: nil)]),
            .folders(["/Users/me/app"]),
            .attached(info),
            .attached(info, request: 7),
            .resized(session: 3, size: TermSize(cols: 48, rows: 30), driver: true),
            .resized(session: 3, size: TermSize(cols: 48, rows: 30), driver: false, by: SizeDriver(name: "Manh's iPad", kind: .ipad)),
            .exited(session: 3, status: 130),
            .error("nope"),
            .error("nope", request: 7),
            .paired(device: "d-1", token: "t0ken"),
            .pairingCode(code: "c0de", expiresAt: Date(timeIntervalSince1970: 1_800_000_300)),
            .replayed(session: 7),
            .accountUsage([
                AccountUsage(
                    agent: "claude", plan: "Max 5x", showsRemaining: false,
                    groups: [
                        AccountUsageGroup(
                            title: nil, note: "ghi chú",
                            limits: [AccountLimit(id: "session-0", title: "Current session", shortTitle: "Session", usedPercent: 55, resetsAt: Date(timeIntervalSince1970: 1_794_397_800), detail: nil)]
                        )
                    ],
                    notes: [AccountUsageNote(label: "Extra usage", value: "Off")], fetchedAt: Date(timeIntervalSince1970: 1_794_380_000), problem: nil
                )
            ]),
            .directory(DirectoryListing(path: "/Users/me", parent: "/Users", folders: ["Dev", "Tài liệu"], isHome: true)),
            .devices([DeviceInfo(id: "d-1", name: "iPhone", pairedAt: Date(timeIntervalSince1970: 1_800_000_000), lastSeenAt: nil, isConnected: true)]),
            .failures([]),
            .failures([
                PartFailure(
                    id: "f-1", part: .host, at: Date(timeIntervalSince1970: 1_800_000_000),
                    ended: [EndedSession(name: "Sửa lỗi đăng nhập", cwd: "/Users/me/app", agent: "claude"), EndedSession(name: "zsh", cwd: "/Users/me")], restarted: true),
                PartFailure(
                    id: "f-2", part: PartFailure.Part(rawValue: "statusLineRelay"), at: Date(timeIntervalSince1970: 1_800_000_060), restarted: false, broken: true,
                    reason: "It stopped three times in a minute."),
            ]),
        ]
        for message in messages {
            let decoded = MessageCoding.decode(ServerMessage.self, from: MessageCoding.encode(message))
            XCTAssertEqual(decoded, message)
        }
    }

    func testDataFrameRoundTrip() {
        let payload = Data("xin chào tiếng Việt ạ".utf8)
        let frame = DataFrame(kind: .input, session: 0x0102_0304, payload: payload)
        let encoded = frame.encoded()
        XCTAssertEqual([UInt8](encoded.prefix(5)), [1, 1, 2, 3, 4])
        XCTAssertEqual(DataFrame(decoding: encoded), frame)
    }

    func testDataFrameDecodesFromASlice() {
        let encoded = Data([0xff, 0xff]) + DataFrame(kind: .output, session: 9, payload: Data([1, 2, 3])).encoded()
        let frame = DataFrame(decoding: encoded.dropFirst(2))
        XCTAssertEqual(frame?.session, 9)
        XCTAssertEqual(frame?.payload, Data([1, 2, 3]))
        XCTAssertEqual(frame?.payload.startIndex, 0)
    }

    func testDataFrameRejectsGarbage() {
        XCTAssertNil(DataFrame(decoding: Data([0, 0, 0])))
        XCTAssertNil(DataFrame(decoding: Data([9, 0, 0, 0, 1])))
    }

    func testPairingURLRoundTrip() {
        let info = PairingInfo(host: "macbook.tail1234.ts.net", port: 7717, code: "abc-_123", name: "Mạnh's MacBook")
        XCTAssertEqual(info.url.scheme, "agentterm-dev", "the test runner is a development build")
        // Links of the released app are understood too.
        XCTAssertEqual(PairingInfo(url: URL(string: "agentterm://pair?host=mac&port=7717&code=c0de&name=Mac")!)?.code, "c0de")
        XCTAssertNil(PairingInfo(url: URL(string: "https://pair?host=mac&port=7717&code=c0de")!))
        XCTAssertEqual(AppChannel.current, .dev)
        XCTAssertEqual([AppChannel.release.defaultPort, AppChannel.dev.defaultPort], [7717, 7718])
        XCTAssertEqual([AppChannel.release.appName, AppChannel.dev.appName], ["AgentTerm", "AgentTerm Dev"])
        XCTAssertEqual(PairingInfo(url: info.url), info)
        // The way: said but for Tailscale, whose link stays as it was, and
        // one this release does not know is not taken for another.
        XCTAssertFalse(info.url.absoluteString.contains("way="))
        for way in RemoteWay.allCases {
            let chosen = PairingInfo(host: "mac.local", port: 7717, code: "c0de", name: "Mac", way: way)
            XCTAssertEqual(PairingInfo(url: chosen.url), chosen)
        }
        XCTAssertNil(PairingInfo(url: URL(string: "agentterm://pair?host=mac&port=7717&code=c0de&way=pigeon")!))
        // One code for every way; a way not known yet is left out of the others.
        let all = PairingInfo(
            host: "mac.local", port: 7717, code: "c0de", name: "Mac", way: .local,
            others: [MacRoute(way: .tailscale, host: "mac.tail1.ts.net")])
        XCTAssertEqual(PairingInfo(url: all.url), all)
        XCTAssertEqual(all.routes.map(\.way), RemoteWay.allCases)
        let later = PairingInfo(url: URL(string: "agentterm://pair?host=mac&port=7717&code=c0de&also=pigeon:loft&also=tailscale:fd7a::1&also=tailscale")!)
        XCTAssertEqual(later?.others, [MacRoute(way: .tailscale, host: "fd7a::1")])
    }

    func testWhatIsSaidOfAMacNoWayReaches() {
        XCTAssertEqual(StateWords.reachAdvice("Mac", ways: [.tailscale]), "Check that Tailscale is connected on this device and on Mac. AgentTerm has to be open there.")
        XCTAssertEqual(
            StateWords.reachAdvice("Mac", ways: [.local, .tailscale]),
            "Mac was tried over Local Network and Tailscale. Check that both are on the same network, or that Tailscale is connected on both. One is enough. AgentTerm has to be open there.")
    }

    func testPairingURLRejectsIncompleteLinks() {
        XCTAssertNil(PairingInfo(url: URL(string: "agentterm://pair?host=mac&port=7717")!))
        XCTAssertNil(PairingInfo(url: URL(string: "agentterm://pair?host=mac&port=7717&token=old-style")!), "links from before pairing codes")
        XCTAssertNil(PairingInfo(url: URL(string: "https://pair?host=mac&port=7717&code=x")!))
        XCTAssertNil(PairingInfo(url: URL(string: "agentterm://pair?host=mac&port=99999&code=x")!))
    }

    func testSizeIsClamped() {
        XCTAssertEqual(TermSize(cols: 0, rows: -3).clamped, TermSize(cols: 2, rows: 2))
        XCTAssertEqual(TermSize(cols: 5000, rows: 30).clamped, TermSize(cols: 1000, rows: 30))
    }

    /// A part added to the protocol later still reads, by its name.
    func testAFailureOfAPartNotKnownYetStillReads() {
        let json = #"{"failures":{"_0":[{"id":"f","part":"sessionProgram","name":"build","at":1800000000,"ended":[],"restarted":false,"broken":false}]}}"#
        guard case .failures(let list)? = MessageCoding.decode(ServerMessage.self, from: Data(json.utf8)) else { return XCTFail("did not decode") }
        XCTAssertEqual(list.first?.part.rawValue, "sessionProgram")
        XCTAssertEqual(list.first?.name, "build")
    }

    /// HOST-3, HOST-8: what both apps say of a host that died.
    func testAFailureInWords() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        var failure = PartFailure(part: .host, at: at, ended: [EndedSession(name: "build", cwd: "/p"), EndedSession(name: "tests", cwd: "/p")], restarted: true)
        let headline = failure.headline(on: "First Mac", now: at)
        XCTAssertTrue(headline.hasPrefix("The host on First Mac stopped unexpectedly at "), headline)
        XCTAssertTrue(headline.hasSuffix(" and was started again."), headline)
        XCTAssertTrue(failure.headline(now: at).hasPrefix("The AgentTerm host stopped unexpectedly"))
        XCTAssertEqual(failure.details, "Its 2 sessions ended: build, tests.")
        failure.ended = [EndedSession(name: "build", cwd: "/p")]
        XCTAssertEqual(failure.details, "Its session ended: build.")
        failure.ended = []
        failure.reason = "It was killed."
        XCTAssertEqual(failure.details, "No session was running in it. It was killed.")
        failure.restarted = false
        failure.broken = true
        XCTAssertTrue(failure.headline(now: at).hasSuffix("and keeps stopping, so it is not started again by itself."))
        // Another day says which.
        XCTAssertTrue(failure.headline(now: at.addingTimeInterval(3 * 86400)).contains("stopped unexpectedly on "))
    }

    /// SES-23, AWAKE-4, USE-5: the other parts, in words.
    func testTheOtherPartsInWords() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let killed = PartFailure(
            part: .session, name: "build", at: at, ended: [EndedSession(name: "build", cwd: "/p")], restarted: false, reason: "It was killed (SIGKILL).")
        XCTAssertTrue(killed.headline(on: "First Mac", now: at).hasPrefix("The program of “build” on First Mac stopped unexpectedly at "))
        XCTAssertEqual(killed.details, "Its session ended. It was killed (SIGKILL).")

        var awake = PartFailure(part: .keepAwake, at: at, restarted: false, reason: "macOS would not hold it.")
        XCTAssertTrue(awake.headline(now: at).hasPrefix("The Mac could not be kept awake at "))
        XCTAssertTrue(awake.headline(now: at).hasSuffix("."))
        XCTAssertEqual(awake.details, "macOS would not hold it.", "nothing ends with the hold")
        awake.restarted = true
        XCTAssertTrue(awake.headline(now: at).hasSuffix(", and is kept awake again."))

        let usage = PartFailure(part: .statusLine, name: "review", at: at, restarted: false)
        XCTAssertTrue(usage.headline(now: at).hasPrefix("The usage of “review” could not be saved at "))
        XCTAssertEqual(usage.details, "")
    }

    /// NOTE-1: an agent that is done or waits is told once; one that asks
    /// something else is told again; one that keeps waiting, or works, is not.
    func testWhatIsToldOfTheAgents() {
        func session(_ id: SessionID, _ state: AgentState?) -> SessionInfo {
            SessionInfo(id: id, title: "s\(id)", cwd: "/p", size: .default, createdAt: Date(), state: state)
        }
        let permission = AgentState.waitingForPermission(AgentQuestion(text: "make test"))
        let done = AgentState.done(said: "All tests pass.")
        var told: [SessionID: AgentState] = [:]
        // On connecting: what waits or is done, at once.
        XCTAssertEqual(AgentNotice.notices(in: [session(1, permission), session(2, .working(since: Date())), session(3, nil)], told: &told).map(\.session), [1])
        XCTAssertEqual(AgentNotice.notices(in: [session(1, permission)], told: &told), [], "keeps waiting: told once")
        XCTAssertEqual(AgentNotice.notices(in: [session(1, .working(since: Date()))], told: &told), [])
        let again = AgentNotice.notices(in: [session(1, done)], told: &told)
        XCTAssertEqual(again.map(\.why), ["is done"])
        XCTAssertEqual(again.first?.detail, "All tests pass.")
        XCTAssertTrue(again.first?.takesAReply == true)
        // Asked something else, told again.
        let question = AgentState.waitingForAnswer(AgentQuestion(text: "Which colour?", choices: ["Red", "Blue"]))
        XCTAssertEqual(AgentNotice.notices(in: [session(1, question)], told: &told).first?.detail, "Which colour?\nRed · Blue")
        XCTAssertFalse(AgentNotice(session: 1, name: "", folder: "", state: permission).takesAReply, "a permission takes no words")
        // Ended: forgotten.
        _ = AgentNotice.notices(in: [], told: &told)
        XCTAssertTrue(told.isEmpty)
    }

    /// NOTE-8 (#55): a notification's body is the question alone, and each
    /// choice is a button of its own, so that iOS, which shows a few lines,
    /// does not cut the choices off after a long question.
    func testAQuestionsChoicesAreButtonsOfItsNotification() {
        let asked = AgentQuestion(text: "Which colour?", choices: ["Red", "Blue"])
        let question = AgentNotice(session: 1, name: "s", folder: "/p", state: .waitingForAnswer(asked))
        XCTAssertEqual(question.words, "Which colour?", "the choices are not in the body")
        XCTAssertEqual(question.buttons.map(\.title), ["Red", "Blue"])
        XCTAssertEqual(question.buttons.map { question.choice(ofButton: $0.id) }, ["Red", "Blue"])
        XCTAssertNil(question.choice(ofButton: "choice-2"), "not one of its choices")
        XCTAssertNil(question.choice(ofButton: "reply"))

        // More choices than a notification has room for: the first ones,
        // the text reply taking the place that is left.
        let many = AgentNotice(session: 1, name: "s", folder: "/p", state: .waitingForAnswer(AgentQuestion(text: "?", choices: (1...20).map(String.init))))
        XCTAssertEqual(many.buttons.count, AgentNotice.mostButtons)
        XCTAssertEqual(many.buttons.last?.title, String(AgentNotice.mostButtons))

        // Only a question has them.
        let done = AgentNotice(session: 1, name: "s", folder: "/p", state: .done(said: "All tests pass."))
        XCTAssertEqual(done.words, "All tests pass.")
        XCTAssertTrue(done.buttons.isEmpty)
        let permission = AgentNotice(session: 1, name: "s", folder: "/p", state: .waitingForPermission(AgentQuestion(text: "/p/a.swift")))
        XCTAssertEqual(permission.words, "/p/a.swift")
        XCTAssertTrue(permission.buttons.isEmpty, "answered in the session")
        // A shell command is allowed or denied there, without a reply (NOTE-22).
        let command = AgentNotice(session: 1, name: "s", folder: "/p", state: .waitingForPermission(PermissionChoice.question(command: "make test")))
        XCTAssertEqual(command.words, "make test")
        XCTAssertEqual(command.buttons.map(\.title), ["Allow", "Deny"])
        XCTAssertFalse(command.takesAReply)
        XCTAssertNil(permission.choice(ofButton: "choice-0"))
    }

    /// LIVE-1 (#168): the Live Activity shows while an agent works or
    /// waits, whether someone is at the Mac or not; it shows "done" at the
    /// end, and ends at once when it is switched off.
    func testWhenTheLiveActivityShows() {
        func session(_ id: SessionID, _ state: AgentState?, unseen: Bool? = nil) -> SessionInfo {
            var info = SessionInfo(id: id, title: "s\(id)", cwd: "/p", size: .default, createdAt: Date(), state: state)
            info.unseen = unseen
            return info
        }
        let working = AgentsStatus.of(sessions: [session(1, .working(since: Date()))], failures: [])
        let waiting = AgentsStatus.of(sessions: [session(1, .waitingForAnswer(AgentQuestion(text: "?")))], failures: [])
        XCTAssertEqual(LiveActivityRule.decide(enabled: true, status: working), .show)
        XCTAssertEqual(LiveActivityRule.decide(enabled: true, status: waiting), .show)
        XCTAssertEqual(LiveActivityRule.decide(enabled: false, status: working), .endNow, "switched off")
        let over = AgentsStatus.of(sessions: [session(1, .done(said: nil)), session(2, nil)], failures: [])
        XCTAssertEqual(LiveActivityRule.decide(enabled: true, status: over), .endShowingDone)
        // Kept between turns (#180): updated while it has been over for
        // less than `keptIdle`, ended after.
        let now = Date()
        XCTAssertEqual(LiveActivityRule.decide(enabled: true, status: over, idleSince: now.addingTimeInterval(-60), now: now), .show)
        XCTAssertEqual(
            LiveActivityRule.decide(enabled: true, status: over, idleSince: now.addingTimeInterval(-LiveActivityRule.keptIdle), now: now),
            .endShowingDone)
        XCTAssertEqual(LiveActivityRule.decide(enabled: false, status: over, idleSince: now, now: now), .endNow)
    }

    /// LIVE-3 (#168): the whole state, counted by kind, with the names of
    /// what waits and is done, and what stopped work.
    func testTheLiveActivityCountsEveryState() {
        func session(_ id: SessionID, _ state: AgentState?, unseen: Bool? = nil) -> SessionInfo {
            var info = SessionInfo(id: id, title: "s\(id)", cwd: "/p", size: .default, createdAt: Date(), state: state)
            info.unseen = unseen
            return info
        }
        let status = AgentsStatus.of(
            sessions: [
                session(1, .working(since: Date())), session(2, .working(since: Date())), session(3, .waitingForPermission(AgentQuestion(text: "rm"))),
                session(4, .waitingForAnswer(AgentQuestion(text: "?"))), session(5, .done(said: "ok"), unseen: true), session(6, .done(said: "seen")),
            ],
            failures: [PartFailure(part: .session, name: "x", at: Date(), restarted: false), PartFailure(part: .keepAwake, at: Date(), restarted: false)])
        XCTAssertEqual(status.working, 2)
        XCTAssertEqual(status.permission, 1)
        XCTAssertEqual(status.asking, 1)
        XCTAssertEqual(status.done, 1, "done and not seen")
        XCTAssertEqual(status.failed, 1, "what stopped work")
        XCTAssertEqual(status.waiting, ["s3", "s4"])
        XCTAssertEqual(status.firstWaiting, 3)
        XCTAssertEqual(status.doneNames, ["s5"])
        XCTAssertEqual(status.summary, "2 working · 1 needs permission · 1 asks · 1 done · 1 stopped")
        XCTAssertEqual(AgentsStatus().summary, "Nothing running")
    }

    /// LIVE-8 (#233): an update of the Live Activity is high when it changes
    /// what needs the user (an agent starts or stops asking, one becomes
    /// done, a failure that stopped work appears), low otherwise.
    func testALiveActivityUpdateIsHighOnlyWhenItChangesWhatNeedsTheUser() {
        let working = AgentsStatus(working: 2)
        let asks = AgentsStatus(working: 1, asking: 1, waiting: ["fix"], firstWaiting: 3)
        let permission = AgentsStatus(working: 1, permission: 1, waiting: ["fix"], firstWaiting: 3)
        let other = AgentsStatus(working: 1, asking: 1, waiting: ["docs"], firstWaiting: 4)
        let done = AgentsStatus(working: 1, done: 1, doneNames: ["fix"])
        // An agent starts asking, asks for a permission instead, another asks
        // in its place (the counts the same), it stops asking.
        XCTAssertEqual(asks.priority(since: working), .high)
        XCTAssertEqual(permission.priority(since: asks), .high)
        XCTAssertEqual(other.priority(since: asks), .high)
        XCTAssertEqual(working.priority(since: asks), .high, "answered on the Mac")
        // One becomes done; another becomes done though one was seen.
        XCTAssertEqual(done.priority(since: working), .high)
        XCTAssertEqual(AgentsStatus(done: 1, doneNames: ["docs"]).priority(since: done), .high)
        // A failure that stopped work.
        XCTAssertEqual(AgentsStatus(working: 2, failed: 1).priority(since: working), .high)
        // Nothing sent yet: what waits is new.
        XCTAssertEqual(asks.priority(since: nil), .high)
        XCTAssertEqual(working.priority(since: nil), .low)
        // Needs nothing of the user: more or fewer work, a done one seen, a
        // failure dismissed, the same again.
        XCTAssertEqual(AgentsStatus(working: 3).priority(since: working), .low)
        XCTAssertEqual(AgentsStatus(working: 1).priority(since: working), .low)
        XCTAssertEqual(AgentsStatus(working: 1).priority(since: done), .low, "done and seen")
        XCTAssertEqual(working.priority(since: AgentsStatus(working: 2, failed: 1)), .low)
        XCTAssertEqual(AgentsStatus(working: 2, asking: 1, waiting: ["fix"], firstWaiting: 3).priority(since: asks), .low, "one more works")
        XCTAssertEqual(asks.priority(since: asks), .low)
        XCTAssertEqual(PushPriority.high.apns, 10)
        XCTAssertEqual(PushPriority.low.apns, 5)
    }

    /// PERF-1: a message larger than a frame may be is sent in pieces, none
    /// larger than 256 KB, and joined whole; one that fits is not split.
    func testALargeMessageIsSentInPiecesAndJoined() throws {
        XCTAssertNil(MessageParts.frames(for: Data(count: 1000), id: 1))
        let message = Data((0..<(1_000_000)).map { UInt8($0 % 251) })
        let frames = try XCTUnwrap(MessageParts.frames(for: message, id: 7))
        XCTAssertEqual(frames.count, 4)
        XCTAssertTrue(frames.allSatisfy { $0.encoded().count <= MessageParts.limit })
        XCTAssertEqual(frames.map(\.kind), [.messagePart, .messagePart, .messagePart, .messageEnd])
        var joiner = MessageParts.Joiner()
        var whole: Data?
        for frame in frames { whole = joiner.add(DataFrame(decoding: frame.encoded())!) ?? whole }
        XCTAssertEqual(whole, message)
        // Pieces of a message that never ended are not taken for the next.
        _ = joiner.add(frames[0])
        let other = try XCTUnwrap(MessageParts.frames(for: Data(repeating: 1, count: 300_000), id: 8))
        var second: Data?
        for frame in other { second = joiner.add(frame) ?? second }
        XCTAssertEqual(second, Data(repeating: 1, count: 300_000))
    }

    /// LINK-5 (#129): what the mark of an agent's session says of its
    /// hooks, in the same words on both apps; and what the host and the
    /// apps say of them goes through the protocol whole.
    func testAnAgentsLinkInWordsAndOnTheWire() throws {
        XCTAssertEqual(AgentLinkWords.summary(AgentLink()), "Waiting for the first hook")
        XCTAssertEqual(AgentLinkWords.summary(AgentLink(hooks: true)), "Hooks connected")
        XCTAssertEqual(AgentLinkWords.summary(AgentLink(hooks: false)), "No hook response")
        XCTAssertTrue(AgentLinkWords.hooks(false).contains("after the first message"))
        XCTAssertTrue(AgentLink(hooks: false).isMissing)
        XCTAssertFalse(AgentLink(hooks: true).isMissing)

        var shell = SessionInfo(id: 3, title: "zsh", cwd: "/p", size: .default, createdAt: Date(timeIntervalSince1970: 7))
        shell.typedAgent = "codex"
        shell.link = AgentLink(hooks: true)
        let state = AgentSetupState(
            agent: "claude", name: "Claude Code", installed: true, hooks: false, statusLine: true,
            steps: [AgentSetupStep(title: AgentSetupWords.ownStep(agent: "claude"), command: "x setup claude")],
            removeSteps: [AgentSetupStep(title: "", command: "x setup claude --remove")], note: nil, problem: "It said no.")
        let messages: [ServerMessage] = [.sessions([shell]), .agentSetup(AgentSetupReport(agents: [state], busy: ["claude"]))]
        for message in messages {
            XCTAssertEqual(try XCTUnwrap(MessageCoding.decode(ServerMessage.self, from: MessageCoding.encode(message))), message)
        }
        let asked: [ClientMessage] = [.agentSetupStatus, .runAgentSetup(agent: nil, remove: true)]
        for message in asked {
            XCTAssertEqual(try XCTUnwrap(MessageCoding.decode(ClientMessage.self, from: MessageCoding.encode(message))), message)
        }
        XCTAssertTrue(AgentSetupReport(agents: [state]).needsSetup)
        XCTAssertFalse(AgentSetupReport(agents: [AgentSetupState(agent: "agy", name: "Antigravity", installed: false)]).needsSetup)
        // What is in the way counts as not set up.
        var codex = AgentSetupState(agent: "codex", name: "Codex", installed: true, hooks: true, sharedServerOff: true)
        XCTAssertTrue(codex.isSetUp)
        codex.sharedServerOff = false
        XCTAssertTrue(codex.needsSetup)
        // So does the MCP server a release before 0.16.0 left.
        codex.sharedServerOff = true
        codex.oldServer = true
        XCTAssertTrue(codex.needsSetup)
    }

    /// TABS-2: what is asked before a session is ended.
    func testWhatIsAskedBeforeASessionIsEnded() {
        XCTAssertEqual(CloseWords.endQuestion("Fix login"), "End Fix login?")
        XCTAssertEqual(CloseWords.endMessage, "The program running in it is stopped.")
    }

    /// TABS-7: ending a session is asked first only while it is at work.
    func testASessionIsBusyOnlyWhileAtWork() {
        var shell = SessionInfo(id: 1, title: "zsh", cwd: "/", size: .default, createdAt: Date())
        XCTAssertFalse(shell.isBusy, "a shell not heard from yet")
        shell.running = false
        XCTAssertFalse(shell.isBusy, "a shell at its prompt")
        shell.running = true
        XCTAssertTrue(shell.isBusy, "a shell running a command")

        var agent = SessionInfo(id: 2, title: "Claude Code", cwd: "/", size: .default, createdAt: Date(), agent: "claude")
        XCTAssertTrue(agent.isBusy, "an agent whose state is not known")
        agent.state = .working(since: Date())
        XCTAssertTrue(agent.isBusy, "an agent at work")
        agent.state = .waitingForPermission(AgentQuestion(text: "Run ls?"))
        XCTAssertTrue(agent.isBusy, "an agent in the middle of its turn")
        agent.state = .done(said: nil)
        XCTAssertFalse(agent.isBusy, "a done agent")

        var typed = SessionInfo(id: 3, title: "zsh", cwd: "/", size: .default, createdAt: Date())
        typed.running = true
        typed.typedAgent = "codex"
        typed.state = .done(said: nil)
        XCTAssertFalse(typed.isBusy, "an agent typed in a shell, done")
    }

    /// NOTE-13 (#62): what an agent said at the end is told by its end,
    /// and all of it is there for where it can be read.
    func testAllOfWhatAnAgentSaidCanBeHad() {
        let long = "First I looked at the tests. " + String(repeating: "Then more was done. ", count: 40) + "All 290 tests pass."
        let done = AgentNotice(session: 1, name: "fix", folder: "/p", state: .done(said: long))
        XCTAssertEqual(done.detail?.count, AgentNotice.detailLength)
        XCTAssertTrue(done.detail?.hasSuffix("All 290 tests pass.") == true)
        XCTAssertEqual(done.full, long)
        XCTAssertTrue(done.detailIsCut)
        let short = AgentNotice(session: 1, name: "fix", folder: "/p", state: .done(said: "Done."))
        XCTAssertEqual(short.full, "Done.")
        XCTAssertFalse(short.detailIsCut)
        XCTAssertFalse(AgentNotice(session: 1, name: "fix", folder: "/p", state: .done(said: nil)).detailIsCut)
        let asked = AgentNotice(session: 1, name: "fix", folder: "/p", state: .waitingForAnswer(AgentQuestion(text: "Which one?", choices: ["A", "B"])))
        XCTAssertEqual(asked.full, "Which one?\nA · B")
        XCTAssertFalse(asked.detailIsCut)
    }

    /// LAUNCH-7 (#50): each agent AgentTerm knows has its maker's command to
    /// install it on macOS, read from the maker's own page, and the words
    /// the Mac's guide says it in; an agent it does not know has none.
    func testEveryAgentHasItsMakersInstallCommand() throws {
        let commands = [
            "claude": "curl -fsSL https://claude.ai/install.sh | bash", "codex": "curl -fsSL https://chatgpt.com/codex/install.sh | sh",
            "agy": "curl -fsSL https://antigravity.google/cli/install.sh | bash", "copilot": "curl -fsSL https://gh.io/copilot-install | bash",
        ]
        for (id, command) in commands {
            let guide = try XCTUnwrap(AgentInstallGuide.forAgent(id, name: id), id)
            XCTAssertEqual(guide.command, command)
            XCTAssertEqual(guide.docs.scheme, "https")
            XCTAssertEqual(guide.id, id)
        }
        XCTAssertEqual(AgentInstallGuide.forAgent("copilot", name: "Copilot CLI")?.alternative, "brew install --cask copilot-cli")
        XCTAssertNil(AgentInstallGuide.forAgent("agy", name: "Antigravity")?.alternative, "its maker gives no other way for macOS")
        XCTAssertNil(AgentInstallGuide.forAgent("aider", name: "Aider"))
        let codex = try XCTUnwrap(AgentInstallGuide.forAgent("codex", name: "Codex"))
        XCTAssertEqual(codex.title, "Install Codex")
        XCTAssertEqual(codex.message(on: "this Mac"), "Codex is not installed on this Mac. Run its maker's install command in a terminal there, then look for it again.")
        XCTAssertEqual(codex.help(on: "Studio"), "Codex is not installed on Studio. Click to see how to install it.")
    }
}

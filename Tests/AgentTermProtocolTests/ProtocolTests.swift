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

    /// INBOX-2 (#67): what is in the Inbox, and in which order: the agents
    /// that wait, what stopped, then the agents done and not seen.
    func testWhatIsInTheInbox() {
        func session(_ id: SessionID, _ state: AgentState?, unseen: Bool? = nil) -> SessionInfo {
            var info = SessionInfo(id: id, title: "s\(id)", cwd: "/p", size: .default, createdAt: Date(), agent: "claude", state: state)
            info.unseen = unseen
            return info
        }
        let sessions = [
            session(1, .done(said: "seen already"), unseen: nil),
            session(2, .done(said: "not seen"), unseen: true),
            session(3, .working(since: Date())),
            session(4, .waitingForPermission(AgentQuestion(text: "make test"))),
            session(5, nil),
            session(6, .waitingForAnswer(AgentQuestion(text: "Red or blue?", choices: ["Red", "Blue"]))),
        ]
        let failure = PartFailure(id: "f", part: .host, at: Date(), restarted: true)
        let items = Inbox.items(sessions: sessions, failures: [failure])
        XCTAssertEqual(items.map(\.id), ["session-4", "session-6", "failure-f", "session-2"])
        XCTAssertEqual(items.map(\.canBeDismissed), [false, false, true, true])
        XCTAssertEqual(items[0].notice?.why, "needs permission")
        XCTAssertEqual(items[3].notice?.detail, "not seen")
        // Next: the one after, the first after the last, the first when gone.
        XCTAssertEqual(Inbox.item(after: "session-6", in: items)?.id, "failure-f")
        XCTAssertEqual(Inbox.item(after: "session-2", in: items)?.id, "session-4")
        XCTAssertEqual(Inbox.item(after: "session-9", in: items)?.id, "session-4")
        XCTAssertNil(Inbox.item(after: nil, in: []))
    }

    /// BROWSER-49 (#147): another Mac's mouse is a device's, about a tab;
    /// a move, a press or a release acts on the page, asking what is at a
    /// point or copying does not; and what is at a point comes back whole.
    func testAnotherMacsMouseIsADevicesRequest() throws {
        let pointer = BrowserRequest.pointer(tab: "7", event: PagePointer(kind: .released, x: 1, y: 2))
        for request in [pointer, .contextAt(tab: "7", x: 1, y: 2), .copy(tab: "7")] {
            XCTAssertTrue(request.isTheDevices, "\(request)")
            XCTAssertEqual(request.tab, "7")
        }
        XCTAssertTrue(pointer.acts)
        XCTAssertFalse(BrowserRequest.copy(tab: "7").acts)
        XCTAssertFalse(BrowserRequest.contextAt(tab: "7", x: 1, y: 2).acts)
        for result in [BrowserResult.context(link: "https://example.com/a b", selection: "chữ"), .context(link: nil, selection: "")] {
            XCTAssertEqual(try JSONDecoder().decode(BrowserResult.self, from: try JSONEncoder().encode(result)), result)
        }
    }

    /// BROWSER-50 (#191): a copy, and what is at a point, come after the
    /// device's input before them, as what acts does, without acting: the
    /// selection a drag made is read once the drag is done, and neither is
    /// refused while the user has the tab. A look of an agent's waits for
    /// nothing.
    func testWhatReadsADragFollowsTheDevicesInput() {
        let after: [BrowserRequest] = [
            .pointer(tab: "7", event: PagePointer(kind: .moved, x: 1, y: 2, held: true)), .copy(tab: "7"), .contextAt(tab: "7", x: 1, y: 2),
            .text(tab: "7", text: "a"), .press(tab: "7", key: "Backspace"), .tap(tab: "7", x: 1, y: 2), .scroll(tab: "7", ref: nil, x: 0, y: 10),
        ]
        for request in after { XCTAssertTrue(request.followsTheDevicesInput, "\(request)") }
        for request: BrowserRequest in [.picture(tab: "7"), .watch(tab: "7", on: true, width: 300), .takeOver(tab: "7"), .snapshot(tab: "7", within: nil), .tabs] {
            XCTAssertFalse(request.followsTheDevicesInput, "\(request)")
        }
        XCTAssertFalse(BrowserRequest.copy(tab: "7").acts)
        XCTAssertFalse(BrowserRequest.contextAt(tab: "7", x: 1, y: 2).acts)
    }

    func testClientMessagesRoundTrip() {
        let messages: [ClientMessage] = [
            .hello(token: "secret", client: "iPhone", kind: .iphone),
            .hello(token: "secret", client: "Studio"),
            .list,
            .readNotices(ids: [3, 4]),
            // A Mac's mouse on another Mac's page (#147).
            .browserAsk(id: 1, request: .pointer(tab: "7", event: PagePointer(kind: .moved, x: 10.5, y: 20, held: true))),
            .browserAsk(id: 2, request: .pointer(tab: "7", event: PagePointer(kind: .pressed, x: 1, y: 2, held: true, clicks: 2))),
            .browserAsk(id: 3, request: .contextAt(tab: "7", x: 3, y: 4)),
            .browserAsk(id: 4, request: .copy(tab: "7")),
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
            .diff(path: "/Users/me/app"),
            .diffFile(path: "/Users/me/app", file: "src/a b.swift", staged: true),
            .gitStage(path: "/Users/me/app", files: ["src/a b.swift", "tên.txt"]),
            .gitStage(path: "/Users/me/app", files: []),
            .gitDiscard(path: "/Users/me/app", files: ["src/a b.swift"]),
            .gitDiscard(path: "/Users/me/app", files: []),
            .gitFetch(path: "/Users/me/app", automatic: true),
            .gitPull(path: "/Users/me/app", mode: "rebase"),
            .gitPush(path: "/Users/me/app", force: true),
            .gitPush(path: "/Users/me/app", force: true, lease: "0123456789abcdef"),
            .gitForcePushPreview(path: "/Users/me/app"),
            .gitLog(path: "/Users/me/app", branch: nil, skip: 50, limit: 50),
            .gitShow(path: "/Users/me/app", hash: "abc1234"),
            .gitRevert(path: "/Users/me/app", hash: "abc1234"),
            .gitCherryPick(path: "/Users/me/app", hash: "abc1234"),
            .gitApplyPart(path: "/Users/me/app", file: "a.txt", patch: "@@ -1 +1 @@\n-a\n+b\n", use: "stage"),
            .gitLastCommit(path: "/Users/me/app"),
            .gitAmend(path: "/Users/me/app", message: "feat: better"),
            .gitUndoCommit(path: "/Users/me/app"),
            .gitStashes(path: "/Users/me/app"),
            .gitStash(path: "/Users/me/app", message: "half of it", untracked: true),
            .gitStashShow(path: "/Users/me/app", hash: "abc"),
            .gitStashApply(path: "/Users/me/app", hash: "abc", pop: true),
            .gitStashDrop(path: "/Users/me/app", hash: "abc"),
            .gitBranches(path: "/Users/me/app"),
            .gitSwitch(path: "/Users/me/app", branch: "origin/feature/login"),
            .gitCreateBranch(path: "/Users/me/app", name: "feature/x", from: nil, checkout: true),
            .gitRenameBranch(path: "/Users/me/app", from: "a", to: "b"),
            .gitDeleteBranch(path: "/Users/me/app", name: "old", force: false),
            .gitUnstage(path: "/Users/me/app", files: ["src/a b.swift"]),
            .gitCommit(path: "/Users/me/app", message: "feat: thêm dòng\n\nchi tiết"),
            .accountUsage(refresh: true),
            .setTabLayout(TabLayout()),
            .setKeepAwake(true),
            .moveFolder(path: "/Users/me/app", before: "/Users/me/web"),
            .moveFolder(path: "/Users/me/app", before: nil),
            .files(path: "/Users/me/app"),
            .readFile(path: "/Users/me/app/ghi chú.md"),
            .readFile(path: "/Users/me/app/five.log", anyway: true),
            .writeFile(path: "/Users/me/app/ghi chú.md", text: "# Tiêu đề\n"),
            .createFile(directory: "/Users/me/app", name: "mới.txt", isDirectory: false),
            .renameFile(path: "/Users/me/app/a.txt", name: "b.txt"),
            .trashFile(path: "/Users/me/app/b.txt"),
            .history(path: nil),
            .history(path: "/Users/me/app"),
            .resume(agent: "codex", sessionID: "id-1", cwd: "/Users/me/app", size: .default),
            .handoffPlan(agent: "claude"),
            .handoff(
                agent: "claude", sessionID: "id-1", cwd: "/Users/me/app", target: "codex", plan: "p-1", prompt: "Đọc file rồi làm tiếp", note: "chỉ viết test", size: .default,
                folder: "/Users/me/other"),
            .handoff(agent: "claude", sessionID: "id-1", cwd: "/Users/me/app", target: "codex", plan: nil, prompt: nil, note: "", size: .default, folder: nil),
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
            .noticesRead(ids: [9, 10]),
            .agents([AgentInfo(id: "claude", name: "Claude Code", path: "/usr/local/bin/claude"), AgentInfo(id: "agy", name: "Antigravity", path: nil)]),
            .folders(["/Users/me/app"]),
            .attached(info),
            .attached(info, request: 7),
            .resized(session: 3, size: TermSize(cols: 48, rows: 30), driver: true),
            .resized(session: 3, size: TermSize(cols: 48, rows: 30), driver: false, by: SizeDriver(name: "Manh's iPad", kind: .ipad)),
            .exited(session: 3, status: 130),
            .turnResult(
                session: 3,
                result: TurnResult(
                    request: "Fix the parser", reply: "Fixed.", startedAt: Date(timeIntervalSince1970: 1_800_000_000),
                    endedAt: Date(timeIntervalSince1970: 1_800_000_060), end: .done,
                    commands: [TurnResult.Command(command: "swift test", exitCode: 0), TurnResult.Command(command: "make", failed: true)],
                    changes: TurnResult.Changes(
                        files: [TurnResult.File(path: "a.swift", status: "M", added: 3, removed: 1, changedBefore: true)], shared: true))),
            .turnResult(
                session: 4,
                result: TurnResult(
                    request: nil, reply: nil, startedAt: Date(timeIntervalSince1970: 1_800_000_000), endedAt: Date(timeIntervalSince1970: 1_800_000_001),
                    end: .stopped, commands: nil, changes: nil)),
            .error("nope"),
            .error("nope", request: 7),
            .paired(device: "d-1", token: "t0ken"),
            .pairingCode(code: "c0de", expiresAt: Date(timeIntervalSince1970: 1_800_000_300)),
            .diff(path: "/Users/me/app", snapshot: DiffSnapshot(isRepository: true, branch: "main", files: [FileDiff(path: "a.txt", added: 1, deleted: 2, isUntracked: false, patch: "")])),
            .diffFile(path: "/Users/me/app", file: nil),
            .files(path: "/Users/me/app", entries: [FileEntry(path: "/Users/me/app/src", name: "src", isDirectory: true)]),
            .file(path: "/Users/me/app/a.png", content: .image, data: Data([0x89, 0x50, 0x4e, 0x47])),
            .file(path: "/Users/me/app/a.txt", content: .text("xin chào"), data: nil),
            .file(path: "/Users/me/app/big.bin", content: .tooLarge(bytes: 3_000_000), data: nil),
            .fileSaved(path: "/Users/me/app/a.txt"),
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
            .fileCreated(path: "/Users/me/app/mới.txt", isDirectory: false),
            .history(path: nil, conversations: [Conversation(agent: "agy", sessionID: "c-1", title: "Rà soát", updatedAt: Date(timeIntervalSince1970: 1_800_000_000), cwd: "/Users/me/app")]),
            .handoffPlan(id: "p-1", prompt: "You are taking over…"),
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

    /// LINK-5 (#129): what the mark of an agent's session says of its hooks
    /// and MCP server, in the same words on both apps; and what the host
    /// and the apps say of them goes through the protocol whole.
    func testAnAgentsLinkInWordsAndOnTheWire() throws {
        XCTAssertEqual(AgentLinkWords.summary(AgentLink()), "Connecting…")
        XCTAssertEqual(AgentLinkWords.summary(AgentLink(hooks: true, mcp: true)), "Hooks and MCP connected")
        XCTAssertEqual(AgentLinkWords.summary(AgentLink(hooks: false, mcp: true)), "No hook response")
        XCTAssertEqual(AgentLinkWords.summary(AgentLink(hooks: true, mcp: false)), "No MCP")
        XCTAssertEqual(AgentLinkWords.summary(AgentLink(hooks: false, mcp: false)), "No hook response, no MCP")
        XCTAssertEqual(AgentLinkWords.summary(AgentLink(hooks: true)), "Connecting…")
        XCTAssertTrue(AgentLinkWords.hooks(false).contains("after the first message"))
        XCTAssertTrue(AgentLinkWords.mcp(false).contains("cannot open shells and pages"))
        XCTAssertTrue(AgentLink(hooks: false).isMissing)
        XCTAssertFalse(AgentLink(hooks: true).isMissing)

        var shell = SessionInfo(id: 3, title: "zsh", cwd: "/p", size: .default, createdAt: Date(timeIntervalSince1970: 7))
        shell.typedAgent = "codex"
        shell.link = AgentLink(hooks: true, mcp: false)
        let state = AgentSetupState(
            agent: "claude", name: "Claude Code", installed: true, hooks: true, mcp: false, statusLine: true,
            steps: [
                AgentSetupStep(title: AgentSetupWords.serverStep("Claude Code"), command: "claude mcp add --scope user agentterm -- x mcp"),
                AgentSetupStep(title: AgentSetupWords.ownStep(agent: "claude", name: "Claude Code"), command: "x setup claude"),
            ], removeSteps: [AgentSetupStep(title: "", command: "claude mcp remove --scope user agentterm")], note: nil, problem: "It said no.")
        let messages: [ServerMessage] = [.sessions([shell]), .agentSetup(AgentSetupReport(agents: [state], busy: ["claude"]))]
        for message in messages {
            XCTAssertEqual(try XCTUnwrap(MessageCoding.decode(ServerMessage.self, from: MessageCoding.encode(message))), message)
        }
        let asked: [ClientMessage] = [.agentSetupStatus, .runAgentSetup(agent: nil, remove: true), .agentShell(id: 0, key: "k", request: .started(agent: "agy"))]
        for message in asked {
            XCTAssertEqual(try XCTUnwrap(MessageCoding.decode(ClientMessage.self, from: MessageCoding.encode(message))), message)
        }
        XCTAssertTrue(AgentSetupReport(agents: [state]).needsSetup)
        XCTAssertFalse(AgentSetupReport(agents: [AgentSetupState(agent: "agy", name: "Antigravity", installed: false)]).needsSetup)
        // What is in the way counts as not set up.
        var codex = AgentSetupState(agent: "codex", name: "Codex", installed: true, hooks: true, mcp: true, sharedServerOff: true)
        XCTAssertTrue(codex.isSetUp)
        codex.sharedServerOff = false
        XCTAssertTrue(codex.needsSetup)
    }

    /// TABS-2 (#145): what is asked before a tab and all it holds is
    /// closed, and before an agent is ended with its shells and pages.
    func testWhatIsAskedBeforeATabAndAllItHoldsIsClosed() {
        XCTAssertEqual(CloseWords.endQuestion("Fix login"), "End Fix login?")
        XCTAssertEqual(CloseWords.endMessage(shells: 0, pages: 0), "The program running in it is stopped.")
        XCTAssertEqual(CloseWords.endMessage(shells: 1, pages: 0), "The program running in it is stopped. Its 1 shell is closed with it.")
        XCTAssertEqual(
            CloseWords.endMessage(shells: 2, pages: 1), "The program running in it is stopped. Its 2 shells and 1 page are closed with it.")
        XCTAssertEqual(CloseWords.groupQuestion(.shells, count: 3), "End 3 shells?")
        XCTAssertEqual(CloseWords.groupQuestion(.files, count: 1), "Close 1 file?")
        XCTAssertEqual(CloseWords.groupButton(.browser, count: 2), "Close 2 Pages")
        XCTAssertEqual(CloseWords.groupButton(.diffs, count: 1), "Close Diff")
        XCTAssertNotEqual(CloseWords.groupAction(.files), "Close All Files", "the pane's own item")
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

    /// MCP-36: what is wrong with the agents' server, in words, and a cause
    /// this build does not know still read.
    func testAnAgentShellsFaultInWords() throws {
        let install = AgentShellsFault(cause: .signIn, agents: ["Codex"])
        XCTAssertEqual(AgentShellsFault(cause: .signIn).headline(on: "Studio"), "An agent's MCP server was refused by the AgentTerm host on Studio.")
        XCTAssertEqual(AgentShellsFault(cause: .signIn).headline(), "An agent's MCP server was refused by the AgentTerm host.")
        XCTAssertTrue(AgentShellsFault(cause: .signIn).advice.contains("Start that agent's session again"))
        let message = ServerMessage.agentShellsFaults([install, AgentShellsFault(cause: .init(rawValue: "later"))])
        let back = try XCTUnwrap(MessageCoding.decode(ServerMessage.self, from: MessageCoding.encode(message)))
        XCTAssertEqual(back, message)
        XCTAssertEqual(AgentShellsFault(cause: .init(rawValue: "later")).headline(), "Agents cannot open shells you see (later).")
    }

    /// WT-12 (#56): a worktree's row is short: the name of its folder
    /// stands for its path.
    func testAWorktreesRowNamesItsFolderNotItsPath() {
        let own = WorktreeInfo(path: "/Users/someone/code/project", branch: "main", isMain: true, changed: 1)
        XCTAssertEqual(own.menuTitle, "project · main")
        XCTAssertEqual(own.menuDetail, "1 changed")
        let made = WorktreeInfo(path: "/Users/someone/code/project/.agentterm/worktrees/agentterm/claude-1", branch: "agentterm/claude-1", isMain: false, ahead: 2, inUse: true, isAgentTerm: true)
        XCTAssertEqual(made.menuDetail, "2 ahead, in use")
        let elsewhere = WorktreeInfo(
            path: "/Users/someone/a/long/path/to/the/worktrees/of/project/review-copy", branch: "feature/login", isMain: false, ahead: 2, changed: 3, inUse: true)
        XCTAssertEqual(elsewhere.menuTitle, "feature/login")
        XCTAssertEqual(elsewhere.menuDetail, "2 ahead, 3 changed, in review-copy, in use")
        XCTAssertFalse(elsewhere.menuDetail.contains("/"), "no path in the row")
        // A folder named as its branch is not said twice.
        XCTAssertEqual(WorktreeInfo(path: "/Users/someone/wt/hotfix", branch: "hotfix", isMain: false).menuDetail, "")
        XCTAssertEqual(WorktreeInfo(path: "/gone", branch: "old", isMain: false, missing: true).menuDetail, "missing: its folder is gone")
    }

    /// GIT-60, GIT-61 (#44): what is said of a submodule's row and before
    /// its commit is discarded, the same on both apps; a list of changes
    /// with submodules goes over the wire and back, with and without diffs.
    func testWhatIsSaidOfASubmodule() throws {
        var moved = FileDiff(
            path: "libs/library", added: 1, deleted: 1, isUntracked: false,
            patch: "@@ -1 +1 @@\n-Subproject commit 621fc7f0000000000000000000000000000000aa\n+Subproject commit 2afeb230000000000000000000000000000000bb")
        XCTAssertNil(moved.submoduleWords, "a file is not a submodule")
        moved.isSubmodule = true
        XCTAssertEqual(moved.submoduleWords, "submodule, 621fc7f → 2afeb23")
        var added = moved
        added.patch = "@@ -0,0 +1 @@\n+Subproject commit 2afeb230000000000000000000000000000000bb"
        XCTAssertEqual(added.submoduleWords, "submodule, added at 2afeb23")
        let question = DiscardQuestion(files: [moved])
        XCTAssertEqual(question.title, "Put library back to its recorded commit?")
        XCTAssertTrue(question.message.contains("621fc7f"))
        XCTAssertEqual(question.confirm, "Check Out Recorded Commit")

        let inside = DiffSnapshot(isRepository: true, branch: nil, files: [FileDiff(path: "l.txt", added: 1, deleted: 0, isUntracked: false, patch: "@@ -1 +1,2 @@\n one\n+two")])
        let submodule = SubmoduleChanges(path: "libs/library", changes: inside)
        XCTAssertEqual(submodule.directory(in: "/code/project"), "/code/project/libs/library")
        XCTAssertEqual(submodule.branchWords, "detached HEAD")
        XCTAssertNotNil(submodule.detachedWarning)
        XCTAssertNil(SubmoduleChanges(path: "x", changes: DiffSnapshot(isRepository: true, branch: "main", files: [])).detachedWarning)

        var snapshot = DiffSnapshot(isRepository: true, branch: "main", files: [moved])
        snapshot.submodules = [submodule]
        let message = ServerMessage.diff(path: "/code/project", snapshot: snapshot)
        XCTAssertEqual(MessageCoding.decode(ServerMessage.self, from: MessageCoding.encode(message)), message)
        XCTAssertEqual(snapshot.withoutPatches.submodules.first?.changes.files.map(\.patch), [""])
        XCTAssertEqual(snapshot.withoutPatches.submodules.first?.changes.files.map(\.path), ["l.txt"])
    }

    /// SCHED-28 (#47): a schedule that runs every so often, all day or
    /// between two times, and one that runs on certain dates, come due
    /// when they should and say so in words; what an earlier build saved
    /// still reads; a copy and a schedule's changes are as they should be.
    func testTheNewWaysToScheduleAndWhatIsSaidOfARun() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ day: Int, _ hour: Int, _ minute: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))! }

        let often = ScheduleTime.every(minutes: 30, from: nil, until: nil)
        XCTAssertEqual(often.next(after: at(14, 10, 5), calendar: calendar), at(14, 10, 30))
        XCTAssertEqual(often.next(after: at(14, 10, 30), calendar: calendar), at(14, 11, 0), "after, not at")
        XCTAssertEqual(often.next(after: at(14, 23, 45), calendar: calendar), at(15, 0, 0), "over midnight")
        XCTAssertEqual(often.label(), "Every 30 minutes")
        let working = ScheduleTime.every(minutes: 120, from: 9 * 60, until: 18 * 60)
        XCTAssertEqual(working.next(after: at(14, 8, 0), calendar: calendar), at(14, 9, 0))
        XCTAssertEqual(working.next(after: at(14, 9, 0), calendar: calendar), at(14, 11, 0))
        XCTAssertEqual(working.next(after: at(14, 17, 30), calendar: calendar), at(15, 9, 0), "nothing after the last of the day")
        XCTAssertEqual(working.label(), "Every 2 hours, 09:00 to 18:00")
        XCTAssertEqual(ScheduleTime.every(minutes: 60, from: nil, until: nil).label(), "Every hour")
        XCTAssertEqual(ScheduleTime.every(minutes: 90, from: nil, until: nil).label(), "Every 90 minutes")

        let some = ScheduleTime.dates([at(20, 9, 0), at(16, 9, 0)])
        XCTAssertEqual(some.next(after: at(14, 0, 0), calendar: calendar), at(16, 9, 0))
        XCTAssertEqual(some.next(after: at(16, 9, 0), calendar: calendar), at(20, 9, 0))
        XCTAssertNil(some.next(after: at(21, 0, 0), calendar: calendar))
        XCTAssertTrue(some.label().hasPrefix("On 2 dates, from "))
        XCTAssertEqual(ScheduleTime.dates([]).label(), "On no date")
        for when in [often, working, some] { XCTAssertEqual(try JSONDecoder().decode(ScheduleTime.self, from: JSONEncoder().encode(when)), when) }

        // As a build before these were added saved it.
        let old =
            #"{"id":"s","name":"Morning","agent":"claude","folder":"/p","prompt":"go","when":{"limitReset":{}},"permissions":"ask","enabled":true,"catchUp":true,"warningAccepted":false,"runs":[{"at":0,"started":true,"note":"Started"}]}"#
        var schedule = try XCTUnwrap(MessageCoding.decode(Schedule.self, from: Data(old.utf8)))
        XCTAssertEqual(schedule.condition, .always)
        XCTAssertFalse(schedule.waitsForPrevious || schedule.inWorktree)
        XCTAssertNil(schedule.maxMinutes)
        XCTAssertEqual(schedule.runs.first?.summary, "Started")
        XCTAssertEqual(schedule.runs.first?.hasOutput, false)

        // What is said of a run once it is over.
        var run = ScheduleRun(at: at(14, 9, 0), started: true, session: 3, note: "Started")
        run.ended = at(14, 9, 12)
        run.outcome = "Done"
        XCTAssertEqual(run.duration, 12 * 60)
        XCTAssertEqual(run.summary, "Done, after 12 min")
        XCTAssertEqual(ScheduleRun(at: at(14, 9, 0), started: false, note: "Skipped: nothing is changed in the folder").summary, "Skipped: nothing is changed in the folder")

        // A copy: its own id and name, off, without the runs.
        schedule.edits = [ScheduleEdit(at: at(14, 9, 0), what: ["x"])]
        let copy = schedule.duplicate(named: ["Morning", "Morning copy"])
        XCTAssertEqual(copy.name, "Morning copy 2")
        XCTAssertNotEqual(copy.id, schedule.id)
        XCTAssertFalse(copy.enabled)
        XCTAssertEqual(copy.runs, [])
        XCTAssertEqual(copy.edits, [])
        XCTAssertEqual(copy.prompt, "go")

        // What changed, in words.
        var changed = schedule
        changed.name = "Evening"
        changed.prompt = "go on"
        changed.condition = .afterPull
        changed.inWorktree = true
        changed.waitsForPrevious = true
        changed.enabled = false
        XCTAssertEqual(
            changed.changes(from: schedule),
            [
                "Renamed from “Morning” to “Evening”", "The prompt was changed", "Turned off", "A run now waits for the one before it",
                "Runs: every time → only after a pull brought new commits", "Each run is now in a new worktree",
            ])
        XCTAssertEqual(schedule.changes(from: schedule), [])
        XCTAssertEqual(
            ScheduleOverview.Run.id(schedule: "s", at: Date(timeIntervalSince1970: 5)),
            ScheduleOverview.Run(schedule: schedule, run: ScheduleRun(at: Date(timeIntervalSince1970: 5), started: false, note: "")).id)
    }

    /// WT-18 (#43): what a worktree's chip says, and what is asked before
    /// one is thrown away, the same on both apps.
    func testWhatAWorktreesChipSays() {
        let own = WorktreeInfo(path: "/code/project", branch: "main", isMain: true, changed: 1)
        // Named by its folder, its branch said beside it (the owner's decision, 2026-11-22).
        XCTAssertEqual(own.chipTitle, "project")
        XCTAssertEqual(own.branchWords, "main")
        // In words beside the numbers (#50).
        XCTAssertEqual(own.chipCounts, "1 changed")
        XCTAssertEqual(own.chipHelp, "The folder itself, on main, 1 file changed")
        let busy = WorktreeInfo(path: "/code/project/.agentterm/worktrees/x", branch: "x", isMain: false, ahead: 2, changed: 3, inUse: true, isAgentTerm: true)
        XCTAssertEqual(busy.chipCounts, "3 changed · 2 ahead")
        XCTAssertEqual(CountWords.files(1), "1 file")
        XCTAssertEqual(CountWords.files(3), "3 files")
        XCTAssertEqual(CountWords.commits(1), "1 commit")
        XCTAssertEqual(CountWords.commits(2), "2 commits")
        XCTAssertEqual(busy.chipHelp, "A worktree, on x, 3 files changed, 2 commits ahead, a session runs in it")
        XCTAssertEqual(WorktreeInfo(path: "/code/review", branch: nil, isMain: false).chipTitle, "review")
        XCTAssertEqual(WorktreeInfo(path: "/code/review", branch: nil, isMain: false).branchWords, "a detached HEAD")
        // Another branch checked out in it: the same name.
        XCTAssertEqual(WorktreeInfo(path: "/code/project/.agentterm/worktrees/agentterm/claude-1", branch: "other", isMain: false).chipTitle, "claude-1")
        XCTAssertEqual(WorktreeInfo(path: "/code/clean", branch: "clean", isMain: false).chipCounts, "")
        let gone = WorktreeInfo(path: "/gone", branch: "old", isMain: false, changed: 4, missing: true)
        XCTAssertEqual(gone.chipCounts, "missing")
        XCTAssertEqual(gone.chipHelp, "A worktree, on old, its folder is gone")

        XCTAssertEqual(WorktreeWords.discardTitle(busy), "Throw away x?")
        XCTAssertEqual(WorktreeWords.discardMessage(busy), "It has work that is not merged: 2 ahead, 3 changed, in use. It will be lost.")
        XCTAssertEqual(WorktreeWords.discardMessage(WorktreeInfo(path: "/code/clean", branch: "clean", isMain: false)), "Its folder is removed.")
        XCTAssertEqual(WorktreeWords.merge(into: own), "Merge into main")
        XCTAssertEqual(WorktreeWords.merge(into: nil), "Merge into the folder's branch")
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

    /// GIT-21 (#39): what is asked before changes are discarded, the same
    /// on the Mac and the iPhone.
    func testWhatIsAskedBeforeDiscarding() {
        let changed = FileDiff(path: "src/notes.txt", added: 1, deleted: 0, isUntracked: false, patch: "")
        let new = FileDiff(path: "docs/new guide.md", added: 3, deleted: 0, isUntracked: true, patch: "")
        let one = DiscardQuestion(files: [changed])
        XCTAssertEqual(one.title, "Discard the changes to notes.txt?")
        XCTAssertTrue(one.message.contains("cannot be undone"))
        XCTAssertEqual(one.confirm, "Discard Changes")
        let trashed = DiscardQuestion(files: [new])
        XCTAssertEqual(trashed.title, "Move new guide.md to the Trash?")
        XCTAssertTrue(trashed.message.contains("put back from the Trash"))
        XCTAssertEqual(trashed.confirm, "Move to Trash")
        let all = DiscardQuestion(files: [changed, changed, new])
        XCTAssertEqual(all.title, "Discard all 3 changes?")
        XCTAssertEqual(
            all.message, "2 files go back to what is staged or to the last commit, which cannot be undone. 1 new file is moved to the Trash of the Mac.")
        XCTAssertEqual(all.confirm, "Discard All")
        XCTAssertEqual(DiscardQuestion(files: [new, new]).message, "2 new files are moved to the Trash of the Mac.")
        XCTAssertEqual(changed.discardLabel, "Discard changes to notes.txt")
        XCTAssertEqual(new.discardLabel, "Move new guide.md to the Trash")
    }

    /// GIT-27 (#35): a branch in words, and what is asked before one is
    /// deleted: once when nothing is lost, twice when its commits would be.
    func testABranchInWordsAndWhatIsAskedBeforeDeletingOne() throws {
        let merged = BranchInfo(name: "spare", isMerged: true)
        let own = BranchInfo(name: "feature/x", upstream: "origin/feature/x", ahead: 2, behind: 1)
        XCTAssertEqual(own.tracking, "2 ahead, 1 behind")
        XCTAssertEqual(BranchInfo(name: "old", upstream: "origin/old", upstreamGone: true).tracking, "its remote branch is gone")
        XCTAssertEqual(merged.tracking, "")
        XCTAssertEqual(BranchInfo(name: "origin/feature/login", isRemote: true).localName, "feature/login")
        XCTAssertEqual(own.localName, "feature/x")
        XCTAssertNotEqual(BranchInfo(name: "x").id, BranchInfo(name: "x", isRemote: true).id)

        let once = DeleteBranchQuestion(branch: merged, into: "main")
        XCTAssertEqual(once.title, "Delete the branch “spare”?")
        XCTAssertEqual(once.message, "Everything on it is on “main” too, so nothing is lost.")
        XCTAssertEqual(once.confirm, "Delete Branch")
        let first = DeleteBranchQuestion(branch: own, into: "main")
        XCTAssertTrue(first.message.contains("asked once more"))
        XCTAssertEqual(first.confirm, "Delete…")
        let second = DeleteBranchQuestion(branch: own, into: "main", again: true)
        XCTAssertEqual(second.title, "Delete “feature/x” and lose its commits?")
        XCTAssertEqual(second.confirm, "Delete and Lose Its Commits")

        let message = ServerMessage.gitBranches(path: "/p", branches: [merged, own])
        XCTAssertEqual(try XCTUnwrap(MessageCoding.decode(ServerMessage.self, from: MessageCoding.encode(message))), message)
    }

    /// GIT-33 (#37): what is asked before a push is forced, and the setting
    /// that fetches by itself, on unless turned off.
    func testWhatIsAskedBeforeAForcedPush() throws {
        let one = ForcePushQuestion(branch: "main", upstream: "origin/main", loses: ["abc1234 theirs: a line"])
        XCTAssertEqual(one.title, "Force push “main” to origin/main?")
        XCTAssertTrue(one.message.hasPrefix("This commit on origin/main is not in “main” and will be gone from it there:\n\n• abc1234 theirs: a line"), one.message)
        XCTAssertTrue(one.isNeeded)
        XCTAssertEqual(one.confirm, "Force Push")
        let many = ForcePushQuestion(branch: "main", upstream: "origin/main", loses: (1...11).map { "h\($0) commit \($0)" })
        XCTAssertTrue(many.message.contains("These 11 commits on origin/main are not in “main”"))
        XCTAssertTrue(many.message.contains("• h8 commit 8\n… and 3 more"), many.message)
        XCTAssertFalse(many.message.contains("commit 9"))
        let none = ForcePushQuestion(branch: "main", upstream: "origin/main", loses: [])
        XCTAssertFalse(none.isNeeded)
        XCTAssertTrue(none.message.contains("a push without force does the same"))

        XCTAssertTrue(DisplaySettings().fetchAutomatically)
        let old = try JSONDecoder().decode(DisplaySettings.self, from: Data(#"{"temperatureUnit":"celsius","diffLayout":"split","changesView":"tree"}"#.utf8))
        XCTAssertTrue(old.fetchAutomatically, "on for settings saved before there was the choice")
        var off = DisplaySettings()
        off.fetchAutomatically = false
        XCTAssertFalse(try JSONDecoder().decode(DisplaySettings.self, from: JSONEncoder().encode(off.checked)).fetchAutomatically)
        for message in [
            ServerMessage.gitFetched(path: "/p", problem: "no route", automatic: true), .gitForcePushPreview(path: "/p", upstream: nil, loses: []),
            .gitForcePushPreview(path: "/p", upstream: "origin/main", loses: ["abc1234 theirs"], at: "abc1234def"),
        ] {
            XCTAssertEqual(try XCTUnwrap(MessageCoding.decode(ServerMessage.self, from: MessageCoding.encode(message))), message)
        }
    }

    /// GIT-39 (#36): where the commits of a list are drawn in the graph
    /// beside them: one lane for a line of history, a second where a branch
    /// parts and until it meets again.
    func testTheGraphBesideAListOfCommits() {
        func commit(_ hash: String, _ parents: String...) -> CommitInfo { CommitInfo(hash: hash, parents: parents, subject: hash) }
        // A straight line: everything in the first lane.
        let line = CommitGraphRow.rows(for: [commit("c", "b"), commit("b", "a"), commit("a")])
        XCTAssertEqual(line.map(\.lane), [0, 0, 0])
        XCTAssertEqual(line.map(\.width), [1, 1, 1])
        XCTAssertEqual(line[0].incoming, [:])
        XCTAssertEqual(line[0].outgoing, [0: 0])
        XCTAssertEqual(line[2].outgoing, [:], "the first commit goes on to nothing")

        // m merges s into the line: s is drawn beside it until b, where they parted.
        let merged = CommitGraphRow.rows(for: [commit("m", "c", "s"), commit("c", "b"), commit("s", "b"), commit("b", "a"), commit("a")])
        XCTAssertEqual(merged.map(\.lane), [0, 0, 1, 0, 0])
        XCTAssertEqual(merged[0].outgoing, [0: 0, 1: 0], "the second parent's lane starts at the merge")
        XCTAssertEqual(merged[1].incoming, [0: 0, 1: 1], "the side passes by")
        XCTAssertEqual(merged[2].incoming, [0: 0, 1: 1])
        XCTAssertEqual(merged[3].incoming, [0: 0, 1: 0], "both end at the commit they parted from")
        XCTAssertEqual(merged[3].outgoing, [0: 0])
        XCTAssertEqual(merged.map(\.width), [2, 2, 2, 2, 1])
        XCTAssertEqual(CommitGraphRow.rows(for: []), [])

        let question = CommitActionQuestion(.revert, commit: CommitInfo(hash: "abcdef1234", subject: "add two"), onto: "main")
        XCTAssertEqual(question.title, "Revert abcdef1?")
        XCTAssertTrue(question.message.contains("takes back what “add two” changed"))
        XCTAssertEqual(CommitActionQuestion(.cherryPick, commit: CommitInfo(hash: "abcdef1234", subject: "x"), onto: nil).title, "Pick abcdef1 onto the checked out commit?")
    }

    /// GIT-46 (#38): a stash in words, from what git notes of it, and what
    /// is asked before one is dropped.
    func testAStashInWords() throws {
        let named = StashInfo(hash: "h1", ref: "stash@{0}", noted: "On feature/login: half of the login", date: Date(timeIntervalSince1970: 5))
        XCTAssertEqual(named.message, "half of the login")
        XCTAssertEqual(named.branch, "feature/login")
        let unnamed = StashInfo(hash: "h2", ref: "stash@{1}", noted: "WIP on main: abc1234 docs: the last commit", date: Date(timeIntervalSince1970: 5))
        XCTAssertEqual(unnamed.message, "Changes on abc1234 docs: the last commit")
        XCTAssertEqual(unnamed.branch, "main")
        XCTAssertEqual(StashInfo(hash: "h3", ref: "stash@{2}", noted: "something of its own", date: Date()).message, "something of its own")
        let question = DropStashQuestion(stash: named)
        XCTAssertEqual(question.title, "Drop the stash “half of the login”?")
        XCTAssertTrue(question.message.contains("cannot be brought back"))
        let message = ServerMessage.gitStashes(path: "/p", stashes: [named, unnamed])
        XCTAssertEqual(try XCTUnwrap(MessageCoding.decode(ServerMessage.self, from: MessageCoding.encode(message))), message)
    }

    /// GIT-50 (#41): what is asked before the last commit is undone or
    /// amended: once, and once more when a remote has it already.
    func testWhatIsAskedBeforeTheLastCommitIsRewritten() throws {
        let commit = CommitInfo(hash: "abcdef1234", subject: "add two")
        let mine = LastCommit(commit: commit, message: "add two")
        let pushed = LastCommit(commit: commit, message: "add two", isPushed: true)
        let undo = RewriteCommitQuestion(.undo, last: mine)
        XCTAssertEqual(undo.title, "Undo the commit “add two”?")
        XCTAssertEqual(undo.message, "The branch goes back to the commit before it. What it changed stays staged, so nothing is lost.")
        XCTAssertEqual(undo.confirm, "Undo Commit")
        let first = RewriteCommitQuestion(.undo, last: pushed)
        XCTAssertTrue(first.message.hasSuffix("It is pushed already: you are asked once more."))
        XCTAssertEqual(first.confirm, "Undo…")
        let second = RewriteCommitQuestion(.undo, last: pushed, again: true)
        XCTAssertEqual(second.title, "Undo a commit that is already pushed?")
        XCTAssertTrue(second.message.contains("the next push has to be forced"))
        XCTAssertEqual(second.confirm, "Undo Anyway")
        XCTAssertEqual(RewriteCommitQuestion(.amend, last: pushed).confirm, "Amend Anyway")
        let message = ServerMessage.gitLastCommit(path: "/p", last: pushed)
        XCTAssertEqual(try XCTUnwrap(MessageCoding.decode(ServerMessage.self, from: MessageCoding.encode(message))), message)
    }

    /// GIT-54 (#40): a diff taken apart into hunks, and a patch that holds
    /// one hunk or some of its lines, for each of the three uses.
    func testADiffTakenApartAndAPartOfItAsAPatch() throws {
        let patch = """
            @@ -1,4 +1,4 @@ func first()
             one
            -two
            +TWO
             three
             four
            @@ -20,3 +20,4 @@
             twenty
            +more
             twenty-one
             twenty-two
            """
        let hunks = PatchParts.hunks(of: patch)
        XCTAssertEqual(hunks.count, 2)
        XCTAssertEqual(hunks[0].section, "func first()")
        XCTAssertEqual(hunks[0].oldStart, 1)
        XCTAssertEqual(hunks[1].newStart, 20)
        XCTAssertEqual(hunks[0].changed, [1, 2])
        XCTAssertEqual(hunks[0].added, 1)
        XCTAssertEqual(hunks[0].removed, 1)
        XCTAssertEqual(hunks[1].lines, [" twenty", "+more", " twenty-one", " twenty-two"])

        // A whole hunk, with the names git needs before it.
        XCTAssertEqual(
            PatchParts.patch(path: "src/a.swift", hunk: hunks[1], use: .stage),
            "diff --git a/src/a.swift b/src/a.swift\n--- a/src/a.swift\n+++ b/src/a.swift\n@@ -20,3 +20,4 @@\n twenty\n+more\n twenty-one\n twenty-two\n")
        // Only the line put in, applied forward: the line taken out is still there, so it stays as a line both sides have.
        XCTAssertEqual(
            PatchParts.patch(path: "a", hunk: hunks[0], picked: [2], use: .stage)?.components(separatedBy: "\n").dropFirst(3).joined(separator: "\n"),
            "@@ -1,4 +1,5 @@\n one\n two\n+TWO\n three\n four\n")
        // The same line, applied the other way round: the line taken out is not on that side, so it goes.
        XCTAssertEqual(
            PatchParts.patch(path: "a", hunk: hunks[0], picked: [2], use: .discard)?.components(separatedBy: "\n").dropFirst(3).joined(separator: "\n"),
            "@@ -1,3 +1,4 @@\n one\n+TWO\n three\n four\n")
        XCTAssertNil(PatchParts.patch(path: "a", hunk: hunks[0], picked: [], use: .stage), "nothing picked is no patch")
        XCTAssertTrue(PatchParts.Use.unstage.reversed && PatchParts.Use.discard.reversed && !PatchParts.Use.stage.reversed)
        XCTAssertEqual(PatchParts.hunks(of: "@@ -1 +1 @@\n-a\n+b\n… diff truncated …").first?.lines, ["-a", "+b"])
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

    /// GIT-69 (#50): the hunk a diff was cut off in is shown, and is not
    /// offered as a part: what is left of it may end in the middle of a
    /// line, and a patch of it would stage text the file does not have.
    func testTheHunkADiffWasCutOffInIsNotAPart() throws {
        let cut = "@@ -1,2 +1,2 @@\n one\n-two\n+TWO\n@@ -40,2 +40,3 @@\n forty\n+let value = compu\n… diff truncated …"
        let hunks = PatchParts.hunks(of: cut)
        XCTAssertEqual(hunks.count, 2)
        XCTAssertEqual(hunks[1].lines, [" forty", "+let value = compu"], "shown as far as it goes")
        XCTAssertEqual(hunks.map(\.isCut), [false, true])
        XCTAssertNotNil(PatchParts.patch(path: "a", hunk: hunks[0], use: .stage), "a hunk before the cut is whole")
        XCTAssertNil(PatchParts.patch(path: "a", hunk: hunks[1], use: .stage))
        XCTAssertNil(PatchParts.patch(path: "a", hunk: hunks[1], picked: [0], use: .discard))
    }
}

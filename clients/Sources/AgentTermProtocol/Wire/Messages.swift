import Foundation

/// Version of the wire protocol. Bumped on incompatible changes.
public let agenttermProtocolVersion = 48

/// How the version a host speaks compares with this build's. The two apps
/// of one release speak the same; anything else is not supported together.
public enum ProtocolMatch: Equatable, Sendable {
    case same
    /// The host is from an older release than this app.
    case hostOlder
    /// The host is from a newer release than this app.
    case hostNewer

    public init(host: Int, own: Int = agenttermProtocolVersion) {
        self = host == own ? .same : (host < own ? .hostOlder : .hostNewer)
    }
}

/// Default TCP port the host daemon listens on.
public var agenttermDefaultPort: UInt16 { AppChannel.current.defaultPort }

public typealias SessionID = UInt32

/// Size of a terminal grid in character cells.
public struct TermSize: Codable, Equatable, Hashable, Sendable {
    public var cols: Int
    public var rows: Int

    public init(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
    }

    public static let `default` = TermSize(cols: 80, rows: 24)

    /// Clamps to a range every PTY and emulator can handle.
    public var clamped: TermSize {
        TermSize(cols: min(max(cols, 2), 1000), rows: min(max(rows, 2), 1000))
    }
}

public struct SessionInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: SessionID
    /// Short label shown in the UI, e.g. "claude" or "zsh".
    public var title: String
    /// Working directory the session was started in.
    public var cwd: String
    public var size: TermSize
    public var createdAt: Date
    /// Id of the agent running in the session ("claude", "codex", "agy",
    /// "copilot"), or nil for a shell or any other program.
    public var agent: String?
    /// What the session is about: the title of the conversation the agent is
    /// having in it. Nil until the agent has saved one.
    public var summary: String?
    /// The agent's own id of that conversation, once it is known.
    public var conversationID: String?
    /// What the conversation has used, as far as the agent records it.
    public var usage: SessionUsage?
    /// What the agent is doing, as it says it itself. Nil when that is not
    /// known: a shell, an agent that has said nothing yet.
    public var state: AgentState?
    /// What its agent is at while it works, as far as it says.
    public var activity: AgentActivity?
    /// Why the state of this session's agent is not known, or not all of
    /// it, and what to do about it, when there is something to say.
    public var stateNote: String?
    /// Its agent is done, and no device has shown the session since (#67),
    /// nor dismissed its notice; both tell the host `noticeSeen`. Nil or
    /// false for every other session.
    public var unseen: Bool?
    /// An agent typed by hand in this shell, while it runs (#129): its
    /// id, as the host found it in front in the terminal.
    public var typedAgent: String?
    /// Whether the agent of this session, or the one typed in it, talks to
    /// AgentTerm: its hooks (#129). Nil for a session with no agent.
    public var link: AgentLink?
    /// Whether ending this session stops a program at work: a command run
    /// in a shell, or the command a session was started with. False for a
    /// shell at its prompt; nil for an agent's session, whose `state` says.
    public var running: Bool?

    public init(
        id: SessionID, title: String, cwd: String, size: TermSize, createdAt: Date,
        agent: String? = nil, summary: String? = nil, conversationID: String? = nil, usage: SessionUsage? = nil,
        state: AgentState? = nil, stateNote: String? = nil
    ) {
        self.id = id
        self.title = title
        self.cwd = cwd
        self.size = size
        self.createdAt = createdAt
        self.agent = agent
        self.summary = summary
        self.conversationID = conversationID
        self.usage = usage
        self.state = state
        self.stateNote = stateNote
    }

    /// What to call the session in a list: its summary, or its title until
    /// there is one.
    public var displayName: String { summary ?? title }

    /// Whether ending it stops work in progress, which is asked first: an
    /// agent, started or typed, that is not done with its turn (one whose
    /// state is not known is taken to be at work) or compacts its
    /// conversation, or a program running in
    /// a shell. A shell at its prompt and a done agent end at once.
    public var isBusy: Bool {
        if agent != nil || typedAgent != nil {
            if case .done? = state { return activity?.kind == .compacting }
            return true
        }
        return running == true
    }
}

public struct CreateRequest: Codable, Equatable, Sendable {
    /// Command line run through the user's login shell (`$SHELL -l -i -c`).
    /// `nil` starts a plain interactive login shell.
    public var command: String?
    /// Working directory. `nil` means the user's home directory.
    public var cwd: String?
    public var title: String?
    public var size: TermSize
    /// Text typed into the session once it has started, as a person types
    /// it, without Return: the user reads it there, then runs it or not.
    /// An agent's install command, for one (`AgentInstallGuide`).
    public var typed: String?
    /// A number the client picks for this launch (#189), given back to it
    /// alone with the session made (`attached`'s `request`) or with the
    /// refusal (`error`'s `request`), so that it knows its own launch from
    /// a session started elsewhere meanwhile. Nil when it does not ask.
    public var requestID: Int?

    public init(
        command: String? = nil, cwd: String? = nil, title: String? = nil, size: TermSize = .default, typed: String? = nil,
        requestID: Int? = nil
    ) {
        self.command = command
        self.cwd = cwd
        self.title = title
        self.size = size
        self.typed = typed
        self.requestID = requestID
    }
}

/// A coding agent CLI the host knows how to launch.
public struct AgentInfo: Codable, Equatable, Identifiable, Sendable {
    /// Stable identifier, also the command name: "claude", "codex", "agy", "copilot".
    public var id: String
    public var name: String
    /// Resolved location on the host, or `nil` when the CLI is not installed.
    public var path: String?

    public var isInstalled: Bool { path != nil }

    public init(id: String, name: String, path: String?) {
        self.id = id
        self.name = name
        self.path = path
    }
}

/// A device that was paired with the host and holds its own token.
public struct DeviceInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var pairedAt: Date
    /// When the device last connected, if it ever did after pairing.
    public var lastSeenAt: Date?
    public var isConnected: Bool
    /// What it said it is (#157); nil until it does.
    public var kind: DeviceKind?

    public init(id: String, name: String, pairedAt: Date, lastSeenAt: Date?, isConnected: Bool, kind: DeviceKind? = nil) {
        self.id = id
        self.name = name
        self.pairedAt = pairedAt
        self.lastSeenAt = lastSeenAt
        self.isConnected = isConnected
        self.kind = kind
    }
}

/// JSON text frames sent by a client.
public enum ClientMessage: Codable, Equatable, Sendable {
    /// Must be the first message on a connection, unless the client is
    /// pairing. The token is a paired device's own, or the host's local one.
    /// `kind` is what the device is (#157); nil from one that does not say.
    case hello(token: String, client: String, kind: DeviceKind? = nil)
    /// First message of a device that is not paired yet. Trades a pairing
    /// code, which works once and for a few minutes, for a token of its own.
    case pair(code: String, device: String, kind: DeviceKind? = nil)
    /// The four below are only accepted from the host's own machine.
    /// Asks for a new pairing code. Any earlier code stops working.
    case createPairingCode
    case cancelPairingCode
    case listDevices
    /// Takes a device's token away and disconnects it.
    case revokeDevice(id: String)
    /// Has the Mac listen a way, or stop. From the Mac's own app only.
    case setRemoteWay(RemoteWay, on: Bool)
    /// Asks what each way is like now, answered with `remoteWays`.
    case checkRemoteWays
    /// From a device: where else it reaches this Mac. Answered with `routes`,
    /// now and whenever that changes.
    case routes
    case list
    /// Asks which agent CLIs are installed on the host.
    case agents(refresh: Bool)
    /// Starts a session and attaches the sender to it.
    case create(CreateRequest)
    /// Starts receiving a session. Watching does not change the session's
    /// size, unless nobody else is attached. `have` is how far into the
    /// session's output the sender's terminal already is, as `replaying`
    /// and what followed it told: the host then sends only what came after,
    /// when it still keeps that. Nil for a terminal that starts empty.
    /// `history` is how many of the lines above the screen to send, the
    /// nearest ones; nil for all of them. A phone opens a long session with
    /// a few hundred and attaches again with more as it scrolls up.
    case attach(session: SessionID, size: TermSize, have: Int? = nil, history: Int? = nil)
    case detach(session: SessionID)
    /// Reports that the sender's own grid changed (a window was resized, a
    /// keyboard appeared). The session follows only if the sender is the one
    /// driving it.
    case resize(session: SessionID, size: TermSize)
    /// The user is using the session on this client: it becomes the driver
    /// and the session takes its size.
    case takeControl(session: SessionID, size: TermSize)
    /// Ends a session; an agent's with the shells beside it
    /// (#145, protocol 29).
    case kill(session: SessionID)
    /// Adds a project folder to the list every client shares.
    case addFolder(path: String)
    case removeFolder(path: String)
    /// Puts a listed folder just before another, or last when `before` is nil.
    case moveFolder(path: String, before: String?)
    /// Asks for what the agents' accounts have used and have left. With
    /// `refresh`, the agents' services are asked again first.
    case accountUsage(refresh: Bool)
    /// Replaces how the tabs are arranged: order, pins and groups. The host
    /// keeps it and passes it on, so the Mac and the phones show the same.
    case setTabLayout(TabLayout)
    /// Has the host start when the user logs in to the Mac, or not. Answered
    /// with `startAtLogin` to every client.
    case setStartAtLogin(Bool)
    /// Keep the Mac awake while sessions are running, or stop doing so.
    case setKeepAwake(Bool)
    /// Replaces how the Mac is kept awake: the display too, only on power,
    /// and for how long. `until` is the host's to set and is ignored here.
    case setKeepAwakeOptions(KeepAwakeOptions)
    /// Asks for what each agent has of AgentTerm's in its own
    /// configuration (#129). Answered with `agentSetup`.
    case agentSetupStatus
    /// Adds AgentTerm's hooks to an agent's own
    /// configuration, or to every installed one's (nil), or takes them out,
    /// as `agenttermd setup` does. Answered with `agentSetup` when it starts
    /// and when it is done.
    case runAgentSetup(agent: String?, remove: Bool)
    /// Asks which folders are inside a folder, or inside home when `path` is nil.
    case listDirectory(path: String?)
    /// The user has seen the report of a part that stopped: it is no longer
    /// sent, to this client or any other. Answered with `failures` to all.
    case dismissFailure(id: String)
    /// How shells are started (Settings > Shell). Answered with
    /// `shellSettings` to every device, or an error for a program that does
    /// not run.
    case setShellSettings(ShellSettings)
    /// A reply to an agent where it was told of (#22): typed into the
    /// session, then Return, only while its agent is still in `to`, the
    /// state the reply answers. One that comes after it moved on is dropped.
    /// `picked` are the choices of a question that takes several, `text` then
    /// what the user adds in their own words, or empty.
    case answer(session: SessionID, to: AgentState, text: String, picked: [String]?)
    /// The Mac app is in front, or is no longer: then the Mac is in use.
    case appInFront(Bool)
    /// A device's app went to the background (true) or came back to the
    /// front (false) (#190): sent at each change and on connecting. In the
    /// background the device is away, though iOS may keep its connection
    /// open while it is suspended, and is told through Apple only.
    case deviceInBackground(Bool)
    /// The user opened this session on this device while its agent was
    /// done or waited, in `state`, or dismissed its notice: what it
    /// was told about is seen (#60). The host passes it on to the other
    /// devices, which hide their notice of it, and a done session is no
    /// longer unseen (#67).
    case noticeSeen(session: SessionID, state: AgentState)
    /// Someone used the Mac app: a key or a click in its window. The Mac
    /// is then in use again after a device was used.
    case used
    /// From a device: tell it through Apple while it is away (#66), with
    /// what that takes. Answered with `pushState`.
    case pushRegister(PushRegistration)
    /// From a device: no longer. Answered with `pushState(.off)`.
    case pushUnregister
    /// A notice was opened or dismissed on this device (#66): handled on
    /// every device.
    case handleNotice(id: UInt64, how: Notice.Handled.How)
    /// From a device registered for push: the push tokens of its Live
    /// Activity (#168), to keep it true while the app is asleep, and the one
    /// that starts one; nil for none, when it is switched off.
    case liveActivity(token: String?, startToken: String?)
    /// A picture for the agent of this session, JPEG or PNG. The host keeps
    /// it in a file until the session ends and answers `pictureSaved`; the
    /// device types the path. `id` is the device's own number for it.
    case savePicture(id: Int, session: SessionID, data: Data)
    /// Asks for a file the user touched in this session's terminal, `path` as
    /// it is written there: relative to the session's folder unless it is
    /// whole. Answered with `fileRead`.
    case readFile(id: Int, session: SessionID, path: String)
    /// The user opens a web server of the computer's own, on this port.
    /// Answered with `web`.
    case openWeb(id: Int, port: Int)
    /// Opens a connection to a port of the computer, by a number the device
    /// picks. Its bytes follow in frames (`DataFrame.Kind.tunnel`).
    case tunnelOpen(id: UInt32, port: Int)
    /// So many more bytes of it were taken (`WebTunnel.window`).
    case tunnelTook(id: UInt32, bytes: Int)
    case tunnelClose(id: UInt32)
}

extension ClientMessage {
    /// The first protocol this message is in, for those added since 33:
    /// a host of an earlier one cannot read it, and answers "malformed
    /// message" (#214). Right after an update the app talks for a moment
    /// to the host it found running, which is of the release before. A
    /// message added to the protocol is named here with its number.
    public var since: Int {
        switch self {
        case .deviceInBackground: return 36
        case .setRemoteWay, .checkRemoteWays: return 46
        case .routes: return 47
        case .savePicture, .readFile, .openWeb, .tunnelOpen, .tunnelTook, .tunnelClose: return 48
        default: return 0
        }
    }

    /// Whether a host at this protocol has the message.
    public func isKnown(toHostAt version: Int) -> Bool { since <= version }
}

/// JSON text frames sent by the host.
public enum ServerMessage: Codable, Equatable, Sendable {
    /// `release`: the version of AgentTerm the host is from ("0.10.0"), as
    /// its app bundle says, "dev" outside one; `revision`: what the host is
    /// built from (`AppVersion.hostRevision`), nil outside an app bundle.
    /// Both nil from a host before protocol 23 (#121).
    case welcome(version: Int, host: String, release: String? = nil, revision: String? = nil)
    case sessions([SessionInfo])
    case agents([AgentInfo])
    /// Project folders on the host, in the order they were added.
    case folders([String])
    /// The sender is attached to this session. `request` is the
    /// `CreateRequest.requestID` of the `create` that made it (#189), sent
    /// only to the client that asked; nil for any other attach.
    case attached(SessionInfo, request: Int? = nil)
    /// Sent after `attached`, before the session's earlier output: where in
    /// the session's output what follows starts. It is the `have` the
    /// client attached with when the host could go on from there. Any other
    /// number means all that is kept comes again, for a terminal that
    /// starts empty. `above` is how many lines the host keeps above the
    /// screen, whether or not all of them follow.
    case replaying(session: SessionID, from: Int, above: Int? = nil)
    /// Sent after `attached` and the session's earlier output that follows
    /// it: everything before this was a replay of what already happened.
    case replayed(session: SessionID)
    /// The PTY now has this size. `driver` is true when the receiving client
    /// is the one whose size was chosen; `by` names that client when it is
    /// another (#120).
    case resized(session: SessionID, size: TermSize, driver: Bool, by: SizeDriver? = nil)
    case exited(session: SessionID, status: Int32)
    /// What the host refused or what failed, in words. `request` is the
    /// `CreateRequest.requestID` of the `create` it refused (#189); nil for
    /// every other error.
    case error(String, request: Int? = nil)
    /// Answer to `pair`: the token this device connects with from now on.
    case paired(device: String, token: String)
    /// Answer to `createPairingCode`.
    case pairingCode(code: String, expiresAt: Date)
    /// The ways a device may reach this Mac, to the Mac's own app.
    case remoteWays([RemoteWayState])
    /// Where this Mac is reached now, to a device that asked with `routes`.
    case routes([MacRoute])
    /// The paired devices. Sent to the host's own machine when they change.
    case devices([DeviceInfo])
    case directory(DirectoryListing)
    /// What the accounts of the agents in use have used and have left. Sent
    /// when asked for and whenever it changes.
    case accountUsage([AccountUsage])
    /// How the tabs are arranged. Sent on connecting and when a client changes it.
    case tabLayout(TabLayout)
    /// Whether the Mac is kept awake while sessions are running. Sent on
    /// connecting and when a client changes it.
    case keepAwake(Bool)
    /// How the Mac is kept awake. Sent with `keepAwake`.
    case keepAwakeOptions(KeepAwakeOptions)
    /// What each agent has of AgentTerm's in its own configuration (#129).
    case agentSetup(AgentSetupReport)
    /// Whether the host starts when the user logs in to the Mac. Sent on
    /// connecting and when a client changes it, by a host that can do it.
    case startAtLogin(Bool)
    /// The parts of AgentTerm that stopped without being asked to and that
    /// the user has not seen yet, oldest first. Sent on connecting and
    /// whenever the list changes.
    case failures([PartFailure])
    /// How shells are started, the user's login shell, and the shells the
    /// Mac has to pick from. Sent on connecting and whenever it changes.
    case shellSettings(ShellSettings, loginShell: String, shells: [String])
    /// Whether someone is at the Mac (#22, #24): its app in front, or a key
    /// or the pointer used in the last five minutes; and not since a device
    /// (an iPhone, another Mac) was used, until the Mac app is used again.
    case macInUse(Bool)
    /// What this session's agent said or asks, in `state`, was seen on
    /// another device (#60): a notice of it is hidden here too. Also sent
    /// on connecting, for what was seen while this device was away.
    case noticeSeen(session: SessionID, state: AgentState)
    /// To a device: whether it is told through Apple while it is away
    /// (#66). Sent on connecting and in answer to `pushRegister`.
    case pushState(PushState)
    /// Something to tell the user of: new, for the app's own banner. A notification only once `noticeAlert` says so.
    case notice(Notice)
    /// Show this notice as a notification (#66): right after its `notice`
    /// when it alerts, nothing waiting (#234). The same moment on every
    /// device; sent once to each, and on connecting for what came while it
    /// was away and is still not handled. With the notice itself, which a
    /// device that connected after it was told does not have; nil from a
    /// host before 0.16.0.
    case noticeAlert(id: UInt64, notice: Notice? = nil)
    /// A notice was handled, on some device or by its agent moving on: it
    /// is taken away wherever it is shown.
    case noticeHandled(id: UInt64, handled: Notice.Handled)
    /// Answer to `savePicture`: where it is, or why it is not.
    case pictureSaved(id: Int, path: String?, problem: String?)
    /// Answer to `readFile`.
    case fileRead(id: Int, file: FileRead)
    /// Answer to `openWeb`: `problem` when nothing answers there. `ports` are
    /// the others that programs of this computer's sessions listen on, which
    /// the page may ask for too.
    case web(id: Int, ports: [Int], problem: String?)
    case tunnelTook(id: UInt32, bytes: Int)
    /// The server closed the connection, or there is none.
    case tunnelClosed(id: UInt32)
}

public enum MessageCoding {
    /// A number that is no number, or infinite, which JSON has no way to
    /// write, is written as text, and read back (#292): a figure of the Mac
    /// that came out so would otherwise make the whole message nothing.
    private static let numbers = (infinity: "Infinity", minusInfinity: "-Infinity", notANumber: "NaN")

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: numbers.infinity, negativeInfinity: numbers.minusInfinity, nan: numbers.notANumber)
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        d.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: numbers.infinity, negativeInfinity: numbers.minusInfinity, nan: numbers.notANumber)
        return d
    }()

    public static func encode<T: Encodable>(_ value: T) -> Data {
        // With numbers that are no numbers written as text, these plain
        // value types are always encoded.
        (try? encoder.encode(value)) ?? Data()
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? decoder.decode(type, from: data)
    }
}

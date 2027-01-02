#if os(macOS)
import AgentTermProtocol
import Foundation

extension HostServer {
    /// What a host is started with: the daemon's own, or a test's.
    public struct Configuration {
        public var port: UInt16
        public var token: String
        /// Also listen on the Mac's Tailscale address so paired phones can connect.
        /// The protocol version the host says it speaks. Only tests change
        /// it, to see what a client does with a host of another release.
        public var protocolVersion = agenttermProtocolVersion
        /// The release the host says it is from. Only tests change it, to
        /// see what the Mac does with a host left from another release (#121).
        public var release = AppVersion.current
        /// What the host says it is built from; tests change it (#121).
        public var revision = AppVersion.hostRevision
        public var listenOnTailscale: Bool
        /// Bytes of recent output kept per session, for a client that comes
        /// back after losing its connection: it is sent what it missed.
        public var scrollbackLimit: Int
        /// Lines above the screen kept per session and sent, with the
        /// screen, to a client that attaches.
        public var screenLines = Self.screenLinesKept
        /// The same as every host has it, for an app that counts on them.
        public static let screenLinesKept = 10_000
        /// A folder to take the agents' programs from, for tests: a
        /// session's command that starts with an agent's name then runs the
        /// program of that name in here, not the installed one the shell
        /// would find.
        public var agentsDirectory: String?
        /// What starts this host at login, for a host that can be. Nil for
        /// one that cannot: clients then show no switch for it.
        public var loginItem: LoginItem?
        /// Overrides agent detection, mainly for tests.
        public var detectAgents: () -> [AgentInfo]
        /// Where the shared folder list is saved. `nil` keeps it in memory only.
        public var foldersFile: URL?
        /// Where paired devices are saved. `nil` keeps them in memory only.
        public var devicesFile: URL?
        /// Home folder whose agent files name the conversations.
        public var home: String
        /// Where those reports are kept, one file per session, and what the
        /// agents' hooks tell of each session (`AgentHooks`).
        public var usageDirectory: URL?
        /// Where the pictures devices send are kept while their session runs.
        /// No space in it: Codex takes a path for a picture only then.
        public var picturesDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("agentterm-pictures-\(UUID().uuidString)")
        /// How long since a key or the pointer was used on the Mac, in
        /// seconds; nil when that is not known. A test stands one in.
        public var idleSeconds: () -> TimeInterval? = { MacUse.idleSeconds() }
        /// Asks the agents' services what their accounts have left. `nil`
        /// asks nobody, which is what tests want.
        public var fetchAccountUsage: ((String) -> AccountUsage?)?
        /// Whether the Mac is plugged in. Tests say so themselves.
        public var isOnPower: () -> Bool = { PowerSource.isOnPower }
        /// Takes or lets go of the hold that keeps the Mac awake (whether to
        /// hold, whether the display too) and says whether it is held. Nil
        /// for macOS's own; a test stands in one that refuses.
        public var holdAwake: ((_ held: Bool, _ display: Bool) -> Bool)?
        /// How often sessions are named and measured, in seconds. Tests
        /// shorten it.
        public var refreshInterval: TimeInterval = 6
        /// How often the Tailscale address is looked for and listened on.
        public var tailscaleInterval: TimeInterval = 15
        /// The Tailscale address, for a test: nil asks Tailscale.
        public var tailscaleAddress: (() -> String?)?
        /// The local network's addresses, for a test: nil asks the Mac.
        public var localAddresses: (() -> [String])?
        /// Which ways the user has this Mac listen. Nil keeps none.
        public var remoteWaysFile: URL?
        /// How the host stops itself when it can no longer be reached
        /// (#274): it ends, and whoever started it starts it again.
        public var stopItself: () -> Void = { exit(EXIT_FAILURE) }
        /// How long an agent's hooks have to be heard from
        /// before its session says they are missing (#129). Tests shorten it.
        public var linkGrace: TimeInterval = 20
        /// How long an agent's notice waits before it is a notification
        /// (`Notice.alertDelay`, #322). Tests shorten it.
        public var alertDelay: TimeInterval = Notice.alertDelay
        /// How long the Live Activity is kept, updated, with nothing
        /// working or waiting (`LiveActivityRule.keptIdle`). Tests shorten it.
        public var activityKeptIdle: TimeInterval = LiveActivityRule.keptIdle
        /// The relay that passes notices on to Apple for devices that are
        /// away (#66). Nil sends none: a development build, a test.
        public var pushRelay: URL?
        /// Where the devices that are told through Apple are kept, with
        /// their keys. Nil keeps them in memory only.
        public var pushesFile: URL?
        /// How the relay is asked; tests stand one in. Nil asks it over
        /// the network.
        public var pushTransport: PushCenter.Transport?
        /// Where the notices of the last 30 days are kept (#66). Nil keeps
        /// them in memory only.
        public var noticesFile: URL?
        /// How long after a session's output the program in front of its shell
        /// is looked at, for an agent typed by hand (#129). Tests shorten it.
        public var foregroundInterval: TimeInterval = 2
        /// Adds AgentTerm's hooks to the agents' own
        /// configuration when a client asks (#129). Nil does nothing: a
        /// test's host.
        public var agentSetup: AgentSetup?
        /// The time. A test sets its own clock.
        public var now: () -> Date = Date.init
        /// Where the host notes that it is running (`HostMarker`), so the
        /// host after it can tell that it died, and keeps the reports of
        /// parts that stopped until someone has seen them (`FailureLog`).
        /// Nil does neither.
        public var stateDirectory: URL?

        public init(
            port: UInt16 = agenttermDefaultPort,
            token: String,
            listenOnTailscale: Bool = true,
            scrollbackLimit: Int = 256 * 1024,
            loginItem: LoginItem? = nil,
            detectAgents: @escaping () -> [AgentInfo] = AgentDetector.detect,
            foldersFile: URL? = nil,
            devicesFile: URL? = nil,
            home: String = NSHomeDirectory(),
            usageDirectory: URL? = nil,
            fetchAccountUsage: ((String) -> AccountUsage?)? = nil
        ) {
            self.port = port
            self.token = token
            self.listenOnTailscale = listenOnTailscale
            self.scrollbackLimit = scrollbackLimit
            self.loginItem = loginItem
            self.detectAgents = detectAgents
            self.foldersFile = foldersFile
            self.devicesFile = devicesFile
            self.home = home
            self.usageDirectory = usageDirectory
            self.fetchAccountUsage = fetchAccountUsage
        }
    }

    public enum StartError: Error, CustomStringConvertible {
        case listenerFailed(String)
        /// The hosts before this one died too often within a minute
        /// (`HostMarker.deathsThatBreak`): it is not to run until the user
        /// asks. A host that gets this exits with status 0, so that launchd
        /// does not start it again either.
        case keepsDying(Int)

        public var description: String {
            switch self {
            case .listenerFailed(let reason): return "could not listen: \(reason)"
            case .keepsDying(let count):
                return "the host stopped unexpectedly \(count) times within a minute, so it is not started again until AgentTerm is opened and asked to"
            }
        }
    }
}
#endif

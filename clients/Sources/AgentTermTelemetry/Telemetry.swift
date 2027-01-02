import Foundation

/// What AgentTerm may report about how it is used. The list is closed, and
/// every value an event carries is one of a fixed set of words: there is no
/// way to put a folder, a file name, a prompt or anything a terminal showed
/// into an event, because no event takes free text.
public enum TelemetryEvent: Equatable, Sendable {
    /// The app was opened.
    case appOpen
    /// A session was started.
    case sessionStart(agent: Agent)
    /// The phone's pairing screen was shown, with nothing over it.
    case pairingShown
    /// The phone's camera was opened to scan a pairing code.
    case scannerOpened
    /// The Mac's Pair a Device was opened, and whether Tailscale let it show
    /// a code.
    case pairDeviceOpened(tailscale: TailscaleReadiness)
    /// A phone was paired with a Mac.
    case devicePaired
    /// A phone began pairing with a Mac, and how the code reached it.
    case pairingStarted(via: PairingWay)
    /// A pairing did not work out, and why, in one of a fixed set of words.
    case pairingFailed(reason: PairingFailure)
    /// The phone's pairing screen handed on the link to AgentTerm for Mac.
    case macLinkShared
    /// The phone's pairing screen opened Tailscale in the App Store.
    case tailscaleOpened
    /// The host and the app were of different versions.
    case versionMismatch(hostIsOlder: Bool)
    /// AgentTerm Pro was offered on the phone, and what was reached for.
    case proOffered(from: ProPlace)

    /// What brought up the offer of Pro.
    public enum ProPlace: String, Sendable, CaseIterable {
        /// The button over the sessions.
        case header
        /// One computer more than is free. Named as when that was the second.
        case oneMoreComputer = "second_mac"
        /// A page of a web server on a computer, once the free tries are used.
        case webPage = "web_page"
        /// A widget, or the button of Control Center.
        case outside
    }

    /// Whether a Mac could be reached over Tailscale as Pair a Device opened.
    public enum TailscaleReadiness: String, Sendable, CaseIterable {
        case ready
        case notInstalled = "not_installed"
        case signedOut = "signed_out"
        case notConnected = "not_connected"
    }

    /// How a pairing code reached the phone.
    public enum PairingWay: String, Sendable, CaseIterable {
        /// Scanned in the app's own pairing screen.
        case scan
        /// Pasted into the app's own pairing screen.
        case pasted
        /// A link opened from outside the app.
        case link
    }

    /// Why a pairing did not work out.
    public enum PairingFailure: String, Sendable, CaseIterable {
        /// What was scanned or pasted is not an AgentTerm pairing code.
        case notACode = "not_a_code"
        /// The Mac refused the code: it ran out or was used already.
        case expired
        /// The Mac could not be reached.
        case unreachable
        /// The Mac's AgentTerm is from an older release.
        case olderHost = "older_host"
        /// The Mac answered with another error.
        case refused
    }

    public enum Agent: String, Sendable, CaseIterable {
        case claude, codex, agy, copilot, shell

        /// The agent an id names; anything that is not a known agent is a shell.
        public init(id: String?) {
            self = id.flatMap(Agent.init(rawValue:)) ?? .shell
        }
    }

    public var name: String {
        switch self {
        case .appOpen: return "app_open"
        // Not "session_start", which Firebase keeps for itself: it drops an
        // app's event of that name (TEL-7).
        case .sessionStart: return "agent_started"
        case .pairingShown: return "pairing_shown"
        case .scannerOpened: return "scanner_opened"
        case .pairDeviceOpened: return "pair_device_opened"
        case .devicePaired: return "device_paired"
        case .pairingStarted: return "pairing_started"
        case .pairingFailed: return "pairing_failed"
        case .macLinkShared: return "mac_link_shared"
        case .tailscaleOpened: return "tailscale_opened"
        case .versionMismatch: return "version_mismatch"
        case .proOffered: return "pro_offered"
        }
    }

    public var parameters: [String: String] {
        switch self {
        case .appOpen, .devicePaired, .macLinkShared, .tailscaleOpened, .pairingShown, .scannerOpened: return [:]
        case .pairDeviceOpened(let tailscale): return ["tailscale": tailscale.rawValue]
        case .pairingStarted(let way): return ["via": way.rawValue]
        case .pairingFailed(let reason): return ["reason": reason.rawValue]
        case .sessionStart(let agent): return ["agent": agent.rawValue]
        case .versionMismatch(let hostIsOlder): return ["host": hostIsOlder ? "older" : "newer"]
        case .proOffered(let place): return ["from": place.rawValue]
        }
    }
}

/// Where an app was installed from, sent with its events so that App Review's
/// and TestFlight's can be told from those of people who use it.
public enum InstallSource: String, Sendable, CaseIterable {
    case store
    /// TestFlight or App Review.
    case testing
}

/// What the user has allowed. Usage statistics are on until switched off;
/// crash reports are off until the user has said yes.
public struct TelemetrySettings: Equatable, Sendable {
    public var usageStatistics: Bool
    /// Nil until the user has been asked.
    public var crashReports: Bool?

    public init(usageStatistics: Bool = true, crashReports: Bool? = nil) {
        self.usageStatistics = usageStatistics
        self.crashReports = crashReports
    }

    static let usageKey = "telemetry.usageStatistics"
    static let crashKey = "telemetry.crashReports"

    public static func load(from defaults: UserDefaults = .standard) -> TelemetrySettings {
        TelemetrySettings(
            usageStatistics: defaults.object(forKey: usageKey) as? Bool ?? true,
            crashReports: defaults.object(forKey: crashKey) as? Bool
        )
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(usageStatistics, forKey: Self.usageKey)
        if let crashReports { defaults.set(crashReports, forKey: Self.crashKey) } else { defaults.removeObject(forKey: Self.crashKey) }
    }
}

/// Where events and crash reports go. The apps plug in the service; without
/// one, as in a build from source or a development build, nothing is sent.
public protocol TelemetrySink: AnyObject {
    func setUsageStatistics(enabled: Bool)
    func setCrashReports(enabled: Bool)
    func setInstallSource(_ source: InstallSource)
    func record(_ event: TelemetryEvent)
    /// Something went wrong that is worth knowing about but did not end the
    /// app: the host died, for one. `detail` is one of a fixed set of words.
    func recordProblem(_ kind: TelemetryProblem)
}

/// Problems reported next to crashes. Like events, a closed list.
public enum TelemetryProblem: String, Sendable {
    case hostExitedUnexpectedly = "host_exited_unexpectedly"
}

/// The one place the apps report through. It holds the user's choices and
/// passes on only what they allow.
public final class Telemetry: @unchecked Sendable {
    public static let shared = Telemetry()

    private let lock = NSLock()
    private var sink: TelemetrySink?
    private var defaults: UserDefaults = .standard
    private var current = TelemetrySettings()
    /// Where the app came from, until the service is told.
    private var untoldInstallSource: InstallSource?

    public init() {}

    /// Starts reporting through `sink` with the choices saved in `defaults`.
    public func start(sink: TelemetrySink?, defaults: UserDefaults = .standard) {
        lock.lock()
        self.sink = sink
        self.defaults = defaults
        current = TelemetrySettings.load(from: defaults)
        let settings = current
        lock.unlock()
        apply(settings, to: sink)
    }

    /// The variable that has a build without a reporting service show the
    /// first-launch screen all the same (#48), to be looked at and tested:
    /// its value names the preferences the answer is kept in, which are
    /// not the app's own. Nothing is sent: there is no service to send to.
    public static let previewVariable = "AGENTTERM_REPORTING_PREVIEW"

    /// Stands in for a service, and sends nothing.
    private final class NothingSent: TelemetrySink {
        func setUsageStatistics(enabled: Bool) {}
        func setCrashReports(enabled: Bool) {}
        func setInstallSource(_ source: InstallSource) {}
        func record(_ event: TelemetryEvent) {}
        func recordProblem(_ kind: TelemetryProblem) {}
    }

    /// Starts as a build with a service would, with nothing behind it and
    /// preferences of its own. False when the variable is not set.
    public func startPreview(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard let suite = environment[Self.previewVariable], !suite.isEmpty, let defaults = UserDefaults(suiteName: suite) else { return false }
        start(sink: NothingSent(), defaults: defaults)
        return true
    }

    /// True when a service is plugged in: only then is there anything to ask
    /// the user about.
    public var isAvailable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return sink != nil
    }

    public var settings: TelemetrySettings {
        get {
            lock.lock()
            defer { lock.unlock() }
            return current
        }
        set {
            lock.lock()
            current = newValue
            newValue.save(to: defaults)
            let sink = sink
            lock.unlock()
            apply(newValue, to: sink)
        }
    }

    /// True when the user has not answered the first-launch screen yet
    /// (#48) and there is a service to send anything to. Until it is
    /// answered nothing is sent, of either kind: what is saved for crash
    /// reports is what says it was answered.
    public var shouldAskAboutCrashReports: Bool { isAvailable && settings.crashReports == nil }

    /// Where the app came from, once that is known. Told to the service only
    /// while usage statistics are allowed.
    public func setInstallSource(_ source: InstallSource) {
        lock.lock()
        untoldInstallSource = source
        let settings = current
        let sink = sink
        lock.unlock()
        apply(settings, to: sink)
    }

    public func record(_ event: TelemetryEvent) {
        lock.lock()
        let sink = current.usageStatistics && current.crashReports != nil ? sink : nil
        lock.unlock()
        sink?.record(event)
    }

    public func recordProblem(_ kind: TelemetryProblem) {
        lock.lock()
        let sink = current.crashReports == true ? sink : nil
        lock.unlock()
        sink?.recordProblem(kind)
    }

    private func apply(_ settings: TelemetrySettings, to sink: TelemetrySink?) {
        // Not before the first-launch screen was answered, on as its switch may be.
        let usage = settings.usageStatistics && settings.crashReports != nil
        sink?.setUsageStatistics(enabled: usage)
        lock.lock()
        let source = usage && sink != nil ? untoldInstallSource : nil
        if source != nil { untoldInstallSource = nil }
        lock.unlock()
        if let source { sink?.setInstallSource(source) }
        sink?.setCrashReports(enabled: settings.crashReports == true)
    }
}

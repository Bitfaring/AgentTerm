import AppKit

/// Whether Tailscale on this Mac is ready for remote work, and how to get it there: the pairing
/// windows guide the user through it as v1 does (owner, 2026-12-19). The service finds the address
/// itself (DESIGN section 9); this only explains what is missing.
enum TailscaleState: Equatable, Sendable {
    case notInstalled
    /// Installed, but nobody is signed in.
    case needsLogin
    /// Signed in, but switched off or still starting.
    case notConnected
    /// Connected; `name` is this Mac's name on the tailnet.
    case ready(name: String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    private static let appIdentifiers = ["io.tailscale.ipn.macos", "io.tailscale.ipn.macsys"]
    private static let cliCandidates = [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale",
        "/usr/local/bin/tailscale",
    ]
    static let downloadURL = URL(string: "https://tailscale.com/download/mac")
    /// Long enough for a Tailscale that is starting; short enough that the window never hangs on it.
    private static let timeout: TimeInterval = 4

    /// Asks Tailscale; it runs its command line tool, so call it off the main thread.
    static func check() -> TailscaleState {
        let appURL = appIdentifiers.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .first
        let cli = cliCandidates.first(where: FileManager.default.isExecutableFile(atPath:))
        guard appURL != nil || cli != nil else { return .notInstalled }
        guard let cli, let json = status(cli: cli) else { return .notConnected }
        switch json["BackendState"] as? String {
        case "Running":
            let dnsName = (json["Self"] as? [String: Any])?["DNSName"] as? String ?? ""
            let name = dnsName.hasSuffix(".") ? String(dnsName.dropLast()) : dnsName
            let address = (json["TailscaleIPs"] as? [String])?.first ?? ""
            return .ready(name: name.isEmpty ? address : name)
        case "NeedsLogin", "NoState": return .needsLogin
        default: return .notConnected
        }
    }

    /// `tailscale status --json`, or nil when it does not answer in time.
    private static func status(cli: String) -> [String: Any]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["status", "--json"]
        // The Mac app's program acts as the command line tool only when told so outside a terminal.
        process.environment = ProcessInfo.processInfo.environment.merging(["TAILSCALE_BE_CLI": "1"]) { $1 }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            NSLog("AgentTerm: could not run \(cli): \(error)")
            return nil
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            process.terminate()
            NSLog("AgentTerm: tailscale status did not answer in \(Int(timeout)) s")
            return nil
        }
        // `status` exits non-zero when signed out, with its JSON still on stdout.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Opens the Tailscale app, or its download page when it is not installed.
    @MainActor
    static func openApp() {
        if let url = appIdentifiers.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) })
            .first
        {
            NSWorkspace.shared.open(url)
        } else if let downloadURL {
            NSWorkspace.shared.open(downloadURL)
        }
    }

    var title: String {
        switch self {
        case .notInstalled: String(localized: "Tailscale is not installed on this Mac")
        case .needsLogin: String(localized: "Sign in to Tailscale on this Mac")
        case .notConnected, .ready: String(localized: "Tailscale is not connected on this Mac")
        }
    }

    /// What to do, in order; `other` names the device on the other end.
    func steps(other: String) -> [String] {
        let elsewhere = String(localized: "Install Tailscale on \(other) too and sign in to the same account.")
        switch self {
        case .notInstalled:
            return [
                String(localized: "Install Tailscale on this Mac."), String(localized: "Open it and sign in."),
                elsewhere,
            ]
        case .needsLogin:
            return [String(localized: "Open Tailscale on this Mac and sign in."), elsewhere]
        case .notConnected, .ready:
            return [String(localized: "Open Tailscale on this Mac and choose Connect."), elsewhere]
        }
    }
}

/// The guide shown while Tailscale is not ready: what is missing, the steps, and the buttons to fix
/// it. It checks again by itself every few seconds while on screen, so it goes away once fixed.
@MainActor
final class TailscaleGuide: NSStackView {
    /// Called on the main thread whenever a check ends.
    var onChange: ((TailscaleState) -> Void)?
    private(set) var state: TailscaleState?

    private static let recheckInterval: TimeInterval = 3
    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let steps = NSStackView()
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let progress = NSProgressIndicator()
    private let other: String
    private let width: CGFloat
    private var timer: Timer?
    private var isChecking = false

    /// `other` names the device on the other end, as the steps say it.
    init(width: CGFloat, other: String) {
        self.width = width
        self.other = other
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .centerX
        spacing = 12
        icon.symbolConfiguration = .init(pointSize: 32, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        let why = NSTextField(
            wrappingLabelWithString: String(
                localized:
                    "AgentTerm reaches other devices over Tailscale, a private network between your own devices. This goes on by itself once Tailscale is ready."
            ))
        why.font = .systemFont(ofSize: 12)
        why.textColor = .secondaryLabelColor
        why.alignment = .center
        steps.orientation = .vertical
        steps.alignment = .leading
        steps.spacing = 8
        primary.target = self
        primary.action = #selector(primaryClicked)
        primary.bezelColor = .controlAccentColor
        primary.keyEquivalent = "\r"
        let again = NSButton(title: String(localized: "Check Again"), target: self, action: #selector(checkNow))
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        setViews([icon, titleLabel, why, steps, NSStackView(views: [primary, again, progress])], in: .top)
        for view in [why, steps] { view.widthAnchor.constraint(equalToConstant: width).isActive = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Checks now and every few seconds until `stop`.
    func start() {
        checkNow()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.recheckInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkNow() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    @objc func checkNow() {
        guard !isChecking else { return }
        isChecking = true
        progress.startAnimation(nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = TailscaleState.check()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.isChecking = false
                    self.progress.stopAnimation(nil)
                    self.show(result)
                }
            }
        }
    }

    private func show(_ result: TailscaleState) {
        let changed = state != result
        state = result
        if changed {
            icon.image = NSImage(
                systemSymbolName: result == .notInstalled ? "arrow.down.circle" : "network.slash",
                accessibilityDescription: nil)
            titleLabel.stringValue = result.title
            steps.setViews(
                result.steps(other: other).enumerated().map { stepRow($0.offset + 1, $0.element) }, in: .top)
            primary.title =
                result == .notInstalled ? String(localized: "Get Tailscale") : String(localized: "Open Tailscale")
        }
        onChange?(result)
    }

    private func stepRow(_ number: Int, _ text: String) -> NSView {
        let badge = NSTextField(labelWithString: "\(number)")
        badge.font = .systemFont(ofSize: 11, weight: .bold)
        badge.textColor = .controlAccentColor
        badge.alignment = .center
        badge.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let words = NSTextField(wrappingLabelWithString: text)
        words.font = .systemFont(ofSize: 12)
        words.widthAnchor.constraint(equalToConstant: width - 28).isActive = true
        let row = NSStackView(views: [badge, words])
        row.alignment = .firstBaseline
        row.spacing = 10
        return row
    }

    @objc private func primaryClicked() {
        TailscaleState.openApp()
    }
}

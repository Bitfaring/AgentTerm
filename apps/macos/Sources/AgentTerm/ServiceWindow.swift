import AppKit

/// The Background Service window: whether `agenttermd` runs, whether it starts at login, what it
/// holds, and a way to restart it (DESIGN section 2, D4).
@MainActor
final class ServiceWindowController: NSWindowController {
    static let shared = ServiceWindowController()

    private static let width: CGFloat = 440
    private static let inset: CGFloat = 24
    private static let refreshInterval: TimeInterval = 2

    private let statusValue = NSTextField(labelWithString: "")
    private let loginValue = NSTextField(labelWithString: "")
    private let tabsValue = NSTextField(labelWithString: "")
    private let devicesValue = NSTextField(labelWithString: "")
    private let remoteValue = NSTextField(labelWithString: "")
    private let restartButton = NSButton(title: "", target: nil, action: nil)
    private let restartingIndicator = NSProgressIndicator()
    private var clock: Timer?
    /// Restarting until the service answers again, or this time passes.
    private var restartDeadline: Date?
    /// The process that was asked to stop: restarting is over once another one answers.
    private var restartedProcess: pid_t?
    private static let restartWait: TimeInterval = 10

    private var connection: RemoteConnection? { LocalService.shared.connection }

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 300),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = String(localized: "Background Service")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        build()
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clock?.invalidate()
                self?.clock = nil
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        NSApp.activate()
        reload()
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    // MARK: - Layout

    private func build() {
        let title = NSTextField(labelWithString: String(localized: "Background Service"))
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        let about = NSTextField(
            wrappingLabelWithString: String(
                localized:
                    "agenttermd holds this Mac's tabs and their programs, so they keep running while AgentTerm is closed, and lets paired devices in."
            ))
        about.font = .systemFont(ofSize: 12)
        about.textColor = .secondaryLabelColor

        for value in [statusValue, loginValue, tabsValue, devicesValue, remoteValue] {
            value.font = .systemFont(ofSize: 13)
            value.isSelectable = true
        }
        let valueWidth = Self.width - 2 * Self.inset - 140
        for value in [statusValue, loginValue, devicesValue, remoteValue] {
            value.lineBreakMode = .byTruncatingTail
            value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        let grid = NSGridView(views: [
            [Self.name("Status:"), statusValue],
            [Self.name("Starts at login:"), loginValue],
            [Self.name("Tabs:"), tabsValue],
            [Self.name("Devices connected:"), devicesValue],
            [Self.name("Remote access:"), remoteValue],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.column(at: 1).width = valueWidth

        let logButton = NSButton(
            title: String(localized: "Show Log"), target: self, action: #selector(showLog(_:)))
        restartButton.target = self
        restartButton.action = #selector(restart(_:))
        restartButton.bezelColor = .systemRed
        restartingIndicator.style = .spinning
        restartingIndicator.controlSize = .small
        restartingIndicator.isDisplayedWhenStopped = false
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [logButton, spacer, restartingIndicator, restartButton])
        buttons.spacing = 8

        let stack = NSStackView(views: [title, about, grid, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.setCustomSpacing(8, after: title)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: Self.inset, bottom: 20, right: Self.inset)
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        stack.translatesAutoresizingMaskIntoConstraints = false
        about.preferredMaxLayoutWidth = Self.width - 2 * Self.inset
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: Self.width),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * Self.inset),
        ])
        window?.contentView = content
        // As tall as what it shows: a taller window would spread the grid's rows apart.
        content.layoutSubtreeIfNeeded()
        window?.setContentSize(content.fittingSize)
    }

    private static func name(_ text: String.LocalizationValue) -> NSTextField {
        let label = NSTextField(labelWithString: String(localized: text))
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        return label
    }

    // MARK: - State

    private func reload() {
        let state = LocalService.shared.state
        let isConnected = connection?.status == .connected
        if let deadline = restartDeadline,
            (isConnected && state.processID != nil && state.processID != restartedProcess) || Date() > deadline
        {
            restartDeadline = nil
        }
        let isRestarting = restartDeadline != nil

        let color: NSColor
        if isRestarting {
            color = .systemOrange
            statusValue.stringValue = String(localized: "Restarting…")
        } else if let pid = state.processID {
            color = isConnected ? .systemGreen : .systemOrange
            var words = String(localized: "Running · process \(String(pid))")
            if let started = state.startedAt { words += " · " + Self.since(started) }
            if !isConnected { words += " · " + String(localized: "not answering") }
            statusValue.stringValue = words
        } else if connection == nil {
            color = .systemGray
            statusValue.stringValue = String(localized: "Not used: tabs run in the app")
        } else {
            color = isConnected ? .systemGreen : .systemRed
            statusValue.stringValue =
                isConnected ? String(localized: "Running") : String(localized: "Not running")
        }
        // The dot is text, so it sits on the row's baseline like the other values.
        let shown = NSMutableAttributedString(
            string: "● ", attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: 11)])
        shown.append(
            NSAttributedString(
                string: statusValue.stringValue,
                attributes: [.foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 13)]))
        statusValue.attributedStringValue = shown

        if state.agentPath.isEmpty {
            loginValue.stringValue = String(localized: "No: a development build starts it with the app")
        } else if state.startsAtLogin {
            loginValue.stringValue = String(localized: "Yes, and again if it stops (LaunchAgent)")
        } else {
            loginValue.stringValue = String(localized: "No: restarting it sets that up again")
        }
        loginValue.toolTip = state.agentPath.isEmpty ? nil : state.agentPath

        let tabs = isConnected ? connection?.tabs.count ?? 0 : 0
        tabsValue.stringValue = isConnected ? "\(tabs)" : "–"
        let service = connection?.service ?? RemoteConnection.Service()
        let connected = (connection?.devices ?? []).filter(\.isConnected).map(\.name)
        devicesValue.stringValue =
            !isConnected ? "–" : connected.isEmpty ? "\(service.clients)" : connected.joined(separator: ", ")
        switch (isConnected, service.remote) {
        case (false, _): remoteValue.stringValue = "–"
        case (true, .on): remoteValue.stringValue = String(localized: "On at \(service.address)")
        case (true, .failed):
            remoteValue.stringValue =
                service.words.isEmpty ? String(localized: "Failed") : String(localized: "Failed: \(service.words)")
        case (true, .off): remoteValue.stringValue = String(localized: "Off")
        }

        restartButton.title =
            state.processID == nil && !isConnected
            ? String(localized: "Start Service") : String(localized: "Restart Service…")
        restartButton.isEnabled = LocalService.shared.canRestart && !isRestarting
        if isRestarting { restartingIndicator.startAnimation(nil) } else { restartingIndicator.stopAnimation(nil) }
    }

    private static func since(_ date: Date) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.maximumUnitCount = 2
        let elapsed = max(60, Date().timeIntervalSince(date))
        let words = formatter.string(from: elapsed) ?? ""
        return String(localized: "for \(words)")
    }

    // MARK: - Actions

    @objc private func showLog(_ sender: Any?) {
        let log = URL(fileURLWithPath: LocalService.shared.state.logPath)
        if FileManager.default.fileExists(atPath: log.path) {
            NSWorkspace.shared.activateFileViewerSelecting([log])
        } else {
            NSWorkspace.shared.open(log.deletingLastPathComponent())
        }
    }

    @objc private func restart(_ sender: Any?) {
        let isRunning = LocalService.shared.state.processID != nil || connection?.status == .connected
        guard isRunning else {
            begin()
            return
        }
        let tabs = connection?.tabs.count ?? 0
        let alert = NSAlert()
        alert.messageText = String(localized: "Restart the background service?")
        alert.informativeText =
            tabs == 0
            ? String(localized: "Connected devices are disconnected and connect again by themselves.")
            : tabs == 1
                ? String(
                    localized:
                        "The tab ends, with its programs, and connected devices are disconnected. AgentTerm opens a new tab when the service is back."
                )
                : String(
                    localized:
                        "All \(tabs) tabs end, with their programs, and connected devices are disconnected. AgentTerm opens a new tab when the service is back."
                )
        alert.addButton(withTitle: String(localized: "Restart")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated { self?.begin() }
        }
    }

    private func begin() {
        restartedProcess = LocalService.shared.state.processID
        restartDeadline = Date().addingTimeInterval(Self.restartWait)
        reload()
        // After the window shows "Restarting…": launchctl waits for the old process to stop.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                LocalService.shared.restart()
                self.reload()
            }
        }
    }
}

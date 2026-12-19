import AppKit
import CAtFFI
import CoreImage

/// This Mac as a host for remote devices (DESIGN section 9): off until the user turns it on, and
/// then only on the Tailscale address. One copy of the app hosts; another one says so.
@MainActor
final class RemoteHost {
    static let shared = RemoteHost()
    /// The state, the devices or the connected clients changed.
    static let didChange = Notification.Name("AgentTerm.remoteDidChange")

    enum State: Equatable {
        case off
        case starting
        case on(address: String)
        case failed(String)
    }

    struct Device {
        let name: String
        let kind: String
        let id: String
        let lastSeen: Date
    }

    private(set) var state = State.off
    /// Asks the app for a new tab; set by the app delegate.
    var onOpenTab: (() -> Void)?

    private var host: OpaquePointer?
    private var views: [UInt64: WeakView] = [:]
    private var nextID: UInt64 = 1
    private let defaults = UserDefaults.standard
    private static let enabledKey = "remoteEnabled"

    private struct WeakView {
        weak var view: TerminalView?
    }

    /// A release build and a development build keep separate folders and ports, so both can host
    /// at once (DESIGN section 9, principle 7).
    private static let isBundled = Bundle.main.bundleIdentifier != nil
    private static let port: UInt16 = isBundled ? 7720 : 7721
    private static var folder: URL {
        let name = Bundle.main.bundleIdentifier ?? "dev.agentterm.AgentTerm2.unbundled"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name, isDirectory: true)
            .appendingPathComponent("remote", isDirectory: true)
    }

    var isEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        set {
            defaults.set(newValue, forKey: Self.enabledKey)
            newValue ? start() : stop()
        }
    }

    /// Starts the host if the user turned it on. Never while measuring: the measurements are of
    /// the terminal alone.
    func startIfEnabled() {
        if isEnabled, !Perf.isEnabled { start() }
    }

    private func start() {
        guard host == nil, state != .starting else { return }
        state = .starting
        changed()
        let folder = Self.folder.path
        let name = Host.current().localizedName ?? "Mac"
        let port = Self.port
        // Finding the Tailscale address runs Tailscale's command: not on the main thread.
        Thread.detachNewThread {
            var status: Int32 = 0
            let started = at_host_start(folder, name, port, hostCallbacks(), &status)
            let address = started.map { takeString(at_host_address($0)) } ?? ""
            let pointer = started.map { UInt(bitPattern: $0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    RemoteHost.shared.finishStart(pointer.flatMap { OpaquePointer(bitPattern: $0) }, address, status)
                }
            }
        }
    }

    private func finishStart(_ started: OpaquePointer?, _ address: String, _ status: Int32) {
        guard let started else {
            state = .failed(Self.describe(status))
            changed()
            return
        }
        if !isEnabled {
            at_host_free(started)
            state = .off
            changed()
            return
        }
        host = started
        state = .on(address: address)
        for (id, entry) in views {
            if let session = entry.view?.sessionPointer { at_host_add_session(started, session, id) }
        }
        changed()
    }

    private static func describe(_ status: Int32) -> String {
        switch status {
        case AT_HOST_BUSY: String(localized: "Another copy of AgentTerm is the host on this Mac.")
        case AT_HOST_NO_TAILSCALE: String(localized: "Tailscale is not connected.")
        case AT_HOST_PORT_TAKEN: String(localized: "Port \(port) is used by another program.")
        default: String(localized: "The host could not start.")
        }
    }

    private func stop() {
        if let host {
            at_host_free(host)
            self.host = nil
        }
        state = .off
        changed()
    }

    func changed() {
        NotificationCenter.default.post(name: RemoteHost.didChange, object: self)
    }

    // MARK: - Sessions

    /// Gives a terminal its number for clients and lets them reach it while the host runs.
    func register(_ view: TerminalView) -> UInt64 {
        let id = nextID
        nextID += 1
        views[id] = WeakView(view: view)
        if let host, let session = view.sessionPointer { at_host_add_session(host, session, id) }
        return id
    }

    func unregister(_ id: UInt64) {
        views[id] = nil
        if let host { at_host_remove_session(host, id) }
    }

    /// The window was typed in. Returns true when a device had the grid, which the window then
    /// takes back.
    func localTyped(_ id: UInt64) -> Bool {
        guard let host, at_host_is_driven_remotely(host, id) else { return false }
        at_host_local_took_control(host, id)
        return true
    }

    func isDrivenRemotely(_ id: UInt64) -> Bool {
        guard let host else { return false }
        return at_host_is_driven_remotely(host, id)
    }

    fileprivate func driverChanged(_ id: UInt64) {
        views[id]?.view?.remoteDriverChanged()
    }

    fileprivate func closeTab(_ id: UInt64) {
        views[id]?.view?.window?.close()
    }

    // MARK: - Pairing and devices

    /// Opens pairing; the link a device scans, or nil when the host is off.
    func startPairing() -> (code: String, link: String)? {
        guard let host, case .on(let address) = state else { return nil }
        var code = AtString(ptr: nil, len: 0)
        guard at_host_start_pairing(host, &code) else { return nil }
        let text = takeString(code)
        let hostID = takeString(at_host_id(host))
        var link = URLComponents()
        link.scheme = "agentterm2"
        link.host = "pair"
        link.queryItems = [
            URLQueryItem(name: "address", value: address),
            URLQueryItem(name: "code", value: text),
            URLQueryItem(name: "id", value: hostID),
            URLQueryItem(name: "name", value: Host.current().localizedName ?? "Mac"),
        ]
        return (text, link.string ?? "")
    }

    func stopPairing() {
        if let host { at_host_stop_pairing(host) }
    }

    var clientCount: Int {
        guard let host else { return 0 }
        return at_host_client_count(host)
    }

    var devices: [Device] {
        guard let host else { return [] }
        var list: [Device] = []
        var index = 0
        var device = AtDevice()
        while at_host_device(host, index, &device) {
            list.append(
                Device(
                    name: takeString(device.name), kind: takeString(device.kind), id: takeString(device.id),
                    lastSeen: Date(timeIntervalSince1970: TimeInterval(device.last_seen))))
            index += 1
        }
        return list
    }

    func removeDevice(_ id: String) {
        guard let host else { return }
        _ = at_host_remove_device(host, id)
        changed()
    }

    /// A QR code of `text`, `side` points wide, sharp at any scale.
    static func qrCode(_ text: String, side: CGFloat) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scale = (side * 2) / output.extent.width
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let representation = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: NSSize(width: side, height: side))
        image.addRepresentation(representation)
        return image
    }
}

/// Copies a string the core made, and gives it back.
private func takeString(_ string: AtString) -> String {
    guard let pointer = string.ptr else { return "" }
    let text = String(decoding: UnsafeBufferPointer(start: pointer, count: string.len), as: UTF8.self)
    at_string_free(string)
    return text
}

/// The host calls these on its connection threads: each moves to the main thread.
private func hostCallbacks() -> AtHostCallbacks {
    AtHostCallbacks(
        userdata: nil,
        open_tab: { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { RemoteHost.shared.onOpenTab?() } }
        },
        close_tab: { _, id in
            DispatchQueue.main.async { MainActor.assumeIsolated { RemoteHost.shared.closeTab(id) } }
        },
        devices_changed: { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { RemoteHost.shared.changed() } }
        },
        driver_changed: { _, id in
            DispatchQueue.main.async { MainActor.assumeIsolated { RemoteHost.shared.driverChanged(id) } }
        })
}

/// Remote access: the switch, pairing a device, the paired devices.
@MainActor
final class RemoteWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = RemoteWindowController()

    private let enabledBox = NSButton(
        checkboxWithTitle: String(localized: "Let devices on my tailnet use this Mac's terminals"), target: nil,
        action: nil)
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let pairButton = NSButton(title: String(localized: "Pair a Device…"), target: nil, action: nil)
    private let table = NSTableView()
    private let removeButton = NSButton(title: String(localized: "Remove"), target: nil, action: nil)
    private let pairingView = NSStackView()
    private let qrView = NSImageView()
    private let codeLabel = NSTextField(labelWithString: "")
    private let expiryLabel = NSTextField(labelWithString: "")
    /// The pairing link, for a device without a camera: pasted into its Connect window.
    private var pairingLink = ""
    private let copyButton = NSButton(title: String(localized: "Copy Pairing Link"), target: nil, action: nil)
    private var devices: [RemoteHost.Device] = []
    private var observer: NSObjectProtocol?
    private var pairingExpiry: Date?
    private var pairingTimer: Timer?
    private var devicesWhenPairingStarted = 0
    private static let pairingLifetime: TimeInterval = 5 * 60

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 440),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = String(localized: "Remote Devices")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        build()
        observer = NotificationCenter.default.addObserver(
            forName: RemoteHost.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.endPairing() } }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        reload()
        window?.center()
        showWindow(nil)
    }

    /// Shows the window with a pairing code already up, as the titlebar's pair button asks.
    func showPairing() {
        show()
        // Pairing needs the host on: turned on here, the code comes once it has started.
        pairsWhenOn = true
        if !RemoteHost.shared.isEnabled { RemoteHost.shared.isEnabled = true }
        pairIfAsked()
    }

    private var pairsWhenOn = false

    private func pairIfAsked() {
        guard pairsWhenOn else { return }
        switch RemoteHost.shared.state {
        case .on:
            pairsWhenOn = false
            pairClicked()
        case .failed, .off:
            pairsWhenOn = false
        case .starting:
            break
        }
    }

    private func build() {
        enabledBox.target = self
        enabledBox.action = #selector(enabledToggled)
        pairButton.target = self
        pairButton.action = #selector(pairClicked)
        removeButton.target = self
        removeButton.action = #selector(removeClicked)
        statusLabel.textColor = .secondaryLabelColor

        for (identifier, title, width) in [
            ("name", String(localized: "Device"), 200.0), ("kind", String(localized: "Kind"), 80.0),
            ("seen", String(localized: "Last connected"), 140.0),
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 150).isActive = true

        qrView.imageScaling = .scaleProportionallyUpOrDown
        qrView.widthAnchor.constraint(equalToConstant: 180).isActive = true
        qrView.heightAnchor.constraint(equalToConstant: 180).isActive = true
        codeLabel.font = .monospacedDigitSystemFont(ofSize: 28, weight: .medium)
        codeLabel.isSelectable = true
        expiryLabel.textColor = .secondaryLabelColor
        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelPairing))
        let scanHint = NSTextField(
            wrappingLabelWithString: String(
                localized:
                    "Scan with AgentTerm on the device, paste the link there, or type the code. It works once, for five minutes."
            ))
        scanHint.preferredMaxLayoutWidth = 230
        scanHint.widthAnchor.constraint(equalToConstant: 230).isActive = true
        copyButton.target = self
        copyButton.action = #selector(copyLink)
        let buttons = NSStackView(views: [copyButton, cancel])
        let codeColumn = NSStackView(views: [scanHint, codeLabel, expiryLabel, buttons])
        codeColumn.orientation = .vertical
        codeColumn.alignment = .leading
        pairingView.setViews([qrView, codeColumn], in: .leading)
        pairingView.spacing = 16
        pairingView.isHidden = true

        let deviceButtons = NSStackView(views: [pairButton, removeButton])
        let stack = NSStackView(views: [
            enabledBox, statusLabel, pairingView,
            NSTextField(labelWithString: String(localized: "Paired devices:")), scroll, deviceButtons,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        window?.contentView = stack
    }

    private func reload() {
        pairIfAsked()
        let remote = RemoteHost.shared
        enabledBox.state = remote.isEnabled ? .on : .off
        switch remote.state {
        case .off:
            statusLabel.stringValue = String(localized: "Off.")
        case .starting:
            statusLabel.stringValue = String(localized: "Starting…")
        case .on(let address):
            let count = remote.clientCount
            statusLabel.stringValue = String(localized: "On at \(address) (Tailscale). Connected now: \(count).")
        case .failed(let reason):
            statusLabel.stringValue = reason
        }
        let isOn = if case .on = remote.state { true } else { false }
        pairButton.isEnabled = isOn && pairingExpiry == nil
        devices = remote.devices
        table.reloadData()
        removeButton.isEnabled = isOn && table.selectedRow >= 0
        if pairingExpiry != nil, devices.count > devicesWhenPairingStarted || !isOn {
            endPairing()
        }
        fitWindow()
    }

    /// The window takes the height of what it shows, keeping its top edge where it is.
    private func fitWindow() {
        guard let window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: content.fittingSize))
        frame.size.width = window.frame.width
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true)
    }

    @objc private func enabledToggled() {
        if enabledBox.state == .off { endPairing() }
        RemoteHost.shared.isEnabled = enabledBox.state == .on
        reload()
    }

    @objc private func pairClicked() {
        guard let pairing = RemoteHost.shared.startPairing() else { return }
        devicesWhenPairingStarted = devices.count
        qrView.image = RemoteHost.qrCode(pairing.link, side: 180)
        codeLabel.stringValue = pairing.code
        pairingLink = pairing.link
        copyButton.title = String(localized: "Copy Pairing Link")
        pairingExpiry = Date().addingTimeInterval(Self.pairingLifetime)
        pairingView.isHidden = false
        updateExpiry()
        // Counts down only while the pairing screen is open.
        pairingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateExpiry() }
        }
        reload()
    }

    private func updateExpiry() {
        guard let pairingExpiry else { return }
        let left = Int(pairingExpiry.timeIntervalSinceNow.rounded(.up))
        if left <= 0 {
            endPairing()
            return
        }
        expiryLabel.stringValue = String(localized: "Expires in \(left / 60):\(String(format: "%02d", left % 60))")
    }

    @objc private func cancelPairing() { endPairing() }

    @objc private func copyLink() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(pairingLink, forType: .string)
        copyButton.title = String(localized: "Copied")
    }

    /// Pairing closes with its screen (DESIGN section 9).
    private func endPairing() {
        guard pairingExpiry != nil else { return }
        RemoteHost.shared.stopPairing()
        pairingTimer?.invalidate()
        pairingTimer = nil
        pairingExpiry = nil
        pairingView.isHidden = true
        qrView.image = nil
        pairingLink = ""
        reload()
    }

    @objc private func removeClicked() {
        let row = table.selectedRow
        guard devices.indices.contains(row) else { return }
        RemoteHost.shared.removeDevice(devices[row].id)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { devices.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let device = devices[row]
        let text: String
        switch tableColumn?.identifier.rawValue {
        case "name": text = device.name
        case "kind": text = device.kind
        default: text = device.lastSeen.formatted(date: .abbreviated, time: .shortened)
        }
        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let isOn = if case .on = RemoteHost.shared.state { true } else { false }
        removeButton.isEnabled = isOn && table.selectedRow >= 0
    }
}

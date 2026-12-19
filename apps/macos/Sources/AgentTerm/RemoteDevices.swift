import AppKit
import CoreImage

/// The link a device scans or pastes to pair with this Mac.
@MainActor
enum PairingLink {
    static func make(address: String, code: String, hostID: String) -> String {
        var link = URLComponents()
        link.scheme = "agentterm"
        link.host = "pair"
        link.queryItems = [
            URLQueryItem(name: "address", value: address),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "id", value: hostID),
            URLQueryItem(name: "name", value: Host.current().localizedName ?? "Mac"),
        ]
        return link.string ?? ""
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

/// Remote access, as the service does it (DESIGN section 9): the switch, pairing a device, the
/// paired devices. Pairing and the switch live in the service, so they hold with the app closed.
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
    private var devices: [RemoteConnection.Device] = []
    private var observer: NSObjectProtocol?
    private var pairingExpiry: Date?
    private var pairingTimer: Timer?
    private var devicesWhenPairingStarted = 0
    /// Pairing was asked for here, and its code is not up yet.
    private var isWaitingForCode = false
    private var service: RemoteConnection? { LocalService.shared.connection }

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 440),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = String(localized: "Remote Devices")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        build()
        observer = NotificationCenter.default.addObserver(
            forName: RemoteConnection.didChange, object: LocalService.shared.connection, queue: .main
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
    /// Pairing needs remote access on: it is turned on first.
    func showPairing() {
        show()
        if service?.service.remote != .on { service?.setRemote(true) }
        pairClicked()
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
        let state = service?.service ?? RemoteConnection.Service()
        let isConnected = service?.status == .connected
        enabledBox.isEnabled = isConnected
        enabledBox.state = state.remote == .off ? .off : .on
        if !isConnected {
            statusLabel.stringValue =
                service == nil
                ? String(localized: "The background service is not installed with this copy of AgentTerm.")
                : String(localized: "Waiting for the background service…")
        } else {
            switch state.remote {
            case .off:
                statusLabel.stringValue = String(localized: "Off.")
            case .on:
                statusLabel.stringValue = String(
                    localized: "On at \(state.address) (Tailscale). Connected now: \(state.clients).")
            case .failed:
                statusLabel.stringValue = state.words.isEmpty ? String(localized: "Could not start.") : state.words
            }
        }
        let isOn = isConnected && state.remote == .on
        devices = service?.devices ?? []
        table.reloadData()
        removeButton.isEnabled = isOn && table.selectedRow >= 0
        if !state.pairingCode.isEmpty, isOn {
            if isWaitingForCode || pairingExpiry != nil { showCode(state) }
        } else if pairingExpiry != nil {
            // Pairing closed in the service: used, expired, or remote access turned off.
            closePairingView()
        }
        if pairingExpiry != nil, devices.count > devicesWhenPairingStarted { endPairing() }
        pairButton.isEnabled = isOn && pairingExpiry == nil && !isWaitingForCode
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
        service?.setRemote(enabledBox.state == .on)
    }

    @objc private func pairClicked() {
        guard let service else { return }
        devicesWhenPairingStarted = devices.count
        isWaitingForCode = true
        service.startPairing()
    }

    /// The service's code is up: shown with its QR code until it is used or expires.
    private func showCode(_ state: RemoteConnection.Service) {
        isWaitingForCode = false
        guard codeLabel.stringValue != state.pairingCode || pairingExpiry == nil else {
            pairingExpiry = state.pairingExpires
            return
        }
        let link = PairingLink.make(address: state.address, code: state.pairingCode, hostID: service?.hostID ?? "")
        qrView.image = PairingLink.qrCode(link, side: 180)
        codeLabel.stringValue = state.pairingCode
        pairingLink = link
        copyButton.title = String(localized: "Copy Pairing Link")
        pairingExpiry = state.pairingExpires
        pairingView.isHidden = false
        updateExpiry()
        // Counts down only while the pairing screen is open.
        pairingTimer?.invalidate()
        pairingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateExpiry() }
        }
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
        isWaitingForCode = false
        guard pairingExpiry != nil else { return }
        service?.stopPairing()
        closePairingView()
    }

    private func closePairingView() {
        pairingTimer?.invalidate()
        pairingTimer = nil
        pairingExpiry = nil
        pairingView.isHidden = true
        qrView.image = nil
        codeLabel.stringValue = ""
        pairingLink = ""
        reload()
    }

    @objc private func removeClicked() {
        let row = table.selectedRow
        guard devices.indices.contains(row) else { return }
        service?.removeDevice(devices[row].id)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { devices.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let device = devices[row]
        let text: String
        switch tableColumn?.identifier.rawValue {
        case "name": text = device.name
        case "kind": text = device.kind
        default: text = device.lastSeen?.formatted(date: .abbreviated, time: .shortened) ?? "—"
        }
        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        removeButton.isEnabled = service?.service.remote == .on && table.selectedRow >= 0
    }
}

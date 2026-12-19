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

/// Pairs a device with this Mac and lists the devices already paired, as v1's Pair Device sheet
/// (owner, 2026-12-19): a phone scans the QR code, another computer pastes the link under it; no
/// code is typed. The code renews itself while the window is open and stops working when it closes
/// (DESIGN section 9). Pairing needs remote access: opening the window turns it on, and it stays on
/// with no switch (owner, 2026-12-19); a device without a pairing has no way in.
@MainActor
final class RemoteWindowController: NSWindowController {
    static let shared = RemoteWindowController()

    private static let width: CGFloat = 400
    private static let inset: CGFloat = 28
    private static let qrSide: CGFloat = 220
    private var columnWidth: CGFloat { Self.width - Self.inset * 2 }

    private let problemLabel = RemoteWindowController.label("", size: 12)
    // The code.
    private let codeView = NSStackView()
    private let qrView = NSImageView()
    private let expiryLabel = RemoteWindowController.label("", size: 12, weight: .medium)
    private let addressLabel = RemoteWindowController.label("", size: 11.5)
    private let copyButton = NSButton(title: String(localized: "Copy Pairing Link"), target: nil, action: nil)
    private let waitingView = NSProgressIndicator()
    // A device that just paired.
    private let pairedView = NSStackView()
    private let pairedTitle = NSTextField(labelWithString: "")
    // The devices.
    private let devicesHeader = RemoteWindowController.label("", size: 10.5, weight: .semibold)
    private let devicesList = NSStackView()
    private lazy var tailscale = TailscaleGuide(
        width: columnWidth, other: String(localized: "the iPhone or the other computer"))

    private var devices: [RemoteConnection.Device] = []
    private var shownDevices: [RemoteConnection.Device]?
    private var pairingLink = ""
    private var pairingExpiry: Date?
    private var clock: Timer?
    /// The devices before this code went up: one more means it was used.
    private var devicesBeforePairing: Set<String>?
    /// A code was asked for and has not come yet.
    private var isRequesting = false
    private var justPaired: RemoteConnection.Device?
    private var service: RemoteConnection? { LocalService.shared.connection }

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 560),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = String(localized: "Pair a Device")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        build()
        NotificationCenter.default.addObserver(
            forName: RemoteConnection.didChange, object: LocalService.shared.connection, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window?.isVisible == true else { return }
                self.reload()
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.windowClosed() } }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Opens the window with a code on show.
    func showPairing() {
        justPaired = nil
        if service?.service.remote != .on { service?.setRemote(true) }
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        NSApp.activate()
        tailscale.onChange = { [weak self] state in self?.tailscaleChecked(state) }
        tailscale.start()
        reload()
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    // MARK: - Layout

    private static func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func build() {
        let title = NSTextField(labelWithString: String(localized: "Pair a Device"))
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        problemLabel.textColor = .systemOrange

        // The code: white around it, so it scans on a dark screen.
        qrView.imageScaling = .scaleProportionallyUpOrDown
        qrView.wantsLayer = true
        qrView.layer?.backgroundColor = NSColor.white.cgColor
        qrView.layer?.cornerRadius = 14
        qrView.widthAnchor.constraint(equalToConstant: Self.qrSide + 28).isActive = true
        qrView.heightAnchor.constraint(equalToConstant: Self.qrSide + 28).isActive = true
        expiryLabel.textColor = .labelColor
        expiryLabel.alignment = .center
        addressLabel.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        addressLabel.isSelectable = true
        copyButton.target = self
        copyButton.action = #selector(copyLink)
        copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copyButton.imagePosition = .imageLeading
        copyButton.toolTip = String(
            localized: "Copy the link to paste on another computer, or into Enter a pairing link on the iPhone")
        let newCode = NSButton(title: String(localized: "New Code"), target: self, action: #selector(newCode))
        newCode.toolTip = String(localized: "Replace this code. The old one stops working at once.")
        let lock = Self.label(
            String(
                localized:
                    "The code stops working when this window closes. Until then, whoever has it can pair a device with this Mac."
            ), size: 11.5)
        let steps = NSStackView(views: [
            step(
                1,
                String(
                    localized:
                        "Install Tailscale on the iPhone or the other computer and sign in to the same account as this Mac."
                )),
            step(
                2,
                String(
                    localized:
                        "On an iPhone, open AgentTerm and scan this code. On another computer, copy the link below and paste it under Pair with Another Computer."
                )),
        ])
        steps.orientation = .vertical
        steps.alignment = .leading
        steps.spacing = 10
        codeView.setViews(
            [qrView, expiryLabel, steps, addressLabel, NSStackView(views: [copyButton, newCode]), lock], in: .top)
        codeView.orientation = .vertical
        codeView.alignment = .centerX
        codeView.spacing = 14
        for view in [expiryLabel, steps, lock] {
            view.widthAnchor.constraint(equalToConstant: columnWidth).isActive = true
        }
        waitingView.style = .spinning
        waitingView.controlSize = .small
        waitingView.heightAnchor.constraint(equalToConstant: 60).isActive = true

        let check = NSImageView(
            image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil) ?? NSImage())
        check.symbolConfiguration = .init(pointSize: 44, weight: .regular)
        check.contentTintColor = .systemGreen
        pairedTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        let pairedDetail = Self.label(
            String(localized: "It can now open this Mac's tabs. The code it used no longer works."), size: 12)
        pairedDetail.alignment = .center
        pairedDetail.widthAnchor.constraint(equalToConstant: columnWidth).isActive = true
        let another = NSButton(
            title: String(localized: "Pair Another Device"), target: self, action: #selector(pairAnother))
        pairedView.setViews([check, pairedTitle, pairedDetail, another], in: .top)
        pairedView.orientation = .vertical
        pairedView.alignment = .centerX
        pairedView.spacing = 10

        devicesList.orientation = .vertical
        devicesList.alignment = .leading
        devicesList.spacing = 0
        let devices = NSStackView(views: [devicesHeader, devicesList])
        devices.orientation = .vertical
        devices.alignment = .leading
        devices.spacing = 6
        devicesList.widthAnchor.constraint(equalToConstant: columnWidth).isActive = true

        let done = NSButton(title: String(localized: "Done"), target: self, action: #selector(done))
        done.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bottom = NSStackView(views: [spacer, done])
        bottom.widthAnchor.constraint(equalToConstant: columnWidth).isActive = true

        let stack = NSStackView(views: [
            title, problemLabel, tailscale, waitingView, codeView, pairedView, devices, bottom,
        ])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 18
        stack.edgeInsets = NSEdgeInsets(top: 24, left: Self.inset, bottom: 22, right: Self.inset)
        problemLabel.widthAnchor.constraint(equalToConstant: columnWidth).isActive = true
        window?.contentView = stack
    }

    private func step(_ number: Int, _ text: String) -> NSView {
        let badge = NSTextField(labelWithString: "\(number)")
        badge.font = .systemFont(ofSize: 11, weight: .bold)
        badge.alignment = .center
        badge.textColor = .controlAccentColor
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 9
        badge.layer?.borderWidth = 1
        badge.layer?.borderColor = NSColor.controlAccentColor.cgColor
        badge.widthAnchor.constraint(equalToConstant: 18).isActive = true
        badge.heightAnchor.constraint(equalToConstant: 18).isActive = true
        let words = NSTextField(wrappingLabelWithString: text)
        words.font = .systemFont(ofSize: 12)
        words.widthAnchor.constraint(equalToConstant: columnWidth - 28).isActive = true
        let row = NSStackView(views: [badge, words])
        row.alignment = .top
        row.spacing = 10
        return row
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

    // MARK: - State

    private func reload() {
        let state = service?.service ?? RemoteConnection.Service()
        let isConnected = service?.status == .connected
        let isOn = isConnected && state.remote == .on
        devices = service?.devices ?? []

        if let before = devicesBeforePairing, let new = devices.first(where: { !before.contains($0.id) }) {
            // The code was used: it closed in the service.
            justPaired = new
            devicesBeforePairing = nil
            pairingExpiry = nil
        }
        if isOn, !state.pairingCode.isEmpty, devicesBeforePairing != nil || isRequesting {
            showCode(state)
        } else if state.pairingCode.isEmpty {
            pairingExpiry = nil
        }

        var problem = ""
        if !isConnected {
            problem =
                service == nil
                ? String(localized: "The background service is not installed with this copy of AgentTerm.")
                : String(localized: "Waiting for the background service…")
        } else if state.remote == .failed {
            problem = state.words.isEmpty ? String(localized: "Remote access could not start.") : state.words
        }
        problemLabel.stringValue = problem
        problemLabel.isHidden = problem.isEmpty

        // Until Tailscale is ready, its guide takes the code's place (as v1).
        let isTailscaleReady = tailscale.state?.isReady ?? true
        tailscale.isHidden = isTailscaleReady
        if !tailscale.isHidden {
            problemLabel.isHidden = true
            pairedView.isHidden = true
            codeView.isHidden = true
            waitingView.isHidden = true
            waitingView.stopAnimation(nil)
            reloadDevices()
            return
        }
        let showsPaired = justPaired != nil
        let showsCode = isOn && !showsPaired && pairingExpiry != nil
        pairedTitle.stringValue = justPaired.map { String(localized: "\($0.name) is paired") } ?? ""
        pairedView.isHidden = !showsPaired
        codeView.isHidden = !showsCode
        waitingView.isHidden = !(isConnected && state.remote != .failed && !showsPaired && !showsCode)
        if waitingView.isHidden { waitingView.stopAnimation(nil) } else { waitingView.startAnimation(nil) }
        if isOn, !showsPaired, pairingExpiry == nil { requestCode() }

        reloadDevices()
    }

    private func reloadDevices() {
        devicesHeader.stringValue = String(localized: "PAIRED DEVICES (\(devices.count))")
        devicesHeader.superview?.isHidden = devices.isEmpty
        // Rows are made again only when the list changed: a row replaced under the pointer loses
        // the click on its button.
        if devices != shownDevices {
            shownDevices = devices
            devicesList.setViews(devices.map(deviceRow), in: .top)
        }
        fitWindow()
    }

    /// Tailscale became ready while remote access had failed for want of it: it starts again.
    private func tailscaleChecked(_ state: TailscaleState) {
        if state.isReady, service?.service.remote == .failed { service?.setRemote(true) }
        reload()
    }

    private func requestCode() {
        guard let service, !isRequesting else { return }
        isRequesting = true
        devicesBeforePairing = Set(devices.map(\.id))
        service.startPairing()
    }

    /// The service's code is up: its QR code and link.
    private func showCode(_ state: RemoteConnection.Service) {
        isRequesting = false
        pairingExpiry = state.pairingExpires
        let link = PairingLink.make(address: state.address, code: state.pairingCode, hostID: service?.hostID ?? "")
        guard link != pairingLink else { return }
        pairingLink = link
        qrView.image = PairingLink.qrCode(link, side: Self.qrSide)
        addressLabel.stringValue = state.address
        copyButton.title = String(localized: "Copy Pairing Link")
        updateExpiry()
    }

    /// Once a second: the time left, and a new code when the old one runs out.
    private func tick() {
        guard window?.isVisible == true else { return }
        if let pairingExpiry, pairingExpiry.timeIntervalSinceNow <= 0 {
            self.pairingExpiry = nil
            pairingLink = ""
            reload()
            return
        }
        updateExpiry()
    }

    private func updateExpiry() {
        guard let pairingExpiry else { return }
        let left = max(0, Int(pairingExpiry.timeIntervalSinceNow.rounded(.up)))
        expiryLabel.stringValue = String(
            localized: "This code works once and expires in \(left / 60):\(String(format: "%02d", left % 60)).")
    }

    private func deviceRow(_ device: RemoteConnection.Device) -> NSView {
        let symbol = TabDriver.symbol(kind: device.kind.lowercased())
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        let activity = device.activity(tabs: service?.tabs ?? [])
        icon.contentTintColor = activity == nil ? .secondaryLabelColor : .systemGreen
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let name = NSTextField(labelWithString: device.name)
        name.font = .systemFont(ofSize: 12.5)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let seen = Self.label(
            activity
                ?? device.lastSeen.map {
                    String(localized: "Last used \($0.formatted(date: .abbreviated, time: .shortened))")
                } ?? String(localized: "Not used yet"), size: 10.5)
        if activity != nil { seen.textColor = .systemGreen }
        let text = NSStackView(views: [name, seen])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        let remove = NSButton(title: String(localized: "Remove…"), target: self, action: #selector(removeClicked(_:)))
        remove.controlSize = .small
        remove.identifier = NSUserInterfaceItemIdentifier(device.id)
        remove.toolTip = String(localized: "Take this device's access away. It has to be paired again to come back.")
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        text.setClippingResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [icon, text, spacer, remove])
        row.spacing = 9
        row.edgeInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        row.widthAnchor.constraint(equalToConstant: columnWidth).isActive = true
        return row
    }

    // MARK: - Actions

    @objc private func copyLink() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(pairingLink, forType: .string)
        copyButton.title = String(localized: "Copied")
    }

    @objc private func newCode() {
        service?.stopPairing()
        pairingExpiry = nil
        pairingLink = ""
        isRequesting = false
        reload()
    }

    @objc private func pairAnother() {
        justPaired = nil
        reload()
    }

    @objc private func done() { window?.close() }

    /// Pairing closes with its window (DESIGN section 9).
    private func windowClosed() {
        tailscale.stop()
        clock?.invalidate()
        clock = nil
        if pairingExpiry != nil || isRequesting { service?.stopPairing() }
        pairingExpiry = nil
        pairingLink = ""
        qrView.image = nil
        isRequesting = false
        devicesBeforePairing = nil
        justPaired = nil
    }

    @objc private func removeClicked(_ sender: NSButton) {
        guard let window, let id = sender.identifier?.rawValue,
            let device = devices.first(where: { $0.id == id })
        else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Remove \(device.name)?")
        alert.informativeText = String(localized: "It can no longer use this Mac until it is paired again.")
        alert.addButton(withTitle: String(localized: "Remove")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated { self?.service?.removeDevice(id) }
        }
    }
}

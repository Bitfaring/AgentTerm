import AppKit
import CAtFFI

/// "Connect to Another Computer…": its address and the code it shows, or the pairing link.
@MainActor
final class PairWindowController: NSWindowController, NSTextFieldDelegate {
    static let shared = PairWindowController()
    /// Called with a computer once it is paired.
    var onPaired: ((PairedComputer) -> Void)?

    private let addressField = NSTextField()
    private let codeField = NSTextField()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let connectButton = NSButton(title: String(localized: "Pair"), target: nil, action: nil)
    private let pasteButton = NSButton(title: String(localized: "Paste Link and Pair"), target: nil, action: nil)
    private var pairing: RemoteConnection?

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 200),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = String(localized: "Connect to Another Computer")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        statusLabel.stringValue = String(
            localized:
                "On the other computer, click the pairing button at the right of a window's titlebar and choose Copy Pairing Link. Then paste it here, or open the link on this Mac. Or type its Tailscale name and the code."
        )
        connectButton.isEnabled = true
        pasteButton.isEnabled = true
        // A code works once: an old one in the field is never the right one.
        codeField.stringValue = ""
        fitWindow()
        window?.center()
        showWindow(nil)
    }

    private func build() {
        addressField.placeholderString = String(localized: "Tailscale name or address, or the pairing link")
        codeField.placeholderString = "123456"
        addressField.delegate = self
        connectButton.target = self
        connectButton.action = #selector(pairClicked)
        connectButton.keyEquivalent = "\r"
        pasteButton.target = self
        pasteButton.action = #selector(pasteClicked)
        statusLabel.textColor = .secondaryLabelColor
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "Computer:")), addressField],
            [NSTextField(labelWithString: String(localized: "Code:")), codeField],
        ])
        grid.column(at: 0).xPlacement = .trailing
        addressField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        codeField.widthAnchor.constraint(equalToConstant: 100).isActive = true
        let buttons = NSStackView(views: [pasteButton, connectButton])
        let stack = NSStackView(views: [statusLabel, buttons, grid])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        statusLabel.widthAnchor.constraint(equalToConstant: 400).isActive = true
        window?.contentView = stack
    }

    /// The window is as tall as what it holds: a short status leaves no gap.
    private func fitWindow() {
        guard let window, let stack = window.contentView else { return }
        stack.layoutSubtreeIfNeeded()
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: stack.fittingSize))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true)
    }

    /// A pairing link typed or pasted into the Computer field pairs at once.
    func controlTextDidChange(_ notification: Notification) {
        pair(link: addressField.stringValue)
    }

    /// Reads the clipboard only when asked to, by this button.
    @objc private func pasteClicked() {
        guard let text = NSPasteboard.general.string(forType: .string), pair(link: text) else {
            statusLabel.stringValue = String(
                localized: "The clipboard has no pairing link. On the other computer, choose Copy Pairing Link first.")
            fitWindow()
            return
        }
    }

    /// Pairs with the computer an `agentterm://pair` link names: pasted, or opened from
    /// anywhere on this Mac. Returns false when `text` is not such a link.
    @discardableResult
    func pair(link text: String) -> Bool {
        guard let request = PairingRequest(link: text) else { return false }
        if window?.isVisible != true {
            show()
        }
        addressField.stringValue = request.address
        codeField.stringValue = request.code
        pairClicked()
        return true
    }

    @objc private func pairClicked() {
        let address = addressField.stringValue.trimmingCharacters(in: .whitespaces)
        let code = codeField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty, !code.isEmpty else { return }
        pairing?.close()
        guard let connection = RemoteConnection.pair(address: address, code: code) else {
            statusLabel.stringValue = String(localized: "That address cannot be used.")
            fitWindow()
            return
        }
        pairing = connection
        connectButton.isEnabled = false
        pasteButton.isEnabled = false
        statusLabel.stringValue = String(localized: "Connecting to \(address)…")
        fitWindow()
        connection.onPaired = { [weak self] result in
            guard let self else { return }
            self.connectButton.isEnabled = true
            self.pasteButton.isEnabled = true
            switch result {
            case .success(let computer):
                PairedComputers.shared.adopt(connection)
                self.pairing = nil
                self.window?.close()
                self.onPaired?(computer)
            case .failure(let error):
                connection.close()
                self.pairing = nil
                self.statusLabel.stringValue = String(localized: "Pairing failed: \(error.reason)")
                self.fitWindow()
            }
        }
    }
}

/// The Remote menu: each paired computer with its tabs, pairing, and this Mac's host.
@MainActor
final class RemoteMenu: NSObject, NSMenuDelegate {
    static let shared = RemoteMenu()

    /// Opens a window for a session of a computer.
    var openTab: ((RemoteConnection, UInt64) -> Void)?
    private var observer: NSObjectProtocol?

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        liveMenus.removeAll()
        for computer in PairedComputers.shared.all {
            let item = NSMenuItem(title: computer.name, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: computer.name)
            fill(submenu, for: computer)
            item.submenu = submenu
            menu.addItem(item)
        }
        if !PairedComputers.shared.all.isEmpty { menu.addItem(.separator()) }
        menu.addItem(
            NSMenuItem(
                title: String(localized: "Connect to Another Computer…"),
                action: #selector(AppDelegate.showPairing(_:)), keyEquivalent: ""))
        menu.addItem(
            NSMenuItem(
                title: String(localized: "This Mac's Remote Devices…"), action: #selector(AppDelegate.showRemote(_:)),
                keyEquivalent: ""))
    }

    private func fill(_ menu: NSMenu, for computer: PairedComputer) {
        guard let connection = PairedComputers.shared.connection(to: computer) else {
            menu.addItem(disabled(String(localized: "No token for this computer: pair it again.")))
            addForget(to: menu, computer: computer)
            return
        }
        // The menu is filled again when the tabs arrive.
        liveMenus.append(LiveMenu(menu: menu, computer: computer, connection: connection))
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: RemoteConnection.didChange, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.refreshLiveMenus() } }
        }
        fillItems(menu, connection: connection, computer: computer)
    }

    /// A computer's submenu built since the Remote menu last opened.
    private struct LiveMenu {
        weak var menu: NSMenu?
        let computer: PairedComputer
        let connection: RemoteConnection
    }

    private var liveMenus: [LiveMenu] = []

    private func refreshLiveMenus() {
        liveMenus.removeAll { $0.menu == nil }
        for live in liveMenus {
            guard let menu = live.menu else { continue }
            menu.removeAllItems()
            fillItems(menu, connection: live.connection, computer: live.computer)
        }
    }

    private func fillItems(_ menu: NSMenu, connection: RemoteConnection, computer: PairedComputer) {
        switch connection.status {
        case .connected:
            for tab in connection.tabs {
                let item = NSMenuItem(
                    title:
                        "\(tab.title.isEmpty ? String(localized: "Terminal") : tab.title)  (\(tab.cols)×\(tab.rows))",
                    action: #selector(tabChosen(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = TabChoice(connection: connection, session: tab.session)
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let new = NSMenuItem(
                title: String(localized: "New Tab"), action: #selector(newTabChosen(_:)), keyEquivalent: "")
            new.target = self
            new.representedObject = TabChoice(connection: connection, session: 0)
            menu.addItem(new)
        case .connecting:
            menu.addItem(disabled(String(localized: "Connecting…")))
        case .disconnected:
            menu.addItem(disabled(String(localized: "Not reachable now: trying again…")))
        case .failed(let reason):
            menu.addItem(disabled(reason))
        }
        addForget(to: menu, computer: computer)
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func addForget(to menu: NSMenu, computer: PairedComputer) {
        menu.addItem(.separator())
        let forget = NSMenuItem(
            title: String(localized: "Forget This Computer"), action: #selector(forgetChosen(_:)), keyEquivalent: "")
        forget.target = self
        forget.representedObject = computer.id
        menu.addItem(forget)
    }

    private final class TabChoice: NSObject {
        let connection: RemoteConnection
        let session: UInt64
        init(connection: RemoteConnection, session: UInt64) {
            self.connection = connection
            self.session = session
        }
    }

    @objc private func tabChosen(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? TabChoice else { return }
        openTab?(choice.connection, choice.session)
    }

    @objc private func newTabChosen(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? TabChoice else { return }
        let connection = choice.connection
        connection.openTab(cols: 80, rows: 24) { [weak self, weak connection] session in
            guard let self, let connection else { return }
            self.openTab?(connection, session)
        }
    }

    @objc private func forgetChosen(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
            let computer = PairedComputers.shared.all.first(where: { $0.id == id })
        else { return }
        PairedComputers.shared.forget(computer)
    }
}

/// Two buttons at the trailing end of every terminal window's titlebar, as v1's header has them:
/// which computer the tab is of, as a menu of every computer and its tabs, and pairing a device
/// with this Mac. Labelled and filled, so they are found at a glance and easy to hit.
@MainActor
final class RemoteTitlebarButtons: NSTitlebarAccessoryViewController {
    private static let gap: CGFloat = 6
    private static let height: CGFloat = 20
    /// The titlebar of a window with tabs or not: the buttons sit on its middle.
    private static let barHeight: CGFloat = 28
    /// The pairing blue of v1, and the orange of a tab of another computer.
    static let blue = NSColor(red: 0.33, green: 0.52, blue: 0.96, alpha: 1)
    static let orange = NSColor(red: 0.90, green: 0.50, blue: 0.12, alpha: 1)

    /// Nil for a tab of this Mac.
    private let computerName: String?

    init(computerName: String?) {
        self.computerName = computerName
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .trailing
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let isRemote = computerName != nil
        let computers = PillButton(
            title: computerName ?? String(localized: "This Mac"),
            symbol: isRemote ? "network" : "desktopcomputer", trailingSymbol: "chevron.up.chevron.down",
            color: isRemote ? Self.orange : Self.blue, target: self, action: #selector(showComputers(_:)))
        computers.toolTip = String(localized: "Open a tab of this Mac or of another computer")
        let pair = PillButton(
            title: String(localized: "Pair Device"), symbol: "qrcode", trailingSymbol: nil, color: Self.blue,
            target: self, action: #selector(pairDevice))
        pair.toolTip = String(localized: "Pair an iPhone or another computer to use this Mac's tabs from it")
        // The titlebar sizes an accessory by its view's frame, not by constraints.
        let widths = [computers.fittingSize.width, pair.fittingSize.width]
        let container = NSView(
            frame: NSRect(x: 0, y: 0, width: widths[0] + widths[1] + Self.gap * 3, height: Self.barHeight))
        let top = (Self.barHeight - Self.height) / 2
        computers.frame = NSRect(x: 0, y: top, width: widths[0], height: Self.height)
        pair.frame = NSRect(x: widths[0] + Self.gap, y: top, width: widths[1], height: Self.height)
        container.addSubview(computers)
        container.addSubview(pair)
        view = container
    }

    @objc private func showComputers(_ sender: NSButton) {
        let menu = NSMenu()
        RemoteMenu.shared.menuNeedsUpdate(menu)
        // This Mac first, as v1's switcher has it.
        let thisMac = NSMenuItem(
            title: String(localized: "New Tab on This Mac"), action: #selector(AppDelegate.newTab(_:)),
            keyEquivalent: "")
        thisMac.image = NSImage(systemSymbolName: "desktopcomputer", accessibilityDescription: nil)
        menu.insertItem(thisMac, at: 0)
        menu.insertItem(.separator(), at: 1)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc private func pairDevice() {
        RemoteWindowController.shared.showPairing()
    }
}

/// A filled, rounded button with an icon and a word, as v1's header buttons are.
@MainActor
private final class PillButton: NSButton {
    private let color: NSColor
    private var isHovered = false { didSet { updateFill() } }

    init(title: String, symbol: String, trailingSymbol: String?, color: NSColor, target: AnyObject, action: Selector) {
        self.color = color
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        // Typing goes to the terminal: a space never presses these.
        refusesFirstResponder = true
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let label = NSMutableAttributedString()
        let symbols = NSImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        func attach(_ name: String, configuration: NSImage.SymbolConfiguration) {
            guard
                let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(configuration.applying(.init(paletteColors: [.white])))
            else { return }
            let attachment = NSTextAttachment()
            attachment.image = image
            // On the text's middle rather than its baseline.
            attachment.bounds = NSRect(
                x: 0, y: (font.capHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
            label.append(NSAttributedString(attachment: attachment))
        }
        attach(symbol, configuration: symbols)
        label.append(
            NSAttributedString(string: " " + title, attributes: [.font: font, .foregroundColor: NSColor.white]))
        if let trailingSymbol {
            label.append(NSAttributedString(string: " ", attributes: [.font: font]))
            attach(trailingSymbol, configuration: NSImage.SymbolConfiguration(pointSize: 8, weight: .bold))
        }
        attributedTitle = label
        setAccessibilityLabel(title)
        updateFill()
        addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var fittingSize: NSSize {
        let text = attributedTitle.size()
        return NSSize(width: ceil(text.width) + 18, height: 20)
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    private func updateFill() {
        layer?.backgroundColor = color.withAlphaComponent(isHovered ? 1 : 0.88).cgColor
    }
}

import AppKit
import CAtFFI

/// Pairs with another computer by the link its Pair a Device window shows, as v1 pairs two Macs: a
/// computer has no camera pointed at the other one's screen, so the link is pasted, never a code
/// typed (owner, 2026-12-19).
@MainActor
final class PairWindowController: NSWindowController, NSTextFieldDelegate {
    static let shared = PairWindowController()
    /// Called with a computer once it is paired.
    var onPaired: ((PairedComputer) -> Void)?

    private static let width: CGFloat = 460
    private let linkField = NSTextField()
    private let problemLabel = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let pairButton = NSButton(title: String(localized: "Pair"), target: nil, action: nil)
    private var pairing: RemoteConnection?
    private lazy var tailscale = TailscaleGuide(width: Self.width - 44, other: String(localized: "the other computer"))

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = String(localized: "Pair with Another Computer")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        showProblem("")
        // A link works once: an old one in the field is never the right one.
        if pairing == nil { linkField.stringValue = "" }
        updateButton()
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        NSApp.activate()
        window?.makeFirstResponder(linkField)
        tailscale.onChange = { [weak self] state in
            self?.tailscale.isHidden = state.isReady
            self?.fitWindow()
        }
        tailscale.isHidden = true
        tailscale.start()
    }

    private func build() {
        let column = Self.width - 44
        let title = NSTextField(labelWithString: String(localized: "Pair with Another Computer"))
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        let detail = NSTextField(
            wrappingLabelWithString: String(
                localized:
                    "On the other computer, open AgentTerm and click Pair Device. Copy the link shown under the code and paste it here. This Mac then opens that computer's tabs."
            ))
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        linkField.placeholderString = "agentterm://pair?…"
        linkField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        linkField.delegate = self
        linkField.setAccessibilityLabel(String(localized: "Pairing link"))
        problemLabel.font = .systemFont(ofSize: 12)
        problemLabel.textColor = .systemOrange
        let note = NSTextField(
            wrappingLabelWithString: String(
                localized: "Both computers have to reach each other: on the same Tailscale network, as for the iPhone.")
        )
        note.font = .systemFont(ofSize: 11)
        note.textColor = .tertiaryLabelColor
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        pairButton.target = self
        pairButton.action = #selector(pairClicked)
        pairButton.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [progress, spacer, cancel, pairButton])
        let stack = NSStackView(views: [title, detail, tailscale, linkField, problemLabel, note, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 22, bottom: 22, right: 22)
        for view in [detail, linkField, problemLabel, note, buttons] {
            view.widthAnchor.constraint(equalToConstant: column).isActive = true
        }
        window?.contentView = stack
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.tailscale.stop() } }
    }

    /// The window is as tall as what it holds.
    private func fitWindow() {
        guard let window, let stack = window.contentView else { return }
        stack.layoutSubtreeIfNeeded()
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: stack.fittingSize))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true)
    }

    private func showProblem(_ text: String) {
        problemLabel.stringValue = text
        problemLabel.isHidden = text.isEmpty
        fitWindow()
    }

    private func updateButton() {
        pairButton.isEnabled =
            pairing == nil && !linkField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func controlTextDidChange(_ notification: Notification) {
        showProblem("")
        updateButton()
    }

    /// Pairs with the computer an `agentterm://pair` link names: pasted here, or opened from
    /// anywhere on this Mac.
    func pair(link text: String) {
        if window?.isVisible != true { show() }
        linkField.stringValue = text
        pairClicked()
    }

    @objc private func cancelClicked() {
        pairing?.close()
        pairing = nil
        progress.stopAnimation(nil)
        window?.close()
    }

    @objc private func pairClicked() {
        let text = linkField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard pairing == nil, !text.isEmpty else { return }
        guard let request = PairingRequest(link: text) else {
            showProblem(
                String(
                    localized:
                        "That is not a pairing link. On the other computer, click Pair Device and copy the link under the code."
                ))
            return
        }
        guard let connection = RemoteConnection.pair(address: request.address, code: request.code) else {
            showProblem(String(localized: "The address in that link cannot be used."))
            return
        }
        pairing = connection
        updateButton()
        linkField.isEnabled = false
        progress.startAnimation(nil)
        showProblem("")
        connection.onPaired = { [weak self] result in
            guard let self else { return }
            self.pairing = nil
            self.linkField.isEnabled = true
            self.progress.stopAnimation(nil)
            self.updateButton()
            switch result {
            case .success(let computer):
                PairedComputers.shared.adopt(connection)
                self.linkField.stringValue = ""
                self.window?.close()
                self.onPaired?(computer)
            case .failure(let error):
                connection.close()
                self.showProblem(String(localized: "Pairing failed: \(error.reason)"))
            }
        }
    }
}

/// The client side: the computers this Mac is paired with (a Mac, Linux or Windows host), their
/// state and their tabs, in a popover under the titlebar's Computers button. One list, no nested
/// menus (owner, 2026-12-19).
@MainActor
final class ComputersPopover: NSViewController, NSPopoverDelegate {
    static let shared = ComputersPopover()

    /// Opens a tab here showing a session of another computer.
    var openTab: ((RemoteConnection, UInt64) -> Void)?
    /// The windows of this Mac's own tabs, so the list leads back to them from another computer's.
    var localWindows: (() -> [NSWindow])?
    /// Opens a new tab of this Mac.
    var newLocalTab: (() -> Void)?

    private static let width: CGFloat = 420
    /// Past this the list scrolls, so many tabs do not stretch the popover down the screen.
    private static let maxListHeight: CGFloat = 360
    private let popover = NSPopover()
    private let list = NSStackView()
    private let listScroll = NSScrollView()
    private lazy var listHeight = listScroll.heightAnchor.constraint(equalToConstant: 0)
    private var observer: NSObjectProtocol?

    private init() {
        super.init(nibName: nil, bundle: nil)
        popover.contentViewController = self
        popover.behavior = .transient
        popover.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let title = NSTextField(labelWithString: String(localized: "Computers"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let detail = NSTextField(
            wrappingLabelWithString: String(
                localized: "Open tabs of a Mac, Linux or Windows computer paired with this Mac."))
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 2
        let pair = NSButton(
            title: String(localized: "Pair with Another Computer…"), target: self, action: #selector(pairClicked))
        pair.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        pair.imagePosition = .imageLeading
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        list.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(list)
        listScroll.documentView = document
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: document.topAnchor),
            list.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            document.widthAnchor.constraint(equalTo: listScroll.contentView.widthAnchor),
            listHeight,
        ])
        let stack = EscapableStackView(views: [title, detail, listScroll, pair])
        stack.onEscape = { [weak self] in self?.popover.close() }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(12, after: detail)
        stack.setCustomSpacing(12, after: listScroll)
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        for view in [detail, listScroll] {
            view.widthAnchor.constraint(equalToConstant: Self.width - 28).isActive = true
        }
        stack.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        view = stack
    }

    func show(from button: NSView) {
        if popover.isShown {
            popover.close()
            return
        }
        _ = view
        reload()
        observer = NotificationCenter.default.addObserver(
            forName: RemoteConnection.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        // Keys go to the popover while it is open, so Esc closes it instead of reaching the terminal.
        view.window?.makeKey()
        view.window?.makeFirstResponder(view)
    }

    func popoverDidClose(_ notification: Notification) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    /// What the list showed last: rows are made again only when it changes, since a row replaced
    /// under the pointer loses the click on its button.
    private var shown = ""

    private func reload() {
        let computers = PairedComputers.shared.all
        let now =
            computers.map { computer -> String in
                guard let connection = PairedComputers.shared.connection(to: computer) else { return computer.id }
                let tabs = connection.status == .connected ? connection.tabs : []
                return
                    ([computer.id, computer.name, Self.status(of: connection)]
                    + tabs.map { "\($0.session) \($0.title) \($0.cols)x\($0.rows)" }).joined(separator: "\n")
            }.joined(separator: "\n\n")
            + "\n\n" + (localWindows?() ?? []).map { "\($0.windowNumber) \($0.title)" }.joined(separator: "\n")
        guard now != shown || list.arrangedSubviews.isEmpty else { return }
        shown = now
        var rows = thisMacRows()
        if computers.isEmpty {
            let empty = NSTextField(
                wrappingLabelWithString: String(
                    localized: "No computer is paired yet. Pair one to open its tabs here."))
            empty.font = .systemFont(ofSize: 12)
            empty.textColor = .secondaryLabelColor
            rows.append(empty)
        }
        for computer in computers {
            guard let connection = PairedComputers.shared.connection(to: computer) else {
                rows.append(
                    row(
                        symbol: "desktopcomputer", title: computer.name,
                        detail: String(localized: "Its key is missing: pair it again."),
                        buttons: [button(String(localized: "Forget…"), #selector(forgetClicked(_:)), computer.id)]))
                continue
            }
            let isConnected = connection.status == .connected
            let newTab = button(String(localized: "New Tab"), #selector(newTabClicked(_:)), computer.id)
            newTab.isEnabled = isConnected
            rows.append(
                row(
                    symbol: "desktopcomputer", title: computer.name, detail: Self.status(of: connection),
                    buttons: [newTab, button(String(localized: "Forget…"), #selector(forgetClicked(_:)), computer.id)]))
            for tab in isConnected ? connection.tabs : [] {
                let open = button(
                    String(localized: "Open"), #selector(openTabClicked(_:)), "\(computer.id) \(tab.session)")
                rows.append(
                    row(
                        symbol: "terminal", title: tab.title.isEmpty ? String(localized: "Shell") : tab.title,
                        detail: "\(tab.cols) × \(tab.rows)", buttons: [open], isTab: true))
            }
        }
        list.setViews(rows, in: .top)
        for row in rows { row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true }
        list.layoutSubtreeIfNeeded()
        listHeight.constant = min(list.fittingSize.height, Self.maxListHeight)
        view.layoutSubtreeIfNeeded()
        // The width is fixed; long titles are cut short instead of pushing buttons past the edge.
        popover.contentSize = NSSize(width: Self.width, height: view.fittingSize.height)
    }

    /// This Mac first, with its open tabs: the way back from another computer's tab.
    private func thisMacRows() -> [NSView] {
        let windows = localWindows?() ?? []
        let detail =
            switch windows.count {
            case 0: String(localized: "This Mac · no tabs open")
            case 1: String(localized: "This Mac · 1 tab")
            case let count: String(localized: "This Mac · \(count) tabs")
            }
        var rows = [
            row(
                symbol: "laptopcomputer", title: Host.current().localizedName ?? String(localized: "This Mac"),
                detail: detail, buttons: [button(String(localized: "New Tab"), #selector(newLocalTabClicked), "")])
        ]
        for window in windows {
            rows.append(
                row(
                    symbol: "terminal", title: window.title.isEmpty ? String(localized: "Shell") : window.title,
                    detail: "",
                    buttons: [
                        button(String(localized: "Open"), #selector(openLocalClicked(_:)), "\(window.windowNumber)")
                    ],
                    isTab: true))
        }
        let line = NSBox()
        line.boxType = .separator
        rows.append(line)
        return rows
    }

    @objc private func newLocalTabClicked() {
        popover.close()
        newLocalTab?()
    }

    @objc private func openLocalClicked(_ sender: NSButton) {
        guard let number = sender.identifier.flatMap({ Int($0.rawValue) }),
            let window = localWindows?().first(where: { $0.windowNumber == number })
        else { return }
        popover.close()
        window.makeKeyAndOrderFront(nil)
    }

    private static func status(of connection: RemoteConnection) -> String {
        switch connection.status {
        case .connected:
            switch connection.tabs.count {
            case 0: return String(localized: "Connected · no tabs open")
            case 1: return String(localized: "Connected · 1 tab")
            case let count: return String(localized: "Connected · \(count) tabs")
            }
        case .connecting: return String(localized: "Connecting…")
        case .disconnected: return String(localized: "Not reachable right now: trying again…")
        case .failed(let reason): return reason
        }
    }

    private func row(symbol: String, title: String, detail: String, buttons: [NSButton], isTab: Bool = false)
        -> NSView
    {
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: isTab ? 11 : 15, weight: .regular)
        icon.contentTintColor = isTab ? .secondaryLabelColor : .controlAccentColor
        icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: isTab ? 12 : 13, weight: isTab ? .regular : .medium)
        name.lineBreakMode = .byTruncatingTail
        let words = NSTextField(labelWithString: detail)
        words.font = .systemFont(ofSize: 10.5)
        words.textColor = .secondaryLabelColor
        words.lineBreakMode = .byTruncatingTail
        words.isHidden = detail.isEmpty
        for label in [name, words] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let text = NSStackView(views: [name, words])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        // A stack view never shrinks below its views' natural width unless told it may, so a long
        // title would otherwise push the buttons out of the popover.
        text.setClippingResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [icon, text, spacer] + buttons)
        row.setClippingResistancePriority(.defaultLow, for: .horizontal)
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 5, left: isTab ? 24 : 0, bottom: 5, right: 0)
        return row
    }

    private func button(_ title: String, _ action: Selector, _ id: String) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.controlSize = .small
        button.identifier = NSUserInterfaceItemIdentifier(id)
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    private func computer(of sender: NSButton) -> PairedComputer? {
        guard let id = sender.identifier?.rawValue.split(separator: " ").first else { return nil }
        return PairedComputers.shared.all.first { $0.id == id }
    }

    @objc private func newTabClicked(_ sender: NSButton) {
        guard let computer = computer(of: sender), let connection = PairedComputers.shared.connection(to: computer)
        else { return }
        popover.close()
        connection.openTab(cols: 80, rows: 24) { [weak self, weak connection] session in
            guard let self, let connection else { return }
            self.openTab?(connection, session)
        }
    }

    @objc private func openTabClicked(_ sender: NSButton) {
        guard let computer = computer(of: sender),
            let session = sender.identifier?.rawValue.split(separator: " ").last.flatMap({ UInt64($0) }),
            let connection = PairedComputers.shared.connection(to: computer)
        else { return }
        popover.close()
        openTab?(connection, session)
    }

    @objc private func forgetClicked(_ sender: NSButton) {
        guard let computer = computer(of: sender) else { return }
        popover.close()
        let alert = NSAlert()
        alert.messageText = String(localized: "Forget \(computer.name)?")
        alert.informativeText = String(
            localized: "Its tabs keep running there. To open them here again, pair with a new link from it.")
        alert.addButton(withTitle: String(localized: "Forget")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        PairedComputers.shared.forget(computer)
    }

    @objc private func pairClicked() {
        popover.close()
        PairWindowController.shared.show()
    }
}

/// Two buttons at the trailing end of every terminal window's titlebar, one per side of remote
/// work (owner, 2026-12-19): Computers, this Mac as a client of other computers; Pair Device, this
/// Mac as a host other devices use. A tab of another computer names that computer instead, in
/// orange, so whose tab it is shows at a glance.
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
            title: computerName ?? String(localized: "Computers"),
            symbol: isRemote ? "network" : "desktopcomputer", trailingSymbol: "chevron.down",
            color: isRemote ? Self.orange : Self.blue, target: self, action: #selector(showComputers(_:)))
        computers.toolTip = String(localized: "Open tabs of a computer paired with this Mac")
        let pair = PillButton(
            title: String(localized: "Pair Device"), symbol: "qrcode", trailingSymbol: nil, color: Self.blue,
            target: self, action: #selector(pairDevice))
        pair.toolTip = String(
            localized: "Let an iPhone or another computer use this Mac: it scans the code or pastes the link")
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
        ComputersPopover.shared.show(from: sender)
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

/// A document view that lays out from the top, as a scrolled list should.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The popover's content: takes the keys while the popover is open and closes it on Esc.
private final class EscapableStackView: NSStackView {
    var onEscape: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

import AppKit
import CAtFFI
import Security

/// A computer this Mac paired with, to open its terminals in tabs here (DESIGN section 2: every
/// desktop is a client too). Its token lives in the keychain; the rest in UserDefaults.
struct PairedComputer: Codable, Equatable {
    /// The host's id: the same across addresses and restarts.
    let id: String
    var name: String
    var address: String
}

/// The connection to one computer, and the tabs it has: another computer over Tailscale, or this
/// Mac's own service through its local socket (`isLocal`).
@MainActor
final class RemoteConnection {
    static let didChange = Notification.Name("AgentTerm.remoteConnectionDidChange")

    enum Status: Equatable {
        case connecting, connected, disconnected
        case failed(String)
    }

    struct Tab {
        let session: UInt64
        let title: String
        let cols: Int
        let rows: Int
    }

    private(set) var computer: PairedComputer?
    /// Null once closed: views and menus may still hold the connection, and ask nothing of it.
    private var client: OpaquePointer?
    static let didClose = Notification.Name("AgentTerm.remoteConnectionDidClose")
    /// Set while pairing: called once with the computer saved, or with the reason it failed.
    var onPaired: ((Result<PairedComputer, PairingError>) -> Void)?
    private var pairedToken: String?
    private var pendingAddress: String

    struct PairingError: Error {
        let reason: String
    }

    private init?(
        address: String, token: String?, code: String?, computer: PairedComputer?, localSocket: String? = nil
    ) {
        pendingAddress = address
        self.computer = computer
        isLocal = localSocket != nil
        let name = Host.current().localizedName ?? "Mac"
        // The callbacks carry this number, not a pointer: a late callback finds nothing.
        number = ConnectionBox.shared.nextNumber()
        let callbacks = AtClientCallbacks(
            userdata: UnsafeMutableRawPointer(bitPattern: number), on_event: onClientEvent, on_paired: onClientPaired)
        let made =
            if let localSocket { at_client_connect_local(localSocket, name, callbacks) } else {
                at_client_connect(address, token, code, name, callbacks)
            }
        guard let made else { return nil }
        client = made
        ConnectionBox.shared.connections[number] = self
    }

    private let number: UInt
    /// This Mac's service, not another computer.
    let isLocal: Bool

    /// Connects to this Mac's service through its socket at `socketPath`.
    static func local(socketPath: String) -> RemoteConnection? {
        RemoteConnection(address: "", token: nil, code: nil, computer: nil, localSocket: socketPath)
    }

    /// Connects to a computer paired before.
    static func open(_ computer: PairedComputer) -> RemoteConnection? {
        guard let token = Keychain.token(for: computer.id) else { return nil }
        return RemoteConnection(address: computer.address, token: token, code: nil, computer: computer)
    }

    /// Pairs with the computer at `address` using the code it shows.
    static func pair(address: String, code: String) -> RemoteConnection? {
        RemoteConnection(address: address, token: nil, code: code, computer: nil)
    }

    func close() {
        guard let client else { return }
        ConnectionBox.shared.connections[number] = nil
        self.client = nil
        at_client_free(client)
        NotificationCenter.default.post(name: RemoteConnection.didClose, object: self)
    }

    var isClosed: Bool { client == nil }

    // MARK: - The service (local only)

    struct Service {
        enum Remote { case off, on, failed }
        var remote = Remote.off
        var address = ""
        var words = ""
        var clients = 0
        var pairingCode = ""
        var pairingExpires: Date?
    }

    struct Device {
        let id: String
        let name: String
        let kind: String
        let lastSeen: Date?
    }

    var service: Service {
        guard let client else { return Service() }
        var state = AtService()
        at_client_service(client, &state)
        let code = takeClientString(state.pairing_code)
        return Service(
            remote: state.remote == AT_REMOTE_ON ? .on : state.remote == AT_REMOTE_FAILED ? .failed : .off,
            address: takeClientString(state.address), words: takeClientString(state.words),
            clients: Int(state.clients), pairingCode: code,
            pairingExpires: code.isEmpty ? nil : Date().addingTimeInterval(TimeInterval(state.pairing_left)))
    }

    var devices: [Device] {
        guard let client else { return [] }
        var list: [Device] = []
        var index = 0
        var device = AtDevice()
        while at_client_device(client, index, &device) {
            list.append(
                Device(
                    id: takeClientString(device.id), name: takeClientString(device.name),
                    kind: takeClientString(device.kind),
                    lastSeen: device.last_seen == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(device.last_seen)))
            )
            index += 1
        }
        return list
    }

    var hostID: String {
        guard let client else { return "" }
        return takeClientString(at_client_host_id(client))
    }

    func setRemote(_ on: Bool) {
        if let client { at_client_set_remote(client, on) }
    }

    func startPairing() {
        if let client { at_client_start_pairing(client) }
    }

    func stopPairing() {
        if let client { at_client_stop_pairing(client) }
    }

    func removeDevice(_ id: String) {
        if let client { at_client_remove_device(client, id) }
    }

    /// A view of one of the host's sessions; null once the connection is closed.
    func makeView(
        session: UInt64, cols: UInt16, rows: UInt16, onEvent: AtEventFn, userdata: UnsafeMutableRawPointer
    ) -> OpaquePointer? {
        guard let client else { return nil }
        return at_remote_view_new(client, session, cols, rows, onEvent, userdata)
    }

    var status: Status {
        guard let client else { return .disconnected }
        var reason = AtString(ptr: nil, len: 0)
        switch at_client_status(client, &reason) {
        case AT_CLIENT_CONNECTED: return .connected
        case AT_CLIENT_DISCONNECTED: return .disconnected
        case AT_CLIENT_FAILED: return .failed(takeClientString(reason))
        default: return .connecting
        }
    }

    var hostName: String {
        guard let client else { return computer?.name ?? "" }
        return takeClientString(at_client_host_name(client))
    }

    var tabs: [Tab] {
        var list: [Tab] = []
        guard let client else { return list }
        var index = 0
        var tab = AtRemoteTab()
        while at_client_tab(client, index, &tab) {
            list.append(
                Tab(session: tab.session, title: takeClientString(tab.title), cols: Int(tab.cols), rows: Int(tab.rows)))
            index += 1
        }
        return list
    }

    /// Asks the host for a new tab whose shell starts in `cwd` (nil for the home folder); `then`
    /// is called with its session once the host made it.
    func openTab(cols: Int, rows: Int, cwd: String? = nil, then: @escaping (UInt64) -> Void) {
        guard let client else { return }
        let request = cwd.withOptionalCString {
            at_client_open_tab(client, UInt16(clamping: cols), UInt16(clamping: rows), $0)
        }
        pendingOpens[request] = then
    }

    /// Ends a tab's program on the host.
    func closeTab(_ session: UInt64) {
        guard let client else { return }
        at_client_close_tab(client, session)
    }

    private var pendingOpens: [UInt64: (UInt64) -> Void] = [:]

    /// Called when the host's tab list arrives or changes.
    var onTabsListed: (() -> Void)?

    fileprivate func handle(event: UInt32, session: UInt64, request: UInt64) {
        if event == AT_CLIENT_EVENT_TABS {
            onTabsListed?()
        }
        if event == AT_CLIENT_EVENT_TAB_OPENED, let then = pendingOpens.removeValue(forKey: request) {
            then(session)
        }
        if event == AT_CLIENT_EVENT_STATUS {
            finishPairing()
        }
        NotificationCenter.default.post(name: RemoteConnection.didChange, object: self)
    }

    fileprivate func paired(token: String) {
        pairedToken = token
    }

    /// Once a pairing connection signed in, the computer is saved with its token.
    private func finishPairing() {
        guard let onPaired else { return }
        switch status {
        case .connected:
            guard let token = pairedToken else { return }
            guard let client else { return }
            let id = takeClientString(at_client_host_id(client))
            let saved = PairedComputer(id: id, name: hostName, address: pendingAddress)
            Keychain.setToken(token, for: id)
            PairedComputers.shared.save(saved)
            computer = saved
            self.onPaired = nil
            onPaired(.success(saved))
        case .failed(let reason):
            self.onPaired = nil
            onPaired(.failure(PairingError(reason: reason)))
        default:
            break
        }
    }
}

/// Finds a connection from the client pointer its callbacks carry.
@MainActor
private final class ConnectionBox {
    static let shared = ConnectionBox()
    var connections: [UInt: RemoteConnection] = [:]
    private var last: UInt = 0

    func nextNumber() -> UInt {
        last += 1
        return last
    }
}

private func takeClientString(_ string: AtString) -> String {
    guard let pointer = string.ptr else { return "" }
    let text = String(decoding: UnsafeBufferPointer(start: pointer, count: string.len), as: UTF8.self)
    at_string_free(string)
    return text
}

/// Client callbacks come on the connection's thread; each moves to the main thread.
private let onClientEvent: @convention(c) (UnsafeMutableRawPointer?, UInt32, UInt64, UInt64) -> Void = {
    userdata, event, session, request in
    let number = UInt(bitPattern: userdata)
    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            ConnectionBox.shared.connections[number]?.handle(event: event, session: session, request: request)
        }
    }
}

private let onClientPaired: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<UInt8>?, Int) -> Void = {
    userdata, token, length in
    guard let token else { return }
    let number = UInt(bitPattern: userdata)
    let text = String(decoding: UnsafeBufferPointer(start: token, count: length), as: UTF8.self)
    DispatchQueue.main.async {
        MainActor.assumeIsolated { ConnectionBox.shared.connections[number]?.paired(token: text) }
    }
}

/// The paired computers, and their open connections.
@MainActor
final class PairedComputers {
    static let shared = PairedComputers()
    private let key = "pairedComputers"
    private var connections: [String: RemoteConnection] = [:]

    var all: [PairedComputer] {
        guard let data = UserDefaults.standard.data(forKey: key),
            let list = try? JSONDecoder().decode([PairedComputer].self, from: data)
        else { return [] }
        return list
    }

    func save(_ computer: PairedComputer) {
        var list = all.filter { $0.id != computer.id }
        list.append(computer)
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
    }

    func forget(_ computer: PairedComputer) {
        UserDefaults.standard.set(try? JSONEncoder().encode(all.filter { $0.id != computer.id }), forKey: key)
        Keychain.deleteToken(for: computer.id)
        connections.removeValue(forKey: computer.id)?.close()
    }

    /// The connection to `computer`, made the first time it is asked for.
    func connection(to computer: PairedComputer) -> RemoteConnection? {
        if let existing = connections[computer.id] { return existing }
        guard let connection = RemoteConnection.open(computer) else { return nil }
        connections[computer.id] = connection
        return connection
    }

    /// Keeps a connection that just paired, so its tabs open without connecting again.
    func adopt(_ connection: RemoteConnection) {
        guard let id = connection.computer?.id else { return }
        connections[id]?.close()
        connections[id] = connection
    }
}

/// Device tokens in the login keychain: they open a shell on another computer.
enum Keychain {
    /// Per build (bundle id), so a development build never reads the released one's tokens.
    private static let service = (Bundle.main.bundleIdentifier ?? "agentterm.unbundled") + ".remote"

    static func setToken(_ token: String, for id: String) {
        deleteToken(for: id)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess { NSLog("AgentTerm: keeping a device token failed: \(status)") }
    }

    static func token(for id: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecReturnData as String: true,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func deleteToken(for id: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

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
        guard let link = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
            link.scheme == "agentterm", link.host == "pair"
        else { return false }
        let items = link.queryItems ?? []
        guard let address = items.first(where: { $0.name == "address" })?.value,
            let code = items.first(where: { $0.name == "code" })?.value
        else { return false }
        if window?.isVisible != true {
            show()
        }
        addressField.stringValue = address
        codeField.stringValue = code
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

/// Two buttons at the trailing end of every terminal window's titlebar, so remote work is not
/// hidden in a menu: the computers to open a tab of, and pairing a device with this Mac.
@MainActor
final class RemoteTitlebarButtons: NSTitlebarAccessoryViewController {
    /// The titlebar sizes an accessory by its view's frame, not by constraints.
    private static let buttonSide: CGFloat = 26

    init() {
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .trailing
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let computers = button(
            symbol: "desktopcomputer", label: String(localized: "Open a Tab of Another Computer"),
            action: #selector(showComputers(_:)))
        let pair = button(
            symbol: "qrcode", label: String(localized: "Pair a Device with This Mac"), action: #selector(pairDevice))
        let side = Self.buttonSide
        let container = NSView(frame: NSRect(x: 0, y: 0, width: side * 2 + 10, height: side))
        computers.frame = NSRect(x: 0, y: 0, width: side, height: side)
        pair.frame = NSRect(x: side, y: 0, width: side, height: side)
        container.addSubview(computers)
        container.addSubview(pair)
        view = container
    }

    private func button(symbol: String, label: String, action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.isBordered = false
        // Typing goes to the terminal: a space never presses these.
        button.refusesFirstResponder = true
        button.bezelStyle = .accessoryBarAction
        button.toolTip = label
        button.contentTintColor = .secondaryLabelColor
        return button
    }

    @objc private func showComputers(_ sender: NSButton) {
        let menu = NSMenu()
        RemoteMenu.shared.menuNeedsUpdate(menu)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc private func pairDevice() {
        RemoteWindowController.shared.showPairing()
    }
}

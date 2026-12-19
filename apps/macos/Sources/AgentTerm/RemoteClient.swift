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

/// The connection to one computer, and the tabs it has.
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
    let client: OpaquePointer
    /// Set while pairing: called once with the computer saved, or with the reason it failed.
    var onPaired: ((Result<PairedComputer, PairingError>) -> Void)?
    private var pairedToken: String?
    private var pendingAddress: String

    struct PairingError: Error {
        let reason: String
    }

    private init?(address: String, token: String?, code: String?, computer: PairedComputer?) {
        pendingAddress = address
        self.computer = computer
        let name = Host.current().localizedName ?? "Mac"
        // The callbacks carry this number, not a pointer: a late callback finds nothing.
        number = ConnectionBox.shared.nextNumber()
        let callbacks = AtClientCallbacks(
            userdata: UnsafeMutableRawPointer(bitPattern: number), on_event: onClientEvent, on_paired: onClientPaired)
        guard let client = at_client_connect(address, token, code, name, callbacks) else { return nil }
        self.client = client
        ConnectionBox.shared.connections[number] = self
    }

    private let number: UInt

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
        ConnectionBox.shared.connections[number] = nil
        at_client_free(client)
    }

    var status: Status {
        var reason = AtString(ptr: nil, len: 0)
        switch at_client_status(client, &reason) {
        case AT_CLIENT_CONNECTED: return .connected
        case AT_CLIENT_DISCONNECTED: return .disconnected
        case AT_CLIENT_FAILED: return .failed(takeClientString(reason))
        default: return .connecting
        }
    }

    var hostName: String { takeClientString(at_client_host_name(client)) }

    var tabs: [Tab] {
        var list: [Tab] = []
        var index = 0
        var tab = AtRemoteTab()
        while at_client_tab(client, index, &tab) {
            list.append(
                Tab(session: tab.session, title: takeClientString(tab.title), cols: Int(tab.cols), rows: Int(tab.rows)))
            index += 1
        }
        return list
    }

    func openTab(cols: Int, rows: Int) {
        at_client_open_tab(client, UInt16(clamping: cols), UInt16(clamping: rows))
    }

    /// Opens a window for a tab the host made at this Mac's request.
    var onTabOpened: ((UInt64) -> Void)?

    fileprivate func handle(event: UInt32, session: UInt64) {
        if event == AT_CLIENT_EVENT_TAB_OPENED {
            onTabOpened?(session)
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
private let onClientEvent: @convention(c) (UnsafeMutableRawPointer?, UInt32, UInt64) -> Void = {
    userdata, event, session in
    let number = UInt(bitPattern: userdata)
    DispatchQueue.main.async {
        MainActor.assumeIsolated { ConnectionBox.shared.connections[number]?.handle(event: event, session: session) }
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
    private static let service = "dev.agentterm.AgentTerm2.remote"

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
                "On the other computer, click the pairing button at the right of a window's titlebar and choose Copy Pairing Link. Paste the link here, or type its Tailscale name and the code."
        )
        connectButton.isEnabled = true
        // A code works once: an old one in the field is never the right one.
        codeField.stringValue = ""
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
        statusLabel.textColor = .secondaryLabelColor
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "Computer:")), addressField],
            [NSTextField(labelWithString: String(localized: "Code:")), codeField],
        ])
        grid.column(at: 0).xPlacement = .trailing
        addressField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        codeField.widthAnchor.constraint(equalToConstant: 100).isActive = true
        let stack = NSStackView(views: [statusLabel, grid, connectButton])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        statusLabel.widthAnchor.constraint(equalToConstant: 400).isActive = true
        window?.contentView = stack
    }

    /// A pasted pairing link fills both fields.
    func controlTextDidChange(_ notification: Notification) {
        guard let link = URLComponents(string: addressField.stringValue.trimmingCharacters(in: .whitespaces)),
            link.scheme == "agentterm2", link.host == "pair"
        else { return }
        let items = link.queryItems ?? []
        if let address = items.first(where: { $0.name == "address" })?.value { addressField.stringValue = address }
        if let code = items.first(where: { $0.name == "code" })?.value { codeField.stringValue = code }
    }

    @objc private func pairClicked() {
        let address = addressField.stringValue.trimmingCharacters(in: .whitespaces)
        let code = codeField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty, !code.isEmpty else { return }
        pairing?.close()
        guard let connection = RemoteConnection.pair(address: address, code: code) else {
            statusLabel.stringValue = String(localized: "That address cannot be used.")
            return
        }
        pairing = connection
        connectButton.isEnabled = false
        statusLabel.stringValue = String(localized: "Connecting to \(address)…")
        connection.onPaired = { [weak self] result in
            guard let self else { return }
            self.connectButton.isEnabled = true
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
        connection.onTabOpened = { [weak self, weak connection] session in
            guard let self, let connection else { return }
            connection.onTabOpened = nil
            self.openTab?(connection, session)
        }
        connection.openTab(cols: 80, rows: 24)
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

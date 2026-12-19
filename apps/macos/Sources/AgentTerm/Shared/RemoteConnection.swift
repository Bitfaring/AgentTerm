import CAtFFI
import Security

#if canImport(AppKit)
    import AppKit
#else
    import UIKit
#endif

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
        let name = deviceName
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
        guard let token = TokenStore.token(for: computer.id) else { return nil }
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

    struct Device: Equatable {
        let id: String
        let name: String
        let kind: String
        let lastSeen: Date?
        var isConnected = false
        /// Tabs it shows now.
        var viewing = 0
        /// The session of a tab it is using now (it sets its grid); 0 for none.
        var driving: UInt64 = 0

        /// What it does now, with `tabs` to name the tab it uses; nil while it is not connected.
        func activity(tabs: [Tab]) -> String? {
            guard isConnected else { return nil }
            if driving != 0 {
                let title = tabs.first { $0.session == driving }?.title ?? ""
                return title.isEmpty
                    ? String(localized: "Connected · using a tab")
                    : String(localized: "Connected · using “\(title)”")
            }
            switch viewing {
            case 0: return String(localized: "Connected")
            case 1: return String(localized: "Connected · watching 1 tab")
            default: return String(localized: "Connected · watching \(viewing) tabs")
            }
        }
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
                    lastSeen: device.last_seen == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(device.last_seen)),
                    isConnected: device.connected, viewing: Int(device.viewing), driving: device.driving)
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
            TokenStore.setToken(token, for: id)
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

func takeClientString(_ string: AtString) -> String {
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
        TokenStore.deleteToken(for: computer.id)
        connections.removeValue(forKey: computer.id)?.close()
    }

    /// The connection to `computer` if one is open, without opening one.
    func existingConnection(to computer: PairedComputer) -> RemoteConnection? {
        connections[computer.id]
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

/// Device tokens: each opens a shell on another computer.
///
/// On a Mac they are in `~/.agentterm/tokens.json`, readable by the user alone (owner, 2026-12-19),
/// as `~/.ssh` keeps keys: the keychain asks again for every new signature of a development build,
/// and blocks the app while it asks. On iPhone and iPad they stay in the keychain, which never asks.
enum TokenStore {
    /// Per build (bundle id), so a development build never reads the released one's tokens.
    private static let buildID = Bundle.main.bundleIdentifier ?? "agentterm.unbundled"

    #if os(macOS)
        private static let releaseID = "dev.agentterm.AgentTerm2"

        /// `~/.agentterm` for the release, a folder of its own under it for any other build.
        private static var folder: URL {
            let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".agentterm")
            return buildID == releaseID ? home : home.appendingPathComponent("builds/\(buildID)")
        }

        private static var file: URL { folder.appendingPathComponent("tokens.json") }

        private static func readAll() -> [String: String] {
            guard let data = try? Data(contentsOf: file) else { return [:] }
            do {
                return try JSONDecoder().decode([String: String].self, from: data)
            } catch {
                NSLog("AgentTerm: \(file.path) could not be read: \(error)")
                return [:]
            }
        }

        private static func writeAll(_ tokens: [String: String]) {
            let manager = FileManager.default
            do {
                try manager.createDirectory(
                    at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                // Only the user can read it, from the moment it exists: written beside, then moved.
                let partial = folder.appendingPathComponent(".tokens.json.partial")
                try? manager.removeItem(at: partial)
                guard
                    manager.createFile(
                        atPath: partial.path, contents: try JSONEncoder().encode(tokens),
                        attributes: [.posixPermissions: 0o600])
                else {
                    NSLog("AgentTerm: \(partial.path) could not be written")
                    return
                }
                guard rename(partial.path, file.path) == 0 else {
                    NSLog("AgentTerm: \(file.path) could not be replaced: \(String(cString: strerror(errno)))")
                    return
                }
            } catch {
                NSLog("AgentTerm: keeping device tokens in \(file.path) failed: \(error)")
            }
        }

        static func setToken(_ token: String, for id: String) {
            var tokens = readAll()
            tokens[id] = token
            writeAll(tokens)
        }

        static func token(for id: String) -> String? { readAll()[id] }

        static func deleteToken(for id: String) {
            var tokens = readAll()
            guard tokens.removeValue(forKey: id) != nil else { return }
            writeAll(tokens)
        }
    #else
        private static let service = buildID + ".remote"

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
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data
            else {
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
    #endif
}

/// What this device is called on the computers it pairs with.
@MainActor
private var deviceName: String {
    #if canImport(AppKit)
        Host.current().localizedName ?? "Mac"
    #else
        UIDevice.current.name
    #endif
}

/// What an `agentterm://pair` link carries: scanned from a QR code, pasted, or opened.
struct PairingRequest: Equatable {
    let address: String
    let code: String
    /// The host's id and name, when the link has them.
    let hostID: String?
    let name: String?

    /// Nil when `text` is not such a link.
    init?(link text: String) {
        guard let link = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
            link.scheme == "agentterm", link.host == "pair"
        else { return nil }
        let items = link.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let address = value("address"), let code = value("code") else { return nil }
        self.address = address
        self.code = code
        hostID = value("id")
        name = value("name")
    }
}

extension Optional where Wrapped == String {
    func withOptionalCString<Result>(_ body: (UnsafePointer<CChar>?) -> Result) -> Result {
        switch self {
        case .some(let string): return string.withCString(body)
        case .none: return body(nil)
        }
    }
}

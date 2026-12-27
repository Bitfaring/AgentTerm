#if os(macOS)
import AgentTermProtocol
import Foundation
import Network

/// The ways a device reaches this Mac: which the user turned on, and a
/// listener on each of their addresses, as the interfaces come and go.
/// Used on the host's queue, but where it says otherwise.
final class RemoteListeners {
    private let configuration: HostServer.Configuration
    private let queue: DispatchQueue
    /// The port the loopback listener got, the same on every address.
    var port: UInt16 = 0

    /// A device connects, and the way it came.
    var accept: (NWConnection, RemoteWay) -> Void = { _, _ in }
    /// A way was turned off: who came that way goes too.
    var turnedOff: (RemoteWay) -> Void = { _ in }
    /// How each way is doing, when it was asked or changed, and where the
    /// host is listening of them.
    var told: ([RemoteWayState], [MacRoute]) -> Void = { _, _ in }
    /// An address cannot be listened on, and that this is over, by its id.
    var failed: (PartFailure) -> Void = { _ in }
    var recovered: (String) -> Void = { _ in }

    private var listeners: [String: NWListener] = [:]
    /// The way each address that is listened on belongs to.
    private var listenerWays: [String: RemoteWay] = [:]
    /// The failures told of listeners, by address, until they listen.
    private var failures: [String: String] = [:]
    /// What the user chose, for the ways they chose about.
    private var choices: [RemoteWay: Bool] = [:]
    /// The addresses at the last look.
    private var lastAddresses: [RemoteWay: [String]] = [:]

    /// Whether this Mac listens that way.
    /// Every way until the user says otherwise (the owner's decision,
    /// 2026-12-27): pairing then needs no setting up on this Mac. Only who
    /// has a code or was paired gets an answer, and all of it is sealed.
    private func isOn(_ way: RemoteWay) -> Bool { choices[way] ?? true }
    private var timer: DispatchSourceTimer?

    init(configuration: HostServer.Configuration, queue: DispatchQueue) {
        self.configuration = configuration
        self.queue = queue
    }

    /// Listens where it should from now on, looking again every so often.
    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: configuration.tailscaleInterval, leeway: HostServer.leeway(of: configuration.tailscaleInterval))
        // Tailscale is asked which address is its own off the queue, as its
        // command takes a moment (#268).
        timer.setEventHandler { [weak self] in
            DispatchQueue.global().async {
                guard let self else { return }
                let addresses = self.addresses()
                self.queue.async {
                    let isChanged = addresses != self.lastAddresses
                    self.sync(addresses)
                    // A device learns while it is connected where else it
                    // finds this Mac: later it may be out of reach.
                    if isChanged { self.tell() }
                }
            }
        }
        self.timer = timer
        timer.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        listeners.values.forEach { $0.cancel() }
        listeners.removeAll()
        listenerWays.removeAll()
    }

    /// A listener for the apps' WebSocket, on this Mac's own address too.
    static func listener(on host: String, port: UInt16, accept: @escaping (NWConnection) -> Void) throws -> NWListener {
        let listener = try NWListener(using: parameters(host: host, port: port))
        listener.newConnectionHandler = accept
        return listener
    }

    private static func parameters(host: String, port: UInt16) -> NWParameters {
        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        webSocket.maximumMessageSize = 4 * 1024 * 1024
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
        parameters.requiredLocalEndpoint = .hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? .any
        )
        return parameters
    }

    /// Reads which ways the user chose: where the file went when it could
    /// not be read, so that it is not written over.
    func load() -> URL? {
        guard let file = configuration.remoteWaysFile, let data = try? Data(contentsOf: file) else { return nil }
        if let read = try? JSONDecoder().decode([String: Bool].self, from: data) {
            for (name, on) in read { if let way = RemoteWay(rawValue: name) { choices[way] = on } }
            return nil
        }
        // Protocol 46 kept the ways that were on. Only Tailscale was on by
        // itself then: that it is missing was the user's choice, that
        // another is was not.
        if let read = try? JSONDecoder().decode([String].self, from: data) {
            for way in read.compactMap(RemoteWay.init(rawValue:)) { choices[way] = true }
            if choices[.tailscale] == nil { choices[.tailscale] = false }
            return nil
        }
        return StateFile.setAside(file)
    }

    func set(_ way: RemoteWay, on: Bool) {
        choices[way] = on
        if let file = configuration.remoteWaysFile {
            do {
                try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: choices.map { ($0.key.rawValue, $0.value) })).write(to: file, options: .atomic)
            } catch {
                NSLog("agenttermd: which ways to listen could not be saved: \(error.localizedDescription)")
            }
        }
        if !on {
            // At once, not at the next look: who came that way goes too.
            for (address, own) in listenerWays where own == way { stopListening(on: address) }
            turnedOff(way)
        }
        tell()
    }

    /// Looks at each way off the queue, as Tailscale's command takes a
    /// moment, listens where it should, and tells the Mac's own apps.
    func tell() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let addresses = self.addresses()
            let states = self.states(addresses)
            self.queue.async {
                self.sync(addresses)
                let states = states.map { state in
                    var state = state
                    state.on = self.isOn(state.way)
                    return state
                }
                let listened = Set(self.listenerWays.values)
                self.told(states, states.compactMap(\.route).filter { listened.contains($0.way) })
            }
        }
    }

    /// This Mac's addresses, by way, whether listened on or not. Off the queue.
    private func addresses() -> [RemoteWay: [String]] {
        guard configuration.listenOnTailscale else { return [:] }
        let tailscale = configuration.tailscaleAddress.map { $0() } ?? Tailscale.ipv4Address(own: Tailscale.ownAddresses())
        return [
            .local: configuration.localAddresses.map { $0() } ?? LocalNetwork.addresses(),
            .tailscale: tailscale.map { [$0] } ?? [],
        ]
    }

    private func states(_ addresses: [RemoteWay: [String]]) -> [RemoteWayState] {
        RemoteWay.allCases.map { way in
            let address = addresses[way]?.first
            switch way {
            case .local:
                // By its name, which stays when the address changes.
                let host = address.map { configuration.localAddresses == nil ? LocalNetwork.hostName() ?? $0 : $0 }
                return RemoteWayState(way: way, on: false, readiness: host == nil ? .notConnected : .ready, host: host)
            case .tailscale:
                if configuration.tailscaleAddress != nil, let address { return RemoteWayState(way: way, on: false, readiness: .ready, host: address) }
                switch Tailscale.status() {
                case .ready(let host): return RemoteWayState(way: way, on: false, readiness: .ready, host: host)
                case .notInstalled: return RemoteWayState(way: way, on: false, readiness: .notInstalled)
                case .needsLogin: return RemoteWayState(way: way, on: false, readiness: .needsLogin)
                case .notConnected: return RemoteWayState(way: way, on: false, readiness: .notConnected)
                }
            }
        }
    }

    private func stopListening(on address: String) {
        listeners.removeValue(forKey: address)?.cancel()
        listenerWays[address] = nil
        recover(on: address)
    }

    /// Keeps a listener on each address of the ways that are on, following
    /// the interfaces as they come up, go away or change address.
    private func sync(_ addresses: [RemoteWay: [String]]) {
        lastAddresses = addresses
        var wanted: [String: RemoteWay] = [:]
        for way in RemoteWay.allCases where isOn(way) { for address in addresses[way] ?? [] { wanted[address] = way } }
        for (address, way) in listenerWays where wanted[address] != way { stopListening(on: address) }
        // An address that is gone is no fault of the host's (a way's own
        // state is said where it is shown).
        for address in failures.keys where wanted[address] == nil { recover(on: address) }
        for (address, way) in wanted where listeners[address] == nil { listen(on: address, way: way) }
    }

    private func listen(on address: String, way: RemoteWay) {
        let listener: NWListener
        do {
            listener = try Self.listener(on: address, port: port) { [weak self] in self?.accept($0, way) }
        } catch {
            return fail(on: address, way: way, String(describing: error))
        }
        listeners[address] = listener
        listenerWays[address] = way
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener else { return }
            switch state {
            case .ready:
                self.recover(on: address)
            case .failed(let error), .waiting(let error):
                // Tried again at the next look; said once meanwhile (#274).
                listener.cancel()
                if self.listeners[address] === listener {
                    self.listeners[address] = nil
                    self.listenerWays[address] = nil
                }
                self.fail(on: address, way: way, error.localizedDescription)
            default:
                break
            }
        }
        listener.start(queue: queue)
    }

    /// Said to every client once, not at every try (#274).
    private func fail(on address: String, way: RemoteWay, _ reason: String) {
        guard failures[address] == nil else { return }
        let failure = PartFailure(part: .listener, name: way == .tailscale ? address : "\(way.name) \(address)", at: configuration.now(), restarted: false, reason: "\(reason).")
        failures[address] = failure.id
        failed(failure)
    }

    /// It listens, or has nothing to listen on: what was told is taken back.
    private func recover(on address: String) {
        guard let id = failures.removeValue(forKey: address) else { return }
        recovered(id)
    }
}
#endif

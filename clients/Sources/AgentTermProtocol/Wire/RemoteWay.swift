import Foundation

/// How a device reaches a Mac. The app finds the one that works.
public enum RemoteWay: String, Codable, CaseIterable, Sendable {
    /// Directly, on the same Wi-Fi or wired network.
    case local
    /// Over Tailscale, from anywhere.
    case tailscale

    public var name: String {
        switch self {
        case .local: return "Local Network"
        case .tailscale: return "Tailscale"
        }
    }

    /// What to look at when the Mac does not answer this way.
    public func advice(device: String, mac: String) -> String {
        switch self {
        case .local: return "Check that \(device) and \(mac) are on the same network, and that \(device) may use the local network in its privacy settings."
        case .tailscale: return "Check that Tailscale is connected on \(device) and on \(mac)."
        }
    }

    /// The same for a Mac that was tried by several.
    public static func advice(_ ways: [RemoteWay], device: String, mac: String) -> String {
        guard ways.count > 1 else { return (ways.first ?? .tailscale).advice(device: device, mac: mac) }
        let names = ways.map(\.name)
        let checks = ways.map { way in
            switch way {
            case .local: return "that both are on the same network"
            case .tailscale: return "that Tailscale is connected on both"
            }
        }
        return "\(mac) was tried over \(names.dropLast().joined(separator: ", ")) and \(names.last!). Check \(checks.joined(separator: ", or ")). One is enough."
    }

    /// Whether what is said this way must be sealed by AgentTerm itself. On
    /// Tailscale it is asked for too, but a host of an earlier release may
    /// do without: only the user's own devices are there, and Tailscale
    /// seals from device to device. A local network has others on it.
    public var needsChannel: Bool { self != .tailscale }
}

/// A name or address a Mac is reached by, and the way it belongs to.
public struct MacRoute: Codable, Equatable, Sendable {
    public var way: RemoteWay
    public var host: String

    public init(way: RemoteWay, host: String) {
        self.way = way
        self.host = host
    }

    /// In the order they are tried: the shortest way first.
    public static func inOrder(_ routes: [MacRoute]) -> [MacRoute] {
        RemoteWay.allCases.flatMap { way in routes.filter { $0.way == way } }
    }
}

/// What a way is like on a Mac now.
public struct RemoteWayState: Codable, Equatable, Sendable {
    public enum Readiness: String, Codable, Sendable {
        case ready
        /// Its app is not on this Mac.
        case notInstalled
        /// Its app is there, with nobody signed in.
        case needsLogin
        /// Signed in and off, or, for the local network, no network.
        case notConnected
    }

    public var way: RemoteWay
    /// Whether the user has this Mac listen this way.
    public var on: Bool
    public var readiness: Readiness
    /// The name or address a device reaches this Mac by; nil unless ready.
    public var host: String?

    /// Where a device reaches the Mac this way now; nil while it cannot.
    public var route: MacRoute? {
        guard on, readiness == .ready, let host else { return nil }
        return MacRoute(way: way, host: host)
    }

    public init(way: RemoteWay, on: Bool, readiness: Readiness, host: String? = nil) {
        self.way = way
        self.on = on
        self.readiness = readiness
        self.host = host
    }
}

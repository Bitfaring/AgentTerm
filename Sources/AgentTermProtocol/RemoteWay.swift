import Foundation

/// How a device reaches a Mac, chosen by the user when they pair.
public enum RemoteWay: String, Codable, CaseIterable, Sendable {
    /// Directly, on the same Wi-Fi or wired network.
    case local
    /// Over Tailscale, from anywhere.
    case tailscale
    /// Over Cloudflare Mesh, from anywhere.
    case mesh

    public var name: String {
        switch self {
        case .local: return "Local Network"
        case .tailscale: return "Tailscale"
        case .mesh: return "Cloudflare Mesh"
        }
    }

    /// When to choose it, in a line under its name.
    public var summary: String {
        switch self {
        case .local: return "On the same Wi-Fi or wired network. Nothing else to install."
        case .tailscale: return "From anywhere, with the Tailscale app signed in to the same account on both devices."
        case .mesh: return "From anywhere, with the Cloudflare One Client signed in to the same organization on both devices."
        }
    }

    /// What to look at when the Mac does not answer this way.
    public func advice(device: String, mac: String) -> String {
        switch self {
        case .local: return "Check that \(device) and \(mac) are on the same network, and that \(device) may use the local network in its privacy settings."
        case .tailscale: return "Check that Tailscale is connected on \(device) and on \(mac)."
        case .mesh: return "Check that the Cloudflare One Client is connected on \(device) and on \(mac)."
        }
    }

    /// Whether what is said this way must be sealed by AgentTerm itself. On
    /// Tailscale it is asked for too, but a host of an earlier release may
    /// do without: only the user's own devices are there, and Tailscale
    /// seals from device to device. A local network has others on it, and
    /// Cloudflare opens what its Mesh carries.
    public var needsChannel: Bool { self != .tailscale }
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

    public init(way: RemoteWay, on: Bool, readiness: Readiness, host: String? = nil) {
        self.way = way
        self.on = on
        self.readiness = readiness
        self.host = host
    }
}

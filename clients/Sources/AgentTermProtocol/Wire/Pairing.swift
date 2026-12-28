import Foundation

/// What an iPhone needs to reach a host and pair with it. Encoded as an
/// `agentterm://pair` URL and shown as a QR code by the macOS app.
///
/// The code is not a credential to keep: it works once, for a few minutes,
/// and is traded for a token that belongs to the device.
/// What the iPhone asks before pairing from a link opened from elsewhere
/// (#279): a web page or another app can open one.
public enum PairingWords {
    public static func askTitle(_ info: PairingInfo) -> String { "Pair with “\(info.name)”?" }
    public static func askMessage(_ info: PairingInfo) -> String {
        "A link asks to pair this device with \(info.host), port \(info.port). Pair only with a computer of yours that is showing a pairing code now."
    }
    public static let pair = "Pair"
}

public struct PairingInfo: Equatable, Sendable {
    /// The name or address the Mac is reached by, on the way chosen.
    public var host: String
    public var port: UInt16
    public var code: String
    /// Human readable name of the Mac.
    public var name: String
    /// The way that name belongs to.
    public var way: RemoteWay
    /// The other ways the Mac is reached by: one code holds them all, and
    /// the device takes the one that works where it is.
    public var others: [MacRoute]

    public var routes: [MacRoute] { [MacRoute(way: way, host: host)] + others }

    public init(host: String, port: UInt16, code: String, name: String, way: RemoteWay = .tailscale, others: [MacRoute] = []) {
        self.way = way
        self.others = others
        self.host = host
        self.port = port
        self.code = code
        self.name = name
    }

    public var url: URL {
        var c = URLComponents()
        c.scheme = AppChannel.current.linkScheme
        c.host = "pair"
        c.queryItems = [
            URLQueryItem(name: "host", value: host),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "name", value: name),
        ]
        // Left out for Tailscale: a link of an earlier release says none.
        if way != .tailscale { c.queryItems?.append(URLQueryItem(name: "way", value: way.rawValue)) }
        c.queryItems? += others.map { URLQueryItem(name: "also", value: "\($0.way.rawValue):\($0.host)") }
        return c.url!
    }

    public init?(url: URL) {
        // A link of either channel is understood: a development app can be
        // paired with a released Mac app and the other way round.
        guard let scheme = url.scheme, AppChannel.linkSchemes.contains(scheme), url.host == "pair",
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let host = value("host"), !host.isEmpty,
            let port = value("port").flatMap(UInt16.init),
            let code = value("code"), !code.isEmpty
        else { return nil }
        // A way this release does not know is not taken for another.
        guard let way = value("way").map(RemoteWay.init(rawValue:)) ?? .tailscale else { return nil }
        // One this release does not know is left out: there are others.
        let others = items.filter { $0.name == "also" }.compactMap { item -> MacRoute? in
            let parts = (item.value ?? "").split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let way = RemoteWay(rawValue: parts[0]) else { return nil }
            return MacRoute(way: way, host: parts[1])
        }
        self.init(host: host, port: port, code: code, name: value("name") ?? host, way: way, others: others)
    }
}

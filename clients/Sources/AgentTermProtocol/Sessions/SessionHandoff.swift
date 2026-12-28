import Foundation

public enum HandoffWords {
    public static func notPaired(_ mac: String) -> String { "That session runs on \(mac), which this device is not paired with." }
}

/// The session in front, as Handoff takes it from the Mac's app to the
/// iPhone's and back. Only which one it is: what it shows comes from its
/// Mac, for a device that is paired with it.
public struct SessionHandoff: Equatable, Sendable {
    /// Each build's own, so that a development build never opens in the
    /// released app. The bundles declare it (NSUserActivityTypes).
    public static let activityType = AppChannel.current.bundleIdentifier + ".session"

    private static let macKey = "mac"
    private static let sessionKey = "session"

    /// The name of the Mac it runs on.
    public var mac: String
    /// Its name in a `TabLayout`, which no other session has.
    public var session: String

    public init(mac: String, session: SessionInfo) {
        self.mac = mac
        self.session = session.layoutID
    }

    public init?(_ userInfo: [AnyHashable: Any]?) {
        guard let mac = userInfo?[Self.macKey] as? String, let session = userInfo?[Self.sessionKey] as? String, SessionInfo.isLayoutID(session) else { return nil }
        self.mac = mac
        self.session = session
    }

    public var userInfo: [String: String] { [Self.macKey: mac, Self.sessionKey: session] }

    public func session(in sessions: [SessionInfo]) -> SessionInfo? { sessions.first { $0.layoutID == session } }
}

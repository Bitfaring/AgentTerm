import Foundation

// Settings the host keeps, so the Mac and the iPhone show and change the same.

/// How the Mac is kept awake while sessions are running.
public struct KeepAwakeOptions: Codable, Equatable, Sendable {
    /// Keep the display on too, not only the Mac.
    public var display: Bool
    /// Only while the Mac is plugged in.
    public var onlyOnPower: Bool
    /// How long a switch-on lasts, in minutes. Nil: until it is turned off.
    public var minutes: Int?
    /// When the hold that is on now ends. The host sets it.
    public var until: Date?
    /// Only while an agent is working (#7): a shell, an agent that waits or
    /// is done, holds nothing.
    public var onlyWhileWorking: Bool

    public init(display: Bool = false, onlyOnPower: Bool = false, minutes: Int? = nil, until: Date? = nil, onlyWhileWorking: Bool = false) {
        self.display = display
        self.onlyOnPower = onlyOnPower
        self.minutes = minutes
        self.until = until
        self.onlyWhileWorking = onlyWhileWorking
    }

    private enum CodingKeys: String, CodingKey { case display, onlyOnPower, minutes, until, onlyWhileWorking }

    /// Settings saved before an option was added read with it off.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        display = try container.decodeIfPresent(Bool.self, forKey: .display) ?? false
        onlyOnPower = try container.decodeIfPresent(Bool.self, forKey: .onlyOnPower) ?? false
        minutes = try container.decodeIfPresent(Int.self, forKey: .minutes)
        until = try container.decodeIfPresent(Date.self, forKey: .until)
        onlyWhileWorking = try container.decodeIfPresent(Bool.self, forKey: .onlyWhileWorking) ?? false
    }

    /// The lengths offered: until turned off, one hour, two, four, eight.
    public static let durations: [Int?] = [nil, 60, 120, 240, 480]

    /// "Until turned off", "1 hour", "2 hours", "45 minutes".
    public static func label(minutes: Int?) -> String {
        guard let minutes else { return "Until turned off" }
        if minutes % 60 == 0 { return minutes == 60 ? "1 hour" : "\(minutes / 60) hours" }
        return "\(minutes) minutes"
    }
}

/// A switch that stands for something only while the switch it depends on
/// is on, as "Notify me when the app is closed" under the app's notifications
/// (#211), and only while the system and the build let it work (#212).
/// While either stops it, it shows off, whatever it keeps (principle 3),
/// and cannot be changed; what it keeps is the user's own and stays, to be
/// shown again once nothing stops it.
public struct DependentSwitch: Equatable, Sendable {
    /// What the user chose for it, as it is kept.
    public var stored: Bool
    /// Whether the switch it depends on is on.
    public var dependsOn: Bool
    /// What stops it in the system or the build (#212), in words for the
    /// user shown beside it; nil while nothing does.
    public var stoppedBy: String?

    public init(stored: Bool, dependsOn: Bool = true, stoppedBy: String? = nil) {
        self.stored = stored
        self.dependsOn = dependsOn
        self.stoppedBy = stoppedBy
    }

    /// What the switch shows.
    public var shown: Bool { isEnabled && stored }
    /// Whether it can be changed from the screen.
    public var isEnabled: Bool { dependsOn && stoppedBy == nil }

    /// The iPhone's "Notify me when the app is closed": under the app's
    /// notifications, only in the released build, the one with push, and
    /// only while iOS lets the app notify (#213). A build with no push
    /// says that first: allowing notifications would not help it.
    public static func pushAlso(stored: Bool, notifications: Bool, channel: AppChannel, allowed: Bool = true) -> DependentSwitch {
        let stoppedBy = channel != .release ? PushWords.notInThisBuild : allowed ? nil : PushWords.notAllowed
        return DependentSwitch(stored: stored, dependsOn: notifications, stoppedBy: stoppedBy)
    }

    /// The iPhone's Live Activity switch: only while iOS lets the app show
    /// Live Activities (`ActivityAuthorizationInfo.areActivitiesEnabled`).
    public static func liveActivity(stored: Bool, allowed: Bool) -> DependentSwitch {
        DependentSwitch(stored: stored, stoppedBy: allowed ? nil : AgentsStatus.notAllowed)
    }
}

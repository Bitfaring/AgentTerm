import Foundation

/// How long the iPhone waits before it tries a computer again that it lost
/// or could not reach. It keeps a connection to every paired computer, and
/// one that is switched off for days must not cost what one in use does.
public enum RetryPace {
    /// Most drops are over as soon as they are noticed.
    public static let first: TimeInterval = 0.5
    /// While someone looks at a session of that computer.
    public static let watched: TimeInterval = 3
    public static let longest: TimeInterval = 30

    /// - Parameter failures: how many tries have failed since it last worked.
    public static func delay(after failures: Int, isWatched: Bool) -> TimeInterval {
        guard failures > 0 else { return first }
        guard !isWatched else { return watched }
        return min(longest, watched * pow(2, Double(min(failures, 10) - 1)))
    }
}

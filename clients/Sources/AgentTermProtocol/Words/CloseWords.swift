import Foundation

/// What the apps ask before ending a session: in the same words on the Mac
/// and on the iPhone (principle 9). It ends that session alone (the owner's
/// decision, 2026-12-27).
public enum CloseWords {
    /// The question before a session is ended.
    public static func endQuestion(_ name: String) -> String { "End \(name)?" }

    /// What ending it does.
    public static let endMessage = "The program running in it is stopped."

    public static let endButton = "End Session"
}

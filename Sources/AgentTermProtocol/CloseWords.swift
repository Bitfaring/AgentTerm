import Foundation

/// What the apps ask before closing the Shells tab and all it holds, and
/// before ending an agent with the shells beside it (#145): in the same
/// words on the Mac and on the iPhone (principle 9).
public enum CloseWords {
    /// The question before a session is ended.
    public static func endQuestion(_ name: String) -> String { "End \(name)?" }

    /// What ending it does: an agent's shells go with it.
    public static func endMessage(shells: Int) -> String {
        let stopped = "The program running in it is stopped."
        guard shells > 0 else { return stopped }
        return "\(stopped) Its \(count(shells)) \(shells == 1 ? "is" : "are") closed with it."
    }

    public static let endButton = "End Session"

    /// The question before the Shells tab is closed: "End 3 shells?".
    public static func shellsQuestion(count: Int) -> String { "End \(Self.count(count))?" }
    /// What closing it does.
    public static let shellsMessage = "Every shell of the Shells tab is ended, and what runs in them is stopped."
    /// The button that does it: "End 3 Shells".
    public static func shellsButton(count: Int) -> String { count == 1 ? "End Shell" : "End \(count) Shells" }
    /// The tab's menu item and its ×'s help: what closing it does.
    public static let shellsAction = "End Shells"

    private static func count(_ number: Int) -> String { number == 1 ? "1 shell" : "\(number) shells" }
}

import Foundation

/// The tab of the Mac's strip that holds the user's own shells, one a folder
/// (#127). An agent's own shells are in its tab instead. What both apps call
/// it is written here, once.
public enum ShellsTab {
    public static let title = "Shells"
    /// The symbol shown beside its name.
    public static let symbol = "terminal"

    /// What it says to assistive tools: its name, and how many it holds
    /// when there are several ("Shells, 3 shells").
    public static func spoken(_ count: Int) -> String { count > 1 ? "\(title), \(count) shells" : title }

    /// Its name with how many it holds, as its tab shows it: "Shells (2)".
    public static func label(_ count: Int) -> String { count > 1 ? "\(title) (\(count))" : title }
}

/// What an agent itself is called beside its own shells: the first item of
/// its row on the Mac, a part of its screen on the iPhone. Never its name,
/// which its tab says already (#146).
public enum AgentPartWords {
    public static let agent = "Agent"
}

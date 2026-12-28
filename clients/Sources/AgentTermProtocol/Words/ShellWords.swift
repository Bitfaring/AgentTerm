import Foundation

/// What Settings > Shell says on every device (principle 9). A host on
/// Windows has no login shell, so none is named.
public enum ShellWords {
    public static let commands = "It does not change a session that runs a command, an agent's."

    // How the terminals look, each device's own.
    public static let terminal = "Terminal"
    public static let font = "Font"
    public static let systemFont = "System monospaced"
    public static let size = "Size"
    public static let cursor = "Cursor"
    public static let blinks = "Blinks"
    public static let scrollsBack = "Scrolls back"
    public static func lines(_ count: Int) -> String { "\(count.formatted()) lines" }
    /// A program that is not among the shells listed.
    public static let other = "Other…"

    /// The choice of whatever shell the host starts by itself.
    public static func usual(_ path: String) -> String { "Usual shell (\(HostPath.name(path)))" }
}

/// A path of the host's own, which may be of another system than this device.
public enum HostPath {
    /// The last part of it. `\` parts only a path of Windows: elsewhere it can be in a file's name.
    public static func name(_ path: String) -> String {
        guard isOfWindows(path) else { return (path as NSString).lastPathComponent }
        return path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? path
    }

    private static func isOfWindows(_ path: String) -> Bool {
        if path.hasPrefix("\\\\") { return true }
        let start = Array(path.unicodeScalars.prefix(2))
        return start.count == 2 && start[1] == ":" && start[0].isASCII && start[0].properties.isAlphabetic
    }
}

import Foundation

/// How the host starts a shell (Settings > Shell): which program, and what
/// is run in it first. The host keeps it, so that a shell started from any
/// device is started the same way.
public struct ShellSettings: Codable, Equatable, Sendable {
    /// The program of a new shell; nil for the user's login shell. A
    /// session that runs a command, an agent's above all, is started by the
    /// login shell all the same.
    public var program: String?
    /// Typed into each shell the user opens, with Return, once it shows its
    /// prompt; "" for none.
    public var startup: String

    public init(program: String? = nil, startup: String = "") {
        self.program = program
        self.startup = startup
    }
}

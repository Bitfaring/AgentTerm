import Foundation

extension SessionInfo {
    /// Beside which agent this shell was opened, for the lists: the name of
    /// the agent's session, or that its agent has ended. Nil for a session
    /// opened by itself.
    public func openedByName(among sessions: [SessionInfo]) -> String? {
        guard let openedBy else { return nil }
        return sessions.first { $0.id == openedBy }?.displayName ?? "an agent that has ended"
    }
}

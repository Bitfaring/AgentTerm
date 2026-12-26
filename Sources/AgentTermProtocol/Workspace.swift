import Foundation

/// A conversation with an agent, found in that agent's own files: what a
/// session is named after, and where its usage is read.
public struct Conversation: Codable, Identifiable, Equatable, Sendable {
    /// Agent id: "claude", "codex", "agy" or "copilot".
    public var agent: String
    /// The agent's own identifier for the conversation.
    public var sessionID: String
    public var title: String
    public var updatedAt: Date
    /// Directory the conversation ran in.
    public var cwd: String
    /// File on the host holding the conversation's messages, when the agent
    /// keeps one that can be read.
    public var source: String?
    /// When the conversation began, where the agent's files tell.
    public var startedAt: Date?

    public var id: String { agent + ":" + sessionID }

    public init(
        agent: String, sessionID: String, title: String, updatedAt: Date, cwd: String,
        source: String? = nil, startedAt: Date? = nil
    ) {
        self.agent = agent
        self.sessionID = sessionID
        self.title = title
        self.updatedAt = updatedAt
        self.cwd = cwd
        self.source = source
        self.startedAt = startedAt
    }

}

/// The folders inside one folder on the host, for picking where to work.
public struct DirectoryListing: Codable, Equatable, Sendable {
    public var path: String
    /// `nil` at the root.
    public var parent: String?
    /// Names of the folders inside, without hidden ones.
    public var folders: [String]
    /// True when this is the user's home folder.
    public var isHome: Bool

    public init(path: String, parent: String?, folders: [String], isHome: Bool) {
        self.path = path
        self.parent = parent
        self.folders = folders
        self.isHome = isHome
    }
}

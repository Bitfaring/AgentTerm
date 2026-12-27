import Foundation

/// A project folder on the Mac with the sessions running in it.
public struct FolderGroup: Identifiable {
    /// `nil` is the home directory, offered when the Mac has no folders yet.
    public let path: String?
    public let sessions: [SessionInfo]

    public init(path: String?, sessions: [SessionInfo]) {
        self.path = path
        self.sessions = sessions
    }

    public var id: String { path ?? "~" }
    public var name: String { path.map { ($0 as NSString).lastPathComponent } ?? "Home" }
}

/// The sessions of a Mac as the iPhone lists them: by folder, in the order
/// the Mac keeps.
public struct SessionArrangement {
    let sessions: [SessionInfo]
    let layout: TabLayout
    let folders: [String]

    public init(sessions: [SessionInfo], layout: TabLayout, folders: [String]) {
        self.sessions = sessions
        self.layout = layout
        self.folders = folders
    }

    /// A folder's sessions, agents and shells alike, in the order of the
    /// Mac's strip, pinned ones first; those the arrangement has not heard
    /// of yet come last.
    public func sessions(in group: FolderGroup) -> [SessionInfo] {
        let place = Dictionary(layout.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return group.sessions.enumerated().sorted { a, b in
            (place[a.element.layoutID] ?? .max, a.offset) < (place[b.element.layoutID] ?? .max, b.offset)
        }.map(\.element)
    }

    /// The layout with a session one place up (-1) or down (+1)
    /// among those its folder shows; nil when there is no such place.
    public func moving(_ session: SessionInfo, by offset: Int, in group: FolderGroup) -> TabLayout? {
        let shown = sessions(in: group).map(\.layoutID)
        guard let index = shown.firstIndex(of: session.layoutID), shown.indices.contains(index + offset) else { return nil }
        var layout = layout
        if offset < 0 {
            layout.move(session.layoutID, before: shown[index + offset])
        } else {
            layout.move(session.layoutID, after: shown[index + offset])
        }
        return layout
    }

    public var groups: [FolderGroup] {
        var result = folders.map { folder in
            FolderGroup(path: folder, sessions: sessions.filter { $0.cwd == folder })
        }
        // Sessions started outside the listed folders still need a home.
        let known = Set(folders)
        let loose = Dictionary(grouping: sessions.filter { !known.contains($0.cwd) }, by: \.cwd)
        result += loose.keys.sorted().map { FolderGroup(path: $0, sessions: loose[$0] ?? []) }
        if result.isEmpty { result = [FolderGroup(path: nil, sessions: [])] }
        return result
    }
}

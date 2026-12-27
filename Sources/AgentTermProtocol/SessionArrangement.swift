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

/// What a folder's section lists, as the Mac's strip holds it (#127): each
/// agent in the order chosen, pinned ones first, its own shells under it;
/// then the user's shells, under a heading of their own.
public enum SessionItem: Identifiable {
    case session(SessionInfo)
    /// The heading of an agent's own shells, under it.
    case part(agent: SessionID, title: String)
    /// The heading of the user's own shells, with how many there are,
    /// as the Mac's tab of them says it.
    case heading(folder: String, count: Int)
    /// A shell an agent opened, under it.
    case shell(SessionInfo)
    /// A shell of the user's, under the Shells heading.
    case userShell(SessionInfo)

    public var id: String {
        switch self {
        case .session(let session): return session.layoutID
        case .part(let agent, let title): return "p:\(agent):\(title)"
        case .heading(let folder, _): return "h:\(folder)"
        case .shell(let shell), .userShell(let shell): return "s:" + shell.layoutID
        }
    }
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

    /// Whether a session is a shell an agent opened that still runs: shown
    /// under its agent, as on the Mac, not on its own.
    private func isCompanion(_ session: SessionInfo) -> Bool {
        // An agent's session only: one an agent typed in a shell opened is
        // the user's (#129), as on the Mac.
        session.openedBy.map { agent in sessions.contains { $0.id == agent && $0.agent != nil } } ?? false
    }

    /// An agent's own shells, in the order of the tabs.
    public func shells(of agent: SessionID) -> [SessionInfo] {
        // An agent's session only: what an agent typed in a shell opened is
        // the user's (#129), listed so, as on the Mac.
        guard sessions.contains(where: { $0.id == agent && $0.agent != nil }) else { return [] }
        let order = Dictionary(layout.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return sessions.filter { $0.openedBy == agent }.sorted { (order[$0.layoutID] ?? .max, $0.id) < (order[$1.layoutID] ?? .max, $1.id) }
    }

    private func shellItems(of agent: SessionInfo) -> [SessionItem] {
        let own = shells(of: agent.id)
        return own.isEmpty ? [] : [.part(agent: agent.id, title: ShellsTab.title)] + own.map(SessionItem.shell)
    }

    public func items(for group: FolderGroup) -> [SessionItem] {
        let own = Dictionary(group.sessions.map { ($0.layoutID, $0) }, uniquingKeysWith: { $1 })
        var items: [SessionItem] = []
        // The agents, in the order of the Mac's strip, each with its own.
        var listed: Set<String> = []
        for id in layout.order {
            guard let session = own[id], session.agent != nil, !isCompanion(session) else { continue }
            listed.insert(id)
            items.append(.session(session))
            items += shellItems(of: session)
        }
        // Agents the arrangement has not heard of yet.
        for session in group.sessions where session.agent != nil && !listed.contains(session.layoutID) && !isCompanion(session) {
            items.append(.session(session))
            items += shellItems(of: session)
        }
        let folder = group.path ?? ""
        // The user's shells of the folder, under one heading.
        let shells = group.sessions.filter { $0.agent == nil && !isCompanion($0) }
        if !shells.isEmpty { items += [.heading(folder: folder, count: shells.count)] + shells.map(SessionItem.userShell) }
        return items
    }

    /// The agents' sessions a folder shows, by their names in the layout.
    private func shown(in group: FolderGroup) -> [String] {
        items(for: group).compactMap { item in
            if case .session(let info) = item { return info.layoutID } else { return nil }
        }
    }

    /// The layout with an agent's session one place up (-1) or down (+1)
    /// among those its folder shows; nil when there is no such place.
    public func moving(_ session: SessionInfo, by offset: Int, in group: FolderGroup) -> TabLayout? {
        let shown = shown(in: group)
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

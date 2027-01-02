import Foundation

/// The sessions of a computer as the iPhone lists them: agents and shells
/// alike, in the iPhone's own order, pinned ones first.
public struct SessionArrangement {
    let sessions: [SessionInfo]
    let layout: TabLayout

    public init(sessions: [SessionInfo], layout: TabLayout) {
        self.sessions = sessions
        self.layout = layout
    }

    /// Those the arrangement has not heard of yet come last.
    public var ordered: [SessionInfo] {
        let place = Dictionary(layout.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return sessions.enumerated().sorted { a, b in
            (place[a.element.layoutID] ?? .max, a.offset) < (place[b.element.layoutID] ?? .max, b.offset)
        }.map(\.element)
    }

    /// The layout with a session one place up (-1) or down (+1) among those
    /// shown with it; nil when there is no such place.
    public func moving(_ session: SessionInfo, by offset: Int, among shown: [SessionInfo]) -> TabLayout? {
        let shown = shown.map(\.layoutID)
        guard let index = shown.firstIndex(of: session.layoutID), shown.indices.contains(index + offset) else { return nil }
        var layout = layout
        if offset < 0 {
            layout.move(session.layoutID, before: shown[index + offset])
        } else {
            layout.move(session.layoutID, after: shown[index + offset])
        }
        return layout
    }
}

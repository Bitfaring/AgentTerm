import AgentTermProtocol
import SwiftUI

/// Names of the tabs of the middle pane, as `TabLayout` knows them.
enum TabID {
    static func session(_ session: SessionInfo) -> String { session.layoutID }
}

extension AppModel {
    private static let tabLayoutKey = "tabLayout"

    static func savedTabLayout() -> TabLayout {
        guard let data = UserDefaults.standard.data(forKey: tabLayoutKey),
            let layout = try? JSONDecoder().decode(TabLayout.self, from: data)
        else { return TabLayout() }
        return layout
    }

    func saveTabLayout() {
        // Only this Mac's: another Mac's tabs are its host's to keep, and
        // must not take the place of the ones saved here.
        guard !isRemote else { return }
        if let data = try? JSONEncoder().encode(tabLayout) { UserDefaults.standard.set(data, forKey: Self.tabLayoutKey) }
    }

    /// Brings the arrangement up to date with the tabs that exist.
    /// Not before the host has said which sessions run: at launch there are
    /// none yet, and the pins and groups saved for them would be dropped.
    func syncTabs() {
        guard sessionsKnown, tabLayoutKnown else { return }
        var layout = tabLayout
        layout.sync(with: liveTabIDs)
        if layout != tabLayout { tabLayout = layout }
        syncPanes()
    }

    /// The tab shown in the middle pane.
    var frontTabID: String? {
        sessions.first { $0.id == selectedSession }.map(TabID.session)
    }

    /// The tabs on show in the pane the keyboard is in, in the order of
    /// its strip: what Command and a number counts (#69).
    var visibleTabs: [String] { stripTabs(of: paneLayout.focusedPane) }

    func session(forTab id: String) -> SessionInfo? { sessions.first { TabID.session($0) == id } }

    func tabName(_ id: String) -> String {
        if let session = session(forTab: id) { return session.displayName }
        if TabID.shellsProject(of: id) != nil { return ShellsTab.title }
        return "Tab"
    }

    func selectTab(id: String) {
        listPicked = nil
        if let session = session(forTab: id) {
            select(session: session)
        } else if TabID.shellsProject(of: id) != nil {
            selectStripTab(id)
        }
    }

    // MARK: Arranging

    func moveTab(_ id: String, before target: String?) {
        tabLayout.move(id, before: target)
    }

    /// Moves a tab one place left or right among the tabs of its pane's
    /// strip (#69), past none of another pane's.
    func moveTab(_ id: String, by offset: Int) {
        let visible = stripTabs(of: paneLayout.pane(containing: id))
        guard let index = visible.firstIndex(of: id), visible.indices.contains(index + offset) else { return }
        let neighbor = visible[index + offset]
        if offset < 0 { tabLayout.move(id, before: neighbor) } else { tabLayout.move(id, after: neighbor) }
    }

    /// A pane's tabs on show, in the order of its strip.
    func stripTabs(of pane: PaneLayout.Pane?) -> [String] {
        guard let pane else { return [] }
        let here = Set(pane.tabs)
        let live = Set(liveTabIDs)
        return tabLayout.visibleTabs(front: pane.front).filter { here.contains($0) && live.contains($0) }
    }

    func setTabPinned(_ id: String, _ pinned: Bool) {
        tabLayout.setPinned(id, pinned)
    }
}

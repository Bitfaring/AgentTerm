import AgentTermProtocol
import AppKit
import SwiftUI

/// A place in the middle of the window a click can land in (#69): the
/// project's pane, or a part of it.
enum PanePlace: Hashable {
    case pane(String)
    case part(SplitPart)
}

/// The middle of the window (#69). Each project has a strip of its own:
/// every agent and every shell of it is a tab there, at one level (the
/// owner's decision, 2026-12-27). One tab is shown, or several split
/// (`TabSplit`).
///
/// What the rest of the app calls the tab in front (`selectedSession`) is
/// the one the keyboard is in: setting it shows that tab and puts the
/// keyboard there.
extension AppModel {
    // MARK: Kept for each Mac

    private static func workspacesKey(_ mac: String?) -> String { mac.map { "paneLayouts.\($0)" } ?? "paneLayouts" }

    static func savedWorkspaces(for mac: String?) -> [String: PaneLayout] {
        UserDefaults.standard.data(forKey: workspacesKey(mac)).flatMap { try? JSONDecoder().decode([String: PaneLayout].self, from: $0) } ?? [:]
    }

    func saveWorkspaces() {
        if let data = try? JSONEncoder().encode(workspaces) { UserDefaults.standard.set(data, forKey: Self.workspacesKey(remote?.id)) }
    }

    // MARK: Projects and their tabs

    /// The project of a tab: its session's folder, as the list at the left
    /// has it.
    func project(ofTab id: String) -> String {
        guard let session = session(forTab: id) else { return "" }
        return folders.first { session.cwd == $0.path }?.path ?? ""
    }

    /// The layout of the project on show.
    var paneLayout: PaneLayout {
        get { workspaces[shownProject] ?? PaneLayout() }
        set { workspaces[shownProject] = newValue }
    }

    /// Every tab there is: each session, agent or shell.
    var liveTabIDs: [String] { sessions.map(TabID.session) }

    /// A project's tabs, in the order of its strip; one the arrangement has
    /// not heard of yet last.
    func tabs(in project: String) -> [String] {
        let listed = Set(folders.map(\.path))
        let own = sessions.filter { (listed.contains($0.cwd) ? $0.cwd : "") == project }
        return inTabOrder(own).map(TabID.session)
    }

    // MARK: Keeping up with the tabs

    /// Puts each tab in its project's layout, takes out those that are gone,
    /// and closes the parts whose tab ended.
    func syncPanes() {
        guard sessionsKnown, tabLayoutKnown else { return }
        var all = workspaces
        var parts = splits
        let projects = Set(all.keys).union([shownProject]).union(liveTabIDs.map(project(ofTab:)))
        for project in projects {
            let members = tabs(in: project)
            var layout = all[project] ?? PaneLayout()
            // One pane each: the user does not split it, and one split by
            // an earlier build is put back together, its tab in front kept.
            if layout.isSplit {
                let front = layout.focusedPane.front
                layout = PaneLayout()
                if let front { layout.show(front) }
            }
            layout.sync(with: members)
            var split = parts[project] ?? TabSplit()
            split.tidy(members: members, next: layout.focusedPane.front)
            if let front = split.focusedTab(members: members) { layout.show(front) }
            all[project] = layout
            parts[project] = members.isEmpty && split.waits.isEmpty ? nil : split
        }
        if parts != splits { splits = parts }
        if all != workspaces { workspaces = all }
        // A tab put in front before it was there comes to the front once it is.
        if let front = frontTabID {
            let project = project(ofTab: front)
            if workspaces[project]?.focusedPane.front != front { place(front) }
        }
    }

    // MARK: The tab in front

    /// The rest of the app put a tab in front: it is shown, in its project,
    /// which is shown, and the keyboard goes there.
    func frontChanged() {
        guard let front = frontTabID else { return }
        place(front)
    }

    private func place(_ id: String) {
        let project = project(ofTab: id)
        var split = splits[project] ?? TabSplit()
        split.place(id, members: tabs(in: project))
        if splits[project] != split { splits[project] = split }
        if shownProject != project { shownProject = project }
        var layout = workspaces[project] ?? PaneLayout()
        layout.show(id)
        if workspaces[project] != layout { workspaces[project] = layout }
    }

    /// Sets what the rest of the app takes for the tab in front to the one
    /// the part the keyboard is in shows, or to nothing.
    func adoptFocusedFront() {
        guard let front = tabSplit.focusedTab(members: tabs(in: shownProject)) else {
            selectedSession = nil
            return
        }
        selectTab(id: front)
    }

    /// Shows a project's tabs, as they were left: picking its folder.
    func showProject(_ project: String) {
        shownProject = project
        adoptFocusedFront()
    }

    // MARK: Clicks and the keyboard

    /// A click in the middle of the window puts the keyboard in the part it
    /// landed in.
    func paneClicked(at point: CGPoint) {
        guard place == .sessions else { return }
        for (place, frame) in paneFrames where frame.contains(point) {
            guard case .part(let part) = place else { continue }
            let members = tabs(in: shownProject)
            if tabSplit.focusedPart(members: members) != part || frontTabID != tabSplit.tab(in: part, members: members) { focusPart(part) }
            return
        }
    }

    /// Gives the keyboard to what is in front, once the window shows it.
    func focusKeyboard() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let id = self.selectedSession, let controller = self.controller(for: id) else { return }
            controller.view.window?.makeFirstResponder(controller.view)
        }
    }
}

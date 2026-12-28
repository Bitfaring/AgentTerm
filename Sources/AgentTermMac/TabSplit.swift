import AgentTermProtocol
import Foundation

extension AppModel {
    // Which tabs are on show, and where, is `TabSplit`'s (AgentTermProtocol),
    // one for each project, given the project's tabs.

    private static func splitsKey(_ mac: String?) -> String { mac.map { "tabSplits.\($0)" } ?? "tabSplits" }

    static func savedSplits(for mac: String?) -> [String: TabSplit] {
        UserDefaults.standard.data(forKey: splitsKey(mac)).flatMap { try? JSONDecoder().decode([String: TabSplit].self, from: $0) } ?? [:]
    }

    func saveSplits() {
        if let data = try? JSONEncoder().encode(splits) { UserDefaults.standard.set(data, forKey: Self.splitsKey(remote?.id)) }
    }

    /// The split of the project on show.
    var tabSplit: TabSplit {
        get { splits[shownProject] ?? TabSplit() }
        set { splits[shownProject] = newValue }
    }

    /// The parts on show in the project on show.
    var shownParts: [SplitPart] { tabSplit.parts(in: tabs(in: shownProject)) }

    /// Turns the right or the one below on, with a tab not on show, or a
    /// new shell when there is none; or off, its tab still running and
    /// still in the strip.
    func togglePart(_ part: SplitPart) {
        guard part != .main else { return }
        let members = tabs(in: shownProject)
        var split = tabSplit
        if split.parts(in: members).contains(part) {
            split.turnOff(part)
            tabSplit = split
            adoptFocusedFront()
            focusKeyboard()
            return
        }
        lastPartLaunch += 1
        let request = lastPartLaunch
        switch split.turnOn(part, members: members, request: request) {
        case .shown:
            tabSplit = split
            adoptFocusedFront()
            focusKeyboard()
        case .waiting:
            // None left to show: a new shell, launched with a number of its
            // own, which goes there once the host has given that number back
            // with it and it is in the strip (#189); a session started
            // elsewhere meanwhile is not taken. The part waits until then,
            // or until the host refuses that launch or goes, either of which
            // is said. Not connected, nothing is started and the part does
            // not wait: that is said at once (#202).
            guard canStartSessions() else { return }
            tabSplit = split
            launch(nil, request: request)
        }
    }

    /// Shows a tab in a part, the part turned on if it was off, with the
    /// keyboard: from its menu, or dropped there. The left's tab, with none
    /// free to take its place, stays, and the user is told why (#188).
    func showTab(_ id: String, in part: SplitPart) {
        let members = tabs(in: shownProject)
        guard members.contains(id) else { return }
        var split = tabSplit
        guard split.show(id, in: part, members: members) else {
            notice = TabSplitWords.leftKeepsIt
            return
        }
        tabSplit = split
        adoptFocusedFront()
        focusKeyboard()
    }

    /// Puts the keyboard in a part, as a click there does.
    func focusPart(_ part: SplitPart) {
        guard shownParts.contains(part) else { return }
        var split = tabSplit
        split.focus(part)
        if split != tabSplit { tabSplit = split }
        adoptFocusedFront()
        focusKeyboard()
    }

    func setShares(across: Double? = nil, down: Double? = nil) {
        var split = tabSplit
        split.setShares(across: across, down: down)
        if split != tabSplit { tabSplit = split }
    }

    // MARK: A part waiting for a new shell (#189)

    /// The host made the shell launched for a part, and gave its request
    /// back with it: that part, and no other, takes it.
    func partLaunched(request: Int, session: SessionInfo) {
        changeWaits { $0.launched(request: request, shell: TabID.session(session)) }
    }

    /// The host refused the launch asked with this request: the part that
    /// waited for it waits no more, the others still do.
    func stopPartWait(request: Int) { changeWaits { $0.stopWaiting(request: request) } }

    /// No part waits for a new shell any more: the connection went.
    func stopPartWaits() { changeWaits { $0.stopWaiting() } }

    private func changeWaits(_ change: (inout TabSplit) -> Void) {
        for (project, split) in splits where !split.waits.isEmpty {
            var changed = split
            change(&changed)
            if changed != split { splits[project] = changed }
        }
    }

    // MARK: Dragging

    /// A tab picked up from the strip or the list: dropped on a part, it is
    /// shown there.
    func pickUpTab(_ id: String) {
        draggedFolder = nil
        draggedTab = id
    }
}

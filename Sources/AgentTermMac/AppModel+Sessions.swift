import AgentTermClient
import AgentTermHost
import AgentTermProtocol
import AgentTermTelemetry
import AppKit
import SwiftUI

/// Starting, picking and closing sessions, and their tabs.
extension AppModel {
    /// Closing every tab but the one named. Nothing named closes them all.
    struct CloseRequest: Identifiable {
        /// The tab of the strip that stays, with all it holds (#127).
        var keepGroup: String?
        /// The pane whose strip it was asked from: only its tabs are closed
        /// (#69), what the user sees there. Nil for every tab of every pane.
        var pane: String?
        let id = UUID()
    }

    /// A folder's sessions in the order of the tabs, so the list on the
    /// left and the strip of tabs agree, and arranging one arranges both.
    func sessions(in folder: Folder) -> [SessionInfo] { inTabOrder(sessions.filter { $0.cwd == folder.path }) }

    func inTabOrder(_ list: [SessionInfo]) -> [SessionInfo] {
        let place = Dictionary(tabLayout.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return list.enumerated().sorted { a, b in
            let pa = place[TabID.session(a.element)] ?? Int.max, pb = place[TabID.session(b.element)] ?? Int.max
            return pa != pb ? pa < pb : a.offset < b.offset
        }.map(\.element)
    }

    /// Sessions started somewhere that is not one of the listed folders.
    var looseSessions: [SessionInfo] {
        let known = Set(folders.map(\.path))
        return sessions.filter { !known.contains($0.cwd) }
    }

    /// Where a new session starts. Nil on another Mac with no folder picked:
    /// that Mac's host then starts it in its own home folder.
    var startingDirectory: String? { selectedFolder ?? (isRemote ? nil : HostEnvironment.homeDirectory) }

    var workingDirectory: String { startingDirectory ?? "the home folder" }

    /// Whether a session can be started now. While the app is not
    /// connected to the host it cannot: the user is told at once why, and
    /// nothing waits for a session that will not come (#202, principle 3).
    /// Every way of starting one asks this first: File > New Shell and New
    /// <agent>, the menu bar's, a Shells tab's part.
    func canStartSessions() -> Bool {
        guard status == .connected else {
            notice = StateWords.notStarted(macName)
            return false
        }
        return true
    }

    /// Starts an agent, or a plain shell when `agent` is nil, in the selected
    /// folder. `request`, for a shell launched for a part of a Shells tab,
    /// comes back with the session or the host's refusal (#189).
    func launch(_ agent: AgentInfo?, request: Int? = nil) {
        guard canStartSessions() else { return }
        lastError = nil
        selectNextAttached = true
        let size = startingSize
        Telemetry.shared.record(.sessionStart(agent: .init(id: agent?.id)))
        connection?.send(.create(CreateRequest(command: agent?.id, cwd: startingDirectory, title: agent?.name, size: size, requestID: request)))
    }

    /// Starts a shell for an agent (#127), from its group's row: in its
    /// folder, under it.
    func newShell(besideAgent agentTab: String) {
        guard canStartSessions(), let agent = session(forTab: agentTab), agent.agent != nil else { return }
        lastError = nil
        selectNextAttached = true
        Telemetry.shared.record(.sessionStart(agent: .init(id: nil)))
        connection?.send(.create(CreateRequest(cwd: agent.cwd, size: startingSize, openedBy: agent.id)))
    }

    func showInstallGuide(for agent: AgentInfo) {
        lookedForAgentsAgain = false
        installGuide = AgentInstallGuide.forAgent(agent.id, name: agent.name)
    }

    /// A shell in the home folder with the install command typed in and not
    /// run: the user reads it there and presses Return, or does not. The
    /// app runs nothing it fetched by itself (CLAUDE.md, principle 2).
    func installInNewShell(_ guide: AgentInstallGuide) {
        guard canStartSessions() else { return }
        lastError = nil
        selectNextAttached = true
        installGuide = nil
        connection?.send(.create(CreateRequest(command: nil, cwd: isRemote ? nil : HostEnvironment.homeDirectory, title: guide.title, size: startingSize, typed: guide.command)))
    }

    /// Has the host look for the agents again, once one may have been installed.
    func lookForAgentsAgain() {
        lookedForAgentsAgain = true
        refreshAgents()
    }

    func close(_ session: SessionID) {
        connection?.send(.kill(session: session))
    }

    func requestEnd(_ session: SessionID) {
        guard let info = sessions.first(where: { $0.id == session }) else { return }
        if info.isBusy { pendingEnd = info } else { close(session) }
    }

    func refreshAgents() {
        agentsLoaded = false
        connection?.send(.agents(refresh: true))
    }

    func select(session: SessionInfo) {
        listPicked = nil
        // Already the one in front, as the rest of the app sees it, while
        // its pane is not: it comes to the front there all the same (#69).
        if selectedSession == session.id { frontChanged() }
        selectedSession = session.id
        if folders.contains(where: { $0.path == session.cwd }) { selectedFolder = session.cwd }
    }

    /// How many tabs the strip shows.
    var tabCount: Int { visibleTabs.count }

    /// Shows the tab in the given place of the strip, counted from 1.
    func selectTab(number: Int) {
        let tabs = visibleTabs
        if tabs.indices.contains(number - 1) { selectStripTab(tabs[number - 1]) }
    }

    /// Shows the tab `offset` places after the one in front, wrapping.
    func selectTab(offset: Int) {
        let tabs = visibleTabs
        guard !tabs.isEmpty else { return }
        let current = frontStripTab.flatMap { tabs.firstIndex(of: $0) } ?? (offset > 0 ? -1 : 0)
        selectStripTab(tabs[(current + offset + tabs.count) % tabs.count])
    }

    /// Whether a request closes a tab of the strip: one it does not keep,
    /// not pinned, in its pane.
    private func closes(_ group: String, by request: CloseRequest) -> Bool {
        let inPane = request.pane.flatMap { paneLayout.pane($0) }.map { Set($0.tabs) }
        return group != request.keepGroup && !tabLayout.isPinned(group) && (inPane?.contains(group) ?? true)
    }

    /// The sessions a request would end: what the tabs it closes hold, an
    /// agent with its shells.
    func sessionsEnded(by request: CloseRequest) -> [SessionInfo] {
        sessions.filter { closes(stripTab(of: TabID.session($0)), by: request) }
    }

    /// Closes every tab but the one the request keeps. Ending a session at
    /// work is asked about first; shells at their prompt and done agents
    /// end with the tabs.
    func closeTabs(_ request: CloseRequest = CloseRequest()) {
        if asksToClose(request) { pendingCloseRequest = request } else { closeTabsConfirmed(request) }
    }

    /// Whether a request is asked about first: a session it ends is at work.
    func asksToClose(_ request: CloseRequest) -> Bool {
        sessionsEnded(by: request).contains(where: \.isBusy)
    }

    func closeTabsConfirmed(_ request: CloseRequest) {
        for session in sessionsEnded(by: request) { close(session.id) }
        // What was kept comes to the front.
        if let kept = request.keepGroup { selectStripTab(kept) }
    }

    /// Ends the session in front.
    func closeFrontTab() {
        if let id = selectedSession { requestEnd(id) }
    }
}

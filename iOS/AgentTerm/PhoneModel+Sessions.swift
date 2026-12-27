import AgentTermClient
import AgentTermProtocol
import AgentTermTelemetry
import AgentTermTerminal
import SwiftUI

/// The sessions: how they are listed, opening one, and what was written for
/// one and not sent yet.
extension PhoneModel {
    /// Keys typed in a terminal go only into a connection that is up: one
    /// still connecting would keep them and send them later, out of turn.
    /// They are dropped, and that is said once until it is up again (#280).
    private func type(_ data: Data, to id: SessionID) {
        guard status == .connected, let connection else {
            if !saidKeysDropped {
                saidKeysDropped = true
                message = ComposeWords.keysNotSent(pairing?.name ?? "The Mac")
            }
            return
        }
        saidKeysDropped = false
        connection.sendInput(data, to: id)
    }

    static let fontSizeKey = "terminalFontSize"

    static let fontSizes: ClosedRange<Double> = 9...18

    var installedAgents: [AgentInfo] { agents.filter(\.isInstalled) }

    private var arrangement: SessionArrangement { SessionArrangement(sessions: sessions, layout: sessionLayout, folders: folders) }

    var groups: [FolderGroup] { arrangement.groups }

    func items(for group: FolderGroup) -> [SessionItem] { arrangement.items(for: group) }

    /// An agent's own shells, in the order of the tabs.
    func shells(of agent: SessionID) -> [SessionInfo] { arrangement.shells(of: agent) }

    /// Moves an agent's session one place up (-1) or down (+1) among those
    /// its folder shows.
    func move(_ session: SessionInfo, by offset: Int, in group: FolderGroup) {
        if let moved = arrangement.moving(session, by: offset, in: group) { sessionLayout = moved }
    }

    func canMove(_ session: SessionInfo, by offset: Int, in group: FolderGroup) -> Bool {
        arrangement.moving(session, by: offset, in: group) != nil
    }

    /// The arrangement belongs to the Mac, which keeps it and sends it.
    func resetSessionLayout() {
        sessionsKnown = false
        layoutKnown = false
        sessionLayout = TabLayout()
    }

    /// Brings the arrangement up to date with the sessions that run. Only
    /// the agents' sessions, the ones with a tab of their own: the Mac's
    /// window has tabs of its own in there, for shells.
    func syncSessionLayout() {
        guard sessionsKnown, layoutKnown else { return }
        var layout = sessionLayout
        layout.sync(with: SessionInfo.withTabs(sessions).map(\.layoutID), owns: SessionInfo.isLayoutID)
        sessionLayout = layout
    }

    func session(_ id: SessionID) -> SessionInfo? { sessions.first { $0.id == id } }

    private func draftKey(for id: SessionID) -> String? {
        guard let pairing, let session = session(id) else { return nil }
        return Drafts.key(mac: pairing.id, session: session)
    }

    func composeDraft(for id: SessionID) -> String { draftKey(for: id).map(drafts.message) ?? "" }

    func setComposeDraft(_ text: String, for id: SessionID) {
        if let key = draftKey(for: id) { drafts.setMessage(text, for: key) }
    }

    func answerDraft(for id: SessionID, to state: AgentState) -> String { draftKey(for: id).map { drafts.answer($0, to: state) } ?? "" }

    func setAnswerDraft(_ text: String, for id: SessionID, to state: AgentState) {
        if let key = draftKey(for: id) { drafts.setAnswer(text, for: key, to: state) }
    }

    func pruneDrafts(of mac: String, keeping sessions: [SessionInfo]) {
        drafts.prune(mac: mac, keeping: sessions, paired: Set(hosts.map(\.id)))
    }

    /// The session whose terminal is on screen, if one is on top.
    var openSessionID: SessionID? {
        if case .session(let id)? = path.last { return id }
        return nil
    }

    func agentID(for session: SessionInfo) -> String {
        session.agent ?? session.typedAgent ?? "shell"
    }

    func makeController(for id: SessionID) -> TerminalController {
        let controller = TerminalController(session: id, fontSize: fontSize)
        controller.onInput = { [weak self] data in self?.type(data, to: id) }
        controller.onResize = { [weak self] size in self?.connection?.send(.resize(session: id, size: size)) }
        controller.onClaim = { [weak self] size in self?.connection?.send(.takeControl(session: id, size: size)) }
        // A few hundred lines above the screen to start with; more as it is
        // scrolled up (HIST-6).
        controller.historyAsked = Self.historyToStartWith
        controller.onNeedsHistory = { [weak self] lines in
            guard let self else { return }
            self.connection?.send(.attach(session: id, size: self.session(id)?.size ?? .default, history: lines))
        }
        controller.onLoadingHistory = { [weak self, weak controller] loading in
            self?.loadingHistory = loading ? id : nil
            if !loading { self?.historyLoaded = controller?.historyAsked }
        }
        return controller
    }

    /// How many lines above the screen a session is opened with.
    static let historyToStartWith = 500

    /// The grid a new session should start with. The terminal screen is not
    /// on screen yet, so its room is worked out from the screen: all of the
    /// width, and the height left by the bars above and below. The width is
    /// what matters, since a wrong one makes the shell draw its first prompt
    /// for a width the terminal does not have.
    private var startingSize: TermSize {
        let screen = UIScreen.main.bounds.size
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let safe = window?.safeAreaInsets ?? .zero
        let bounds = window?.bounds.size ?? screen
        let sides = 2 * TerminalInsets.horizontal(onItsSide: bounds.width > bounds.height)
        let width = bounds.width - safe.left - safe.right - sides
        // Navigation bar, key bar and compose field take about this much.
        let height = bounds.height - safe.top - safe.bottom - 44 - 52 - 56 - 2 * TerminalInsets.vertical
        return TerminalMetrics.grid(for: CGSize(width: width, height: height), fontSize: fontSize) ?? TermSize(cols: 48, rows: 30)
    }

    /// Starts an agent, or a shell when `agent` is nil, and opens it.
    func launch(_ agent: AgentInfo?, in folder: String?) {
        guard status == .connected else { return }
        openCreatedSession = true
        Telemetry.shared.record(.sessionStart(agent: .init(id: agent?.id)))
        connection?.send(.create(CreateRequest(command: agent?.id, cwd: folder, title: agent?.name, size: startingSize)))
    }

    /// Stops watching a session. The Mac gets its own size back.
    func leave(_ id: SessionID) {
        guard controller?.session == id else { return }
        connection?.send(.detach(session: id))
        controller = nil
        foreignSize = nil
    }

    func end(_ id: SessionID) {
        connection?.send(.kill(session: id))
    }

    func takeControl() {
        controller?.claimSize()
    }

    func changeFontSize(by delta: Double) {
        let size = min(max(fontSize + delta, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
        guard size != fontSize else { return }
        fontSize = size
        UserDefaults.standard.set(size, forKey: Self.fontSizeKey)
        controller?.setFontSize(size)
    }
}

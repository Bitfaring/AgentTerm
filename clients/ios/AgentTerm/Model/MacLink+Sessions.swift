import AgentTermClient
import AgentTermProtocol
import AgentTermTelemetry
import AgentTermTerminal
import SwiftUI

/// A computer's sessions: how they are listed, opening one, and what was
/// written for one and not sent yet.
extension MacLink {
    /// Keys typed in a terminal go only into a connection that is up: one
    /// still connecting would keep them and send them later, out of turn.
    /// They are dropped, and that is said once until it is up again (#280).
    private func type(_ data: Data, to id: SessionID) {
        guard status == .connected, let connection else {
            if !saidKeysDropped {
                saidKeysDropped = true
                model.say(ComposeWords.keysNotSent(name))
            }
            return
        }
        saidKeysDropped = false
        connection.sendInput(data, to: id)
    }

    private var arrangement: SessionArrangement { SessionArrangement(sessions: sessions, layout: sessionLayout) }

    /// In this phone's order.
    var ordered: [SessionInfo] { arrangement.ordered }

    /// Those under its name: what waits for the user is listed above all
    /// computers.
    var listed: [SessionInfo] { ordered.filter { $0.state?.isWaiting != true } }

    /// Moves a session one place up (-1) or down (+1) in the list.
    func move(_ session: SessionInfo, by offset: Int) {
        if let moved = arrangement.moving(session, by: offset, among: listed) { sessionLayout = moved }
    }

    func canMove(_ session: SessionInfo, by offset: Int) -> Bool { arrangement.moving(session, by: offset, among: listed) != nil }

    /// Brings the arrangement up to date with the sessions that run: those
    /// that ended go, a new one comes last.
    func syncSessionLayout() {
        guard sessionsKnown, layoutKnown else { return }
        var layout = sessionLayout
        layout.sync(with: sessions.map(\.layoutID), owns: SessionInfo.isLayoutID)
        sessionLayout = layout
    }

    private func draftKey(for id: SessionID) -> String? {
        session(id).map { Drafts.key(mac: self.id, session: $0) }
    }

    func composeDraft(for id: SessionID) -> String { draftKey(for: id).map(model.drafts.message) ?? "" }

    func setComposeDraft(_ text: String, for id: SessionID) {
        if let key = draftKey(for: id) { model.drafts.setMessage(text, for: key) }
    }

    func pictures(for id: SessionID) -> [PictureToSend] { draftKey(for: id).map(model.drafts.pictures) ?? [] }

    func setPictures(_ pictures: [PictureToSend], for id: SessionID) {
        if let key = draftKey(for: id) { model.drafts.setPictures(pictures, for: key) }
    }

    func answerDraft(for id: SessionID, to state: AgentState) -> String { draftKey(for: id).map { model.drafts.answer($0, to: state) } ?? "" }

    func setAnswerDraft(_ text: String, for id: SessionID, to state: AgentState) {
        if let key = draftKey(for: id) { model.drafts.setAnswer(text, for: key, to: state) }
    }

    func ticked(for id: SessionID, of state: AgentState) -> Set<Int> { draftKey(for: id).map { model.drafts.ticked($0, of: state) } ?? [] }

    func setTicked(_ choices: Set<Int>, for id: SessionID, of state: AgentState) {
        if let key = draftKey(for: id) { model.drafts.setTicked(choices, for: key, of: state) }
    }

    func agentID(for session: SessionInfo) -> String {
        session.agent ?? session.typedAgent ?? "shell"
    }

    func makeController(for id: SessionID) -> TerminalController {
        let controller = TerminalController(session: id, fontSize: model.looks.fontSize)
        controller.setLooks(cursor: model.looks.cursor, blinks: model.looks.cursorBlinks, scrollback: model.looks.scrollbackLines)
        controller.onInput = { [weak self] data in self?.type(data, to: id) }
        controller.onResize = { [weak self] size in self?.connection?.send(.resize(session: id, size: size)) }
        controller.onClaim = { [weak self] size in self?.connection?.send(.takeControl(session: id, size: size)) }
        controller.onFile = { [weak self] path in self?.openFile = FileToRead(path: path, session: id) }
        controller.onLink = { [weak self] url in self?.touched(url) }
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

    /// A page of the computer's own opens here, through the connection to it;
    /// any other where the iPhone opens pages.
    func touched(_ url: URL) {
        guard let address = LocalWebAddress(url.absoluteString) else { return UIApplication.shared.open(url) }
        if let problem = files.problem { return model.say(problem, of: self) }
        guard WebTries.mayOpen else { return ProStore.shared.offer(from: .webPage) }
        openPage = PageToOpen(address: address)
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
        return TerminalMetrics.grid(for: CGSize(width: width, height: height), fontSize: model.looks.fontSize) ?? TermSize(cols: 48, rows: 30)
    }

    /// Where a session starts unless another folder is picked: where the last
    /// one did, else the first listed; nil for the home folder.
    var folderToStartIn: String? { model.starts.folder(on: id) ?? folders.first }

    /// Starts an agent, or a shell when `agent` is nil, and opens it.
    func launch(_ agent: AgentInfo?, in folder: String?) {
        guard status == .connected else { return }
        openCreatedSession = true
        model.starts.started(agent?.id ?? LastStarts.shell, in: folder, on: id)
        Telemetry.shared.record(.sessionStart(agent: .init(id: agent?.id)))
        connection?.send(.create(CreateRequest(command: agent?.id, cwd: folder, title: agent?.name, size: startingSize)))
    }

    /// Attaches to a session so its terminal can be shown.
    func open(_ id: SessionID) {
        if status != .connected { retry() }
        guard controller?.session != id else { return }
        // One left for this one without its screen closing first.
        if let left = controller { leave(left.session) }
        controller = makeController(for: id)
        foreignSize = nil
        // Attach with the size the session already has; ours follows after layout.
        connection?.send(.attach(session: id, size: session(id)?.size ?? .default, history: controller?.historyAsked ?? Self.historyToStartWith))
    }

    /// Stops watching a session. The computer gets its own size back.
    func leave(_ id: SessionID) {
        guard controller?.session == id else { return }
        connection?.send(.detach(session: id))
        model.reader.stop()
        controller = nil
        foreignSize = nil
    }

    func end(_ id: SessionID) {
        connection?.send(.kill(session: id))
    }

    func takeControl() {
        controller?.claimSize()
    }

    // MARK: Its folders and agents

    /// Puts a listed folder just before another, or last. The computer keeps
    /// the list, so its window shows the same order.
    private func moveFolder(_ path: String, before target: String?) {
        guard path != target, folders.contains(path) else { return }
        connection?.send(.moveFolder(path: path, before: target))
    }

    /// Moves a listed folder one place up (-1) or down (+1).
    func moveFolder(_ path: String, by offset: Int) {
        guard let index = folders.firstIndex(of: path), folders.indices.contains(index + offset) else { return }
        moveFolder(path, before: offset < 0 ? folders[index - 1] : (folders.indices.contains(index + 2) ? folders[index + 2] : nil))
    }

    func canMoveFolder(_ path: String, by offset: Int) -> Bool {
        folders.firstIndex(of: path).map { folders.indices.contains($0 + offset) } ?? false
    }

    /// Shows the folders inside `path`, or inside the home folder.
    func browse(_ path: String?) { connection?.send(.listDirectory(path: path)) }

    func addFolder(_ path: String) { connection?.send(.addFolder(path: path)) }

    /// Takes a folder off the list the computer and the iPhone share. Its
    /// sessions keep running.
    func removeFolder(_ path: String) { connection?.send(.removeFolder(path: path)) }

    func refreshAgents() {
        agentsLoaded = false
        connection?.send(.agents(refresh: true))
    }

    /// Asks the agents' services again.
    func refreshAccountUsage() { connection?.send(.accountUsage(refresh: true)) }

    /// The user has seen it: it goes here and on every other device.
    func dismiss(_ failure: PartFailure) {
        failures.removeAll { $0.id == failure.id }
        connection?.send(.dismissFailure(id: failure.id))
    }
}

import AgentTermClient
import AgentTermHost
import AgentTermProtocol
import AgentTermTerminal
import AppKit
import SwiftUI

/// The terminals of the sessions: made, typed into, and let go of when they
/// are out of sight (PERF-15).
extension AppModel {
    /// The grid a new session should start with: what fits the terminal's
    /// place in the window, so its first output is drawn for the right width.
    var startingSize: TermSize {
        TerminalMetrics.grid(for: terminalArea, fontSize: looks.fontSize, scale: terminalScale)
            ?? currentController?.naturalSize
            ?? TermSize(cols: 100, rows: 30)
    }

    var currentController: TerminalController? { selectedSession.flatMap { controllers[$0] } }

    /// A session's terminal, shown in whichever pane holds it (#69).
    func controller(for id: SessionID) -> TerminalController? { controllers[id] }

    /// Keys typed in a terminal go only into a connection that is up: one
    /// still connecting would keep them and send them later, out of turn.
    /// They are dropped, and that is said once until it is up again (#280).
    private func type(_ data: Data, to id: SessionID) {
        guard status == .connected, let connection else {
            if !saidKeysDropped {
                saidKeysDropped = true
                notice = ComposeWords.keysNotSent(remote?.name ?? "The host")
            }
            return
        }
        saidKeysDropped = false
        connection.sendInput(data, to: id)
    }

    func makeController(for id: SessionID) -> TerminalController {
        let controller = TerminalController(session: id, fontSize: looks.fontSize)
        controller.setLooks(cursor: looks.cursor, blinks: looks.cursorBlinks, scrollback: looks.scrollbackLines)
        controller.onInput = { [weak self] data in self?.type(data, to: id) }
        controller.onResize = { [weak self] size in self?.connection?.send(.resize(session: id, size: size)) }
        controller.onClaim = { [weak self] size in self?.connection?.send(.takeControl(session: id, size: size)) }
        if attachedInFull.remove(id) == nil { controller.keepFewLines() }
        controller.onShown = { [weak self, weak controller] in
            guard let self, let controller else { return }
            // While its last lines are still coming, once they are here.
            if !controller.isReplaying { self.fill(controller) }
            self.thinOutLater()
        }
        controller.onReplayed = { [weak self, weak controller] in
            guard let self, let controller, controller.view.window != nil else { return }
            self.fill(controller)
        }
        // Files dropped or pasted on it, a picture's ⌘V sent as Control V
        // (#160); this Mac's sessions only.
        controller.view.takesFiles = !isRemote
        controller.view.refused = { [weak self] why in self?.notice = why }
        return controller
    }

    /// A terminal that is looked at has all of its session's lines: those it
    /// does not have are asked of the host, over the screen it shows.
    private func fill(_ controller: TerminalController) {
        guard controller.keepAllLines(), let session = sessions.first(where: { $0.id == controller.session }) else { return }
        connection?.send(.attach(session: session.id, size: controller.sizeThatFits ?? session.size))
    }

    /// How long a terminal is out of sight before only its last lines are
    /// kept: going back and forth between a few does not ask for them again.
    private static let keptOutOfSight: TimeInterval = ProcessInfo.processInfo.environment["AGENTTERM_KEPT_OUT_OF_SIGHT"].flatMap(TimeInterval.init) ?? 300

    /// Looks once, a while from now, and again only while a terminal out of
    /// sight still has all of its lines: nothing runs otherwise.
    private func thinOutLater() {
        guard !thinOutPending else { return }
        thinOutPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.keptOutOfSight / 2) { [weak self] in
            guard let self else { return }
            self.thinOutPending = false
            self.thinOut()
        }
    }

    private func thinOut() {
        let now = Date()
        var waiting = false
        for (id, controller) in controllers where !controller.keepsFewLines {
            guard controller.view.window == nil else {
                lastSeen[id] = nil
                continue
            }
            // One left scrolled up is left where it was being read; and one
            // that may have lines the host no longer keeps has them still.
            if controller.isScrolledUp || replaying.contains(id) || (controller.linesAbove ?? 0) > HostServer.Configuration.screenLinesKept { continue }
            let since = lastSeen[id] ?? now
            lastSeen[id] = since
            if now.timeIntervalSince(since) >= Self.keptOutOfSight / 2 {
                controller.keepFewLines()
                lastSeen[id] = nil
            } else {
                waiting = true
            }
        }
        if waiting { thinOutLater() }
    }
}

import AgentTermClient
import AgentTermProtocol
import AgentTermTerminal
import AppKit
import SwiftUI

/// What the agents say to the user, and whether the user is there to see it.
extension AppModel {
    /// The user has seen it: it goes here and on every other device.
    func dismiss(_ failure: PartFailure) {
        failures.removeAll { $0.id == failure.id }
        connection?.send(.dismissFailure(id: failure.id))
    }

    /// Time to show one as a macOS notification, in front or not, as on the
    /// iPhone at the same moment.
    func alerted(_ id: UInt64, _ notice: Notice?) {
        guard notifyOnMac, let notice = notices.due(id, notice) else { return }
        macNotifications.post(notice, host: remote?.name ?? "this Mac")
    }

    /// Handled, here or on another device: gone from every place it shows.
    func noticeHandled(_ id: UInt64) {
        notices.handled(id)
        macNotifications.remove([id])
    }

    /// A reply from a macOS notification, typed by the host only while the
    /// agent still asks what it answers.
    func answerNotice(session: SessionID, state: AgentState, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        connection?.send(.answer(session: session, to: state, text: text, picked: nil))
    }

    /// Dismissed from a macOS notification: handled on every device.
    func dismissNotice(_ id: UInt64) {
        connection?.send(.handleNotice(id: id, how: .dismissed))
    }

    /// Dismissed on this Mac: handled on every device (#66).
    func dismissFloatingNotice(_ id: UInt64) {
        dismissNotice(id)
        notices.change { $0.remove(ids: [id]) }
    }

    /// A notice hides by itself once its session is the one in front,
    /// however the user got there: its row, its tab, a shortcut (#60). In
    /// front means before the user's eyes: a session chosen in a window
    /// that is behind another app's counts once the app is used again. The
    /// host is told, so that the other devices hide theirs.
    func hideNoticeOfTheSessionInFront() {
        guard place == .sessions, NSApp.isActive, let front = selectedSession else { return }
        notices.change { $0.remove(session: front) }
        // Told again while the host still has it unseen: the same
        // words said twice are two turns.
        guard let info = sessions.first(where: { $0.id == front }), let state = info.state, !state.isWorking,
            info.unseen == true || noticeSeenTold?.session != front || noticeSeenTold?.state != state
        else { return }
        noticeSeenTold = (front, state)
        connection?.send(.noticeSeen(session: front, state: state))
    }

    /// The host of this Mac learns from it whether someone is at the Mac:
    /// another Mac's host is not told, since this Mac is not that one.
    func tellWhetherInFront() {
        guard !isRemote else { return }
        connection?.send(.appInFront(NSApp.isActive))
    }

    func used(by event: NSEvent) {
        if !hostSaysMacInUse {
            // Said once: the host answers that the Mac is in use again.
            hostSaysMacInUse = true
            connection?.send(.used)
        }
        // A click in a pane puts the keyboard there (#69).
        if event.type == .leftMouseDown, let window = event.window, window.canBecomeMain, let content = window.contentView {
            var point = content.convert(event.locationInWindow, from: nil)
            if !content.isFlipped { point.y = content.bounds.height - point.y }
            paneClicked(at: point)
        }
        guard event.type == .leftMouseDown, let controller = currentController, foreignSizes[controller.session] != nil else { return }
        let terminal = controller.view
        guard event.window === terminal.window, terminal.bounds.contains(terminal.convert(event.locationInWindow, from: nil)) else { return }
        // Clicking in it is using it, as typing is.
        controller.claimSize()
    }
}

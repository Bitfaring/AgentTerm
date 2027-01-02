#if os(macOS)
import AgentTermProtocol
import Foundation

extension HostServer {
    /// A terminal session the host runs. Used on the host's queue, but
    /// where it says otherwise.
    final class Session {
        var info: SessionInfo
        let process: PTYProcess
        var arbiter: SizeArbiter
        /// The session's screen, which a client that attaches is sent. Only
        /// used on `mirrorQueue`: writing it out for a client that attaches
        /// takes tens of milliseconds for a long session, which the queue
        /// every session's output goes through must not wait for (#21).
        let mirror: ScreenMirror
        let mirrorQueue: DispatchQueue
        /// Whether its lines are to be packed soon. Only used on `mirrorQueue`.
        private var isPackingAsked = false
        /// Bytes of output handed to the mirror and not yet fed to it.
        var mirrorBacklog = 0
        /// The last of the raw output, for a client that was here before.
        var scrollback: RecentOutput
        /// Where the end of `scrollback` is in all the session ever wrote.
        /// It starts at a number of its own rather than at nothing: session
        /// numbers start over when the host does, and a client that comes
        /// back with a place in a session of before must not be taken to
        /// have a place in this one.
        var written = Int.random(in: 0..<(1 << 40))
        /// Its program was asked to end (the tab closed, the host stopping):
        /// a signal it then dies of is not reported.
        var endAsked = false
        /// What the status line relay could not save was reported.
        var usageFailureReported = false
        /// What its agent is at while it works.
        var work = AgentWork()
        /// A change of that alone is told in a moment, with what follows it.
        var isTellingWork = false
        /// What Claude Code has under way in it, in the background too.
        var claudeTurn = ClaudeTurn()
        /// The questions its agent asked together, while it asks them (#382).
        var asked: AskedQuestions?
        /// A look at which of them its terminal shows is on its way.
        var isLookingAtQuestions = false
        /// The question an answer was typed to last, and until when another
        /// answer to it is refused.
        var taken: (state: AgentState, until: Date)?
        /// Since when its agent runs: the session's start, or when one typed
        /// in it was found (#129). Its hooks have until a grace after
        /// it to be heard from.
        var agentSince: Date?
        var firstPromptInput = FirstPromptInput()
        var firstPromptAt: Date?
        /// What is to be typed into it, without Return, once its shell has
        /// written something: then it is at its prompt (`CreateRequest.typed`).
        var pendingTyped: String?
        /// What Settings > Shell has run first in it, typed with Return
        /// once it shows its prompt, as a person would.
        var pendingStartup: String?
        /// It was started as a shell, not with a command of its own.
        var isShell = true

        init(info: SessionInfo, process: PTYProcess, screenLines: Int, recentOutput: Int) {
            self.scrollback = RecentOutput(limit: recentOutput)
            self.info = info
            self.process = process
            self.mirror = ScreenMirror(size: info.size, scrollback: screenLines)
            self.mirrorQueue = DispatchQueue(label: "agentterm.screen.\(info.id)")
            self.arbiter = SizeArbiter(fallback: info.size)
        }

        /// Packs the lines above the screen in a while, once for all that is
        /// written until then, so nothing runs for a session that is quiet.
        /// Called on `mirrorQueue`, after what leaves lines unpacked: output,
        /// another size, or the screen being written out.
        func packLinesLater() {
            guard !isPackingAsked else { return }
            isPackingAsked = true
            mirrorQueue.asyncAfter(deadline: .now() + HostServer.packingDelay) { [weak self] in
                guard let self else { return }
                self.isPackingAsked = false
                self.mirror.compress()
            }
        }
    }
}
#endif

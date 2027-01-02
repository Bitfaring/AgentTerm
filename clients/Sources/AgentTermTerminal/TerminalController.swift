import AgentTermProtocol
import SwiftUI

/// One terminal emulator view bound to one host session.
@MainActor
public final class TerminalController: NSObject {
    #if os(macOS)
    /// Drawn by the app itself; takes files dropped or pasted on it (#160).
    public typealias Surface = FileTakingTerminalView
    #else
    public typealias Surface = PhoneTerminalView
    #endif

    public let session: SessionID
    public let view: Surface

    /// Called with bytes the user typed.
    public var onInput: ((Data) -> Void)?
    /// Called when the grid that fits this view changes. The host follows
    /// only if this client is the one driving the session.
    public var onResize: ((TermSize) -> Void)?
    /// Called when its view is put where it is seen.
    public var onShown: (() -> Void)?
    /// Called when the user is using the session here, to become its driver.
    public var onClaim: ((TermSize) -> Void)?

    /// The grid that fits this view, regardless of who drives the PTY.
    public private(set) var naturalSize: TermSize = .default
    /// The same once it is known: before the first layout it is a guess.
    public var sizeThatFits: TermSize? { hasLaidOut ? naturalSize : nil }
    /// Set while another device's size is in effect.
    public private(set) var foreignSize: TermSize?
    /// The session is used from this device, as the host last said.
    public private(set) var isDriver = false

    /// How far back a terminal scrolls, in lines.
    public static let scrollbackLines = 20_000

    private var applyingRemoteSize = false
    #if os(iOS)
    /// An address, or the path of a file, was touched.
    public var onLink: ((URL) -> Void)?
    public var onFile: ((String) -> Void)?
    #endif
    private var hasLaidOut = false
    /// The emulator's current grid. SwiftTerm does not expose it.
    private var grid: TermSize?
    /// The session's grid, as the host last said it.
    private var sessionSize: TermSize?
    private var pendingReport: DispatchWorkItem?
    private var claimWhenLaidOut = false

    public init(session: SessionID, fontSize: CGFloat = 13) {
        self.session = session
        // Lines kept to scroll back through. The host replays megabytes of
        // a session's earlier output; without room for them here most of
        // that would be thrown away as it arrives.
        view = Surface(font: TerminalStyle.font(size: fontSize), scrollback: Self.scrollbackLines)
        super.init()
        // What the user types is sent on also during a replay; the
        // emulator's answers are held back then (#293).
        view.onType = { [weak self] bytes in self?.onInput?(bytes) }
        view.onAnswer = { [weak self] bytes in
            guard let self, !self.isReplayAnswer(bytes) else { return }
            self.onInput?(bytes)
        }
        view.onFit = { [weak self] size in self?.fits(size) }
        view.onTop = { [weak self] in
            DispatchQueue.main.async { self?.loadMoreHistory() }
        }
        view.onLink = { [weak self] url in
            #if os(macOS)
            NSWorkspace.shared.open(url)
            #else
            if let onLink = self?.onLink { onLink(url) } else { UIApplication.shared.open(url) }
            #endif
        }
        #if os(iOS)
        view.onFile = { [weak self] path in self?.onFile?(path) }
        #endif
        view.onCopy = { text in
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            #else
            UIPasteboard.general.string = text
            #endif
        }
    }

    #if os(iOS)
    /// Not as soon as the app leaves the session: the terminal is still seen
    /// while its screen slides away, and what shows it holds this till then.
    deinit {
        let view = view
        DispatchQueue.main.async { view.close() }
    }
    #endif

    /// The exact size in points of the grid the emulator currently draws,
    /// which is smaller than the view while another device's size is shown.
    public var gridPixelSize: CGSize {
        view.gridSize
    }

    /// Called by the container with the room it has. While another device
    /// drives, the terminal view is sized to that device's grid, so the grid
    /// that would fit here has to be worked out from the cell size instead.
    /// It is what this client asks for when the user comes back to it.
    public func containerResized(to size: CGSize) {
        guard foreignSize != nil, let fitted = gridThatFits(in: size) else { return }
        noteNaturalSize(fitted)
    }

    private func gridThatFits(in size: CGSize) -> TermSize? {
        guard let grid, grid.cols > 0, grid.rows > 0 else { return nil }
        let pixels = gridPixelSize
        let cell = CGSize(width: pixels.width / CGFloat(grid.cols), height: pixels.height / CGFloat(grid.rows))
        guard cell.width > 0, cell.height > 0 else { return nil }
        return TermSize(cols: max(2, Int(size.width / cell.width)), rows: max(2, Int(size.height / cell.height)))
    }

    private func noteNaturalSize(_ fitted: TermSize) {
        guard fitted != naturalSize else { return }
        naturalSize = fitted
        hasLaidOut = true
        reportNaturalSizeSoon()
    }

    #if os(iOS)
    /// How high this many rows are; none before there is a grid.
    func height(ofRows rows: Int) -> CGFloat {
        guard let grid, grid.rows > 0 else { return 0 }
        return gridPixelSize.height / CGFloat(grid.rows) * CGFloat(rows)
    }

    /// Whether the terminal may fill this room. Not while another grid fits
    /// it than the session has: the emulator picks its grid from its view, and
    /// a row it takes off before the session does is lost, while the program
    /// goes on drawing for all of them, its last rows over one another. The
    /// session is asked for the new size, and the terminal takes it once the
    /// host says so (SIZE-16).
    func mayFill(_ room: CGSize) -> Bool {
        guard foreignSize == nil, hasLaidOut, let grid, grid == sessionSize, let fitted = gridThatFits(in: room) else { return true }
        noteNaturalSize(fitted)
        return fitted == grid
    }
    #endif

    /// Where in the session's output this terminal is: how much of all the
    /// session wrote came before the next byte fed here. The host says
    /// where a replay starts and this follows from there. With it a client
    /// that lost its connection can ask for only what it has not seen. Nil
    /// until the host has said, and with a host that never does.
    public var position: Int?

    public func feed(_ data: Data) {
        if let position { self.position = position + data.count }
        // A replay is megabytes in many pieces and may take a while over a
        // slow link. It is over when it says so, or when nothing more of it
        // comes: not some seconds after it began.
        if isReplaying, !replayIsFed { armReplayTimeout(seconds: replayQuiet) }
        view.feed(data)
    }

    /// True while the emulator may still be answering what the host
    /// replayed: the session's output from before this client attached.
    public private(set) var isReplaying = false
    /// The replay was worked through: what the terminal says of its lines
    /// is so only now, not when the last of it was fed.
    public var onReplayed: (() -> Void)?
    /// True once all of the replay was fed and the emulator was asked to
    /// mark its end. What is fed after that is the session's live output.
    private var replayIsFed = false
    private var replayTimeout: DispatchWorkItem?
    /// How long a replay may say nothing before it is taken to be over.
    var replayQuiet: TimeInterval = 5

    /// A mode nothing uses. The emulator is asked about it after a replay,
    /// and its answer marks the end of the answers that belong to the replay.
    private static let replayMarkMode = 27717

    /// The session's earlier output is about to arrive. It holds the
    /// questions the program once asked its terminal (which terminal are
    /// you, where is the cursor), and the emulator answers them again. Sent
    /// on, those answers would land in the program's input as stray text.
    ///
    /// `size` is the session's grid. The emulator takes it before the first
    /// byte: what is replayed was drawn for that grid, and fed to an
    /// emulator of another width its lines wrap in the wrong places. A
    /// program that redraws in place, an agent for one, then shows a broken
    /// screen, and nothing makes it draw again while its size stays as it is.
    public func beginReplay(size: TermSize? = nil) {
        if let size {
            sessionSize = size
            setGrid(size)
        }
        isReplaying = true
        replayIsFed = false
        armReplayTimeout(seconds: replayQuiet)
    }

    /// The replay has been fed. The emulator works through what it is fed
    /// in order and answers later, on its own time, so "the replay is over"
    /// cannot be read off the clock. Instead it is asked one more question;
    /// every answer that comes before the answer to that one is the replay's.
    public func endReplay() {
        guard isReplaying else { return }
        replayIsFed = true
        view.feed(Data("\u{1b}[?\(Self.replayMarkMode)$p".utf8))
        armReplayTimeout(seconds: 3)
    }

    /// An emulator that never answers the mark must not leave the program
    /// without answers for good.
    private func armReplayTimeout(seconds: TimeInterval) {
        replayTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            self?.isReplaying = false
            self?.replayDrawn()
            self?.onReplayed?()
        }
        replayTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timeout)
    }

    /// Whether bytes the emulator wants sent belong to a replay. The answer
    /// to the mark ends the replay and is itself not sent.
    private func isReplayAnswer(_ bytes: Data) -> Bool {
        guard isReplaying else { return false }
        if String(decoding: bytes, as: UTF8.self).contains("?\(Self.replayMarkMode);") {
            replayTimeout?.cancel()
            replayTimeout = nil
            isReplaying = false
            DispatchQueue.main.async { [weak self] in
                self?.replayDrawn()
                self?.onReplayed?()
            }
        }
        return true
    }

    // MARK: History asked for a page at a time (HIST-6)

    /// How many lines above the screen to be sent; nil for all of them. A
    /// phone opens a long session with a few hundred, and asks for more as
    /// it is scrolled to the top of what it has.
    public var historyAsked: Int?
    /// How many lines the host keeps above the screen, as it said.
    public var historyKept: Int?
    /// How many more lines each look past the top asks for.
    public static let historyPage = 1_000
    /// The phone's view says where it is as a share of its lines, and that it
    /// is at the top a little before it is.
    private static let rowsTakenForTheTop = 2
    /// Earlier lines are on their way: shown in a strip, not over the screen.
    public private(set) var loadingHistory = false {
        didSet { if loadingHistory != oldValue { onLoadingHistory?(loadingHistory) } }
    }
    public var onLoadingHistory: ((Bool) -> Void)?
    /// Asks the host for this many lines above the screen.
    public var onNeedsHistory: ((Int) -> Void)?
    /// What was in view when more was asked for: how many lines were
    /// loaded, and the row at the top.
    private var inView: (loaded: Int, top: Int)?

    public var hasMoreHistory: Bool {
        guard let asked = historyAsked, let kept = historyKept else { return false }
        return kept > asked
    }

    /// Asks for the next page of lines above what is loaded.
    public func loadMoreHistory() {
        guard let asked = historyAsked, hasMoreHistory, !loadingHistory, !isReplaying else { return }
        // A program on the other screen (Claude Code, Codex, `top`) has no
        // lines above it: its view is always "at the top", and asking then
        // had the host replay the screen over what the program was drawing,
        // many times a second (#235). Not called
        // while the view says it scrolled: `onTop` comes here async.
        guard !view.isOnOtherScreen else { return }
        let loaded = min(asked, historyKept ?? asked)
        // Said before the page that came last put its line back in view: a
        // swipe stopped at the top says so once more, and one swipe then
        // loaded page after page.
        guard view.topRow(of: loaded) <= Self.rowsTakenForTheTop else { return }
        inView = (loaded, view.topRow(of: loaded))
        loadingHistory = true
        historyAsked = asked + Self.historyPage
        onNeedsHistory?(asked + Self.historyPage)
    }

    /// Puts `row` at the top again after the emulator's next frames, which
    /// follow its output to the bottom, until it stays there.
    private func keepInView(row: Int, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self else { return }
            #if os(iOS)
            if self.view.isTracking { return }
            #endif
            let maximum = max(1, Swift.min(self.historyAsked ?? 0, self.historyKept ?? 0))
            if self.view.topRow(of: maximum) != row { self.view.scroll(toRow: row) }
            if tries > 1 { self.keepInView(row: row, tries: tries - 1) }
        }
    }

    /// A replay was drawn. One that brought earlier lines leaves in view
    /// the line that was there, now further down the buffer.
    private func replayDrawn() {
        #if os(macOS)
        // The size that fits, which waited for the replay.
        if foreignSize == nil, hasLaidOut { setGrid(naturalSize) }
        #endif
        guard let inView else { return }
        self.inView = nil
        let loaded = min(historyAsked ?? 0, historyKept ?? 0)
        let target = max(0, loaded - inView.loaded + inView.top)
        guard loaded > 0 else {
            loadingHistory = false
            return
        }
        // The emulator follows its output to the bottom on its next frames,
        // after the replay it just drew: the line is put back in view after
        // them, and again until it stays, unless a finger moves the view.
        #if os(iOS)
        // A swipe still coasting would carry the view on from where it was
        // in the lines it had before: it is stopped first.
        view.setContentOffset(view.contentOffset, animated: false)
        #endif
        view.scroll(toRow: target)
        keepInView(row: target, tries: 8)
        loadingHistory = false
    }

    // MARK: Out of sight (PERF-15)

    /// How many lines above its screen a terminal nobody looks at keeps.
    /// The host keeps them all: ten sessions of 20,000 lines took the Mac
    /// app 220 MB, for terminals of which one was looked at.
    public static let linesOutOfSight = 500
    /// Whether it keeps only those, until it is looked at.
    public private(set) var keepsFewLines = false
    /// How far back it scrolls once looked at.
    private var scrollback = TerminalController.scrollbackLines

    /// How many lines it has above its screen. Nil where the emulator does
    /// not say: on the phone while a program has the other screen (`top`).
    public var linesAbove: Int? { view.linesAbove }

    /// Keeps the last lines only, and gives back the memory of the others.
    public func keepFewLines() {
        guard !keepsFewLines else { return }
        keepsFewLines = true
        view.keepLines(Self.linesOutOfSight)
    }

    /// Room for all of the session's lines again. Returns whether the host
    /// may have some that this terminal has not: it is as full as it may be.
    public func keepAllLines() -> Bool {
        guard keepsFewLines else { return false }
        let isFull = linesAbove.map { $0 >= Self.linesOutOfSight } ?? true
        keepsFewLines = false
        view.keepLines(scrollback)
        return isFull
    }

    /// Whether the user has scrolled up to read earlier lines.
    public var isScrolledUp: Bool { view.isScrolledUp }

    /// Sends bytes as if they were typed in the terminal.
    public func type(_ bytes: [UInt8]) {
        onInput?(Data(bytes))
    }

    /// Whether the program asked for bracketed paste (mode 2004), as the
    /// emulator has it from what the program wrote, or from the screen the
    /// host wrote out on attaching, which carries the mode.
    public var bracketedPasteMode: Bool { view.pastesInBrackets }

    /// How the cursor is drawn until the program asks for another, and how
    /// far back the terminal scrolls (Settings > Shell).
    public func setLooks(cursor: TerminalCursor, blinks: Bool, scrollback: Int) {
        view.setCursor(cursor, blinks: blinks)
        self.scrollback = scrollback
        if !keepsFewLines { view.keepLines(scrollback) }
    }

    public func setFontSize(_ size: CGFloat) {
        view.font = TerminalStyle.font(size: size)
        // The grid's size in points changed with the cells, so a container
        // that sizes the view to another device's grid has to place it again.
        #if os(macOS)
        // Its container holds it in a view of its own.
        view.superview?.superview?.needsLayout = true
        #else
        view.superview?.setNeedsLayout()
        #endif
    }

    /// The user is using the session here: asks to drive it at the grid
    /// that fits this view.
    public func claimSize() {
        guard hasLaidOut else {
            // Not laid out yet, so the size is not known. Claim once it is.
            claimWhenLaidOut = true
            return
        }
        pendingReport?.cancel()
        onClaim?(naturalSize)
    }

    /// The host changed the PTY size. When another device drives, show its
    /// grid as is rather than our own, so the content lines up.
    public func hostResized(to size: TermSize, driver: Bool) {
        isDriver = driver
        // What fits is made up until it was laid out (SIZE-19).
        foreignSize = driver || hasLaidOut && size == naturalSize ? nil : size
        sessionSize = size
        #if os(iOS)
        // The session's own, also when another fits here by now: what comes
        // next is drawn for this one, and the other was asked for (SIZE-16).
        setGrid(size)
        view.superview?.setNeedsLayout()
        #else
        // Until this view has been laid out, the grid that fits it is not
        // known: the session keeps its own rather than a made-up one. Once
        // the view is on screen it reports what fits and the session follows.
        // Not while a replay is on its way, which is made for the size the
        // session has: `replayDrawn` does it then (SIZE-18).
        setGrid(driver && hasLaidOut && !isReplaying ? naturalSize : size)
        #endif
    }

    private func setGrid(_ size: TermSize) {
        guard grid != size else { return }
        grid = size
        applyingRemoteSize = true
        view.resize(to: size)
        applyingRemoteSize = false
        // A session that changes hands is drawn again for its new size.
        // Whoever was reading further up is brought back to the screen as
        // it is now, rather than left at a place in the old output that no
        // longer lines up, with the prompt out of sight.
        view.scrollToBottom()
    }

    /// Layout can change several times in a row (a window being dragged, the
    /// iOS keyboard sliding in). Only the size it settles on is reported.
    private func reportNaturalSizeSoon() {
        pendingReport?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Reported even while another device drives: the host does not
            // act on it then, but uses it when the user types here again.
            if self.claimWhenLaidOut {
                self.claimWhenLaidOut = false
                self.onClaim?(self.naturalSize)
            } else {
                self.onResize?(self.naturalSize)
            }
        }
        pendingReport = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// The grid that fits the view, or the one its emulator just took.
    private func fits(_ reported: TermSize) {
        guard !applyingRemoteSize else { return }
        if let foreignSize {
            // While another device drives, the view is sized to that
            // device's grid, so what it reports is that grid or a layout
            // pass on the way to it. It is never the size that fits here;
            // that comes from `containerResized`.
            #if os(iOS)
            grid = reported
            #endif
            if reported != foreignSize {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.foreignSize == foreignSize else { return }
                    self.setGrid(foreignSize)
                }
            }
            return
        }
        // The view fills its container and picked the grid that fits it.
        naturalSize = reported
        #if os(macOS)
        // A replay is drawn at the size it was made for: in fewer rows its
        // own would push its first ones out of the screen (SIZE-18).
        if !isReplaying { setGrid(reported) }
        #else
        grid = reported
        #endif
        hasLaidOut = true
        reportNaturalSizeSoon()
    }
}

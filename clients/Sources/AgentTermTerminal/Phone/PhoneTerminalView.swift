#if os(iOS)
import AgentTermProtocol
import SwiftTerm
import UIKit

/// The iPhone's and iPad's terminal: SwiftTerm's, behind the same calls as
/// the Mac's own (`MacTerminalView`).
///
/// It tells what its emulator answers apart from what the user types (#293).
/// Both reach the terminal's delegate as bytes to send; here the emulator's
/// answers (which terminal it is, where the cursor is) go to `onAnswer`
/// instead, so that a replay of what a session once asked its terminal can
/// hold back only those, never a key the user typed meanwhile.
public final class PhoneTerminalView: TerminalView, TerminalViewDelegate {
    /// What the user typed, pasted or did in the terminal.
    public var onType: ((Data) -> Void)?
    /// What the emulator answers, on the main thread, in order.
    public var onAnswer: (@MainActor (Data) -> Void)?
    /// The grid it has now, picked to fit its frame.
    public var onFit: ((TermSize) -> Void)?
    public var onLink: ((URL) -> Void)?
    /// The path of a file that can be read here was touched.
    public var onFile: ((String) -> Void)?
    public var onCopy: ((String) -> Void)?
    /// Scrolled to the first line there is.
    public var onTop: (() -> Void)?

    private var offsetWatch: NSKeyValueObservation?

    public init(font: UIFont, scrollback: Int) {
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        self.font = font
        nativeBackgroundColor = TerminalStyle.background
        nativeForegroundColor = TerminalStyle.foreground
        terminalDelegate = self
        changeScrollback(scrollback)
        // Full-width characters at the size of their two cells: see `WideGlyphs`.
        glyphFallbackProvider = WideGlyphs.shared
        // The emulator brings a key bar of its own above the keyboard, which
        // appears when the terminal is tapped. The app has its own key bar
        // under the terminal, so that one would be a second, different row
        // of keys that comes and goes.
        inputAccessoryView = nil
        // Drawn on the GPU: drawing every frame on the processor made
        // scrolling stutter on the phone (PERF-6). It falls back to the
        // processor by itself where Metal is not there.
        try? setUseMetal(true)
        // Scrolled by a finger to the top of what is loaded: the lines above
        // it are asked for (HIST-6). The emulator does not say it scrolled
        // while a finger moves the view, so where the view is is watched.
        offsetWatch = observe(\.contentOffset, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                guard view.contentOffset.y <= 1, view.isDecelerating else { return }
                self?.sayAtTop()
            }
        }
        panGestureRecognizer.addTarget(self, action: #selector(dragged))
        // What a touch is on is worked out here (`TouchedText`): the
        // emulator knows no "README.md", and took the touch on any path of
        // a source file, to do nothing with it.
        touchLinkActivation = .none
        let onText = UITapGestureRecognizer(target: self, action: #selector(touchedText))
        onText.delegate = textTouches
        textTouches.target = { [weak self] in self?.text(at: $0) }
        addGestureRecognizer(onText)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    /// Not while a finger is on it: the view is the finger's then, and the
    /// emulator cannot put the line that was in view back there once the
    /// lines above it have come (#383).
    private func sayAtTop() {
        guard !isTracking else { return }
        onTop?()
    }

    /// A finger lifted at the top without a push: nothing moves after it.
    @objc private func dragged(_ drag: UIPanGestureRecognizer) {
        guard drag.state == .ended || drag.state == .cancelled else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, contentOffset.y <= 1 else { return }
            sayAtTop()
        }
    }

    private let textTouches = TextTouches()

    @objc private func touchedText(_ tap: UITapGestureRecognizer) {
        switch text(at: tap.location(in: self)) {
        case .web(let url): onLink?(url)
        case .file(let path): onFile?(path)
        case nil: break
        }
    }

    /// The address or the file's path at a point of the view. A link the
    /// program made itself (OSC 8) is what it says, whatever its text is.
    public func text(at point: CGPoint) -> TouchedText? {
        if let link = linkRequest(at: point), link.isExplicit { return TouchedText.meaning(of: link.link) }
        guard let screen = terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)), screen.dimensions.rows > 0, screen.dimensions.cols > 0 else { return nil }
        let cell = CGSize(width: gridSize.width / CGFloat(screen.dimensions.cols), height: gridSize.height / CGFloat(screen.dimensions.rows))
        // Its rows are numbered from the first there ever was; the view has
        // those still kept, one under the other.
        let kept = Int((contentSize.height / cell.height).rounded())
        let touched = screen.liveTopRow + screen.dimensions.rows - kept + Int(point.y / cell.height)
        // As far around it as one path goes.
        guard let around = terminalContentSnapshot(region: .rows((touched - Self.rowsAround)..<(touched + Self.rowsAround + 1))),
            let row = around.rows.firstIndex(where: { $0.absoluteRow == touched })
        else { return nil }
        let rows = around.rows.map { row in
            TouchedText.Row(
                cells: row.cells.indices.map { index in
                    // The second column of a wide character, which is no blank.
                    index > 0 && row.cells[index - 1].width == 2 ? "" : row.cells[index].text
                }, isWrapped: row.isWrapped)
        }
        return TouchedText.at(row: row, column: Int(point.x / cell.width), in: rows)
    }

    private static let rowsAround = 12

    /// No one shows it any more. Without this the screen's clock and the
    /// notification center keep what SwiftTerm gave them for each terminal
    /// there ever was (#376). While the GPU still draws a frame it cannot be
    /// closed, and is a moment later.
    func close() {
        guard !updateUiClosed() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.close() }
    }

    private var sizeLaidOut = CGSize.zero

    /// The emulator scrolls to its last row only when the room gives another
    /// number of rows. A little less room (the place to write one line
    /// higher, a bar that comes), or this phone's own size again after a
    /// Mac's, left the last rows under the lower edge until something was
    /// written (SIZE-15).
    public override func layoutSubviews() {
        let isResized = bounds.size != sizeLaidOut
        sizeLaidOut = bounds.size
        let follows = !isScrolledUp
        super.layoutSubviews()
        if isResized, follows, !isTracking { scrollTo(row: .max, notifyAccessibility: false) }
    }

    // MARK: What the controller asks of it

    var gridSize: CGSize { getOptimalFrameSize().size }
    var isOnOtherScreen: Bool { terminalInputStateSnapshot()?.isAlternateBuffer == true }
    var pastesInBrackets: Bool { terminalInputStateSnapshot()?.bracketedPasteMode ?? false }
    var isScrolledUp: Bool { canScroll && scrollPosition < 0.999 }

    /// Worked out from the scroll bar, as the emulator says it nowhere else;
    /// it stops counting at a hundred screens.
    var linesAbove: Int? {
        let thumb = scrollThumbsize
        guard thumb > 0, let rows = terminalInputStateSnapshot()?.dimensions.rows else { return nil }
        return Int((Double(rows) / Double(thumb)).rounded()) - rows
    }

    /// The first row in sight, with this many lines above the screen: the
    /// emulator says where it is as a share of them.
    func topRow(of loaded: Int) -> Int { Int((scrollPosition * Double(loaded)).rounded()) }

    func feed(_ data: Data) { feed(byteArray: ArraySlice([UInt8](data))) }
    func keepLines(_ count: Int) { changeScrollback(count) }
    func scroll(toRow row: Int) { scrollTo(row: row) }
    func scrollToBottom() {
        scroll(toPosition: 1)
        setNeedsDisplay()
    }
    /// Through its own size, from which the emulator works its grid out: its
    /// `resize(cols:rows:)` also resets the modes the program set.
    func resize(to size: TermSize) {
        let now = gridSize
        guard let grid = terminalInputStateSnapshot()?.dimensions, grid.cols > 0, grid.rows > 0, now.width > 0, now.height > 0 else {
            return resize(cols: size.cols, rows: size.rows)
        }
        let cell = CGSize(width: now.width / CGFloat(grid.cols), height: now.height / CGFloat(grid.rows))
        bounds.size = Self.size(ofGrid: CGSize(width: cell.width * CGFloat(size.cols), height: cell.height * CGFloat(size.rows)))
        setNeedsLayout()
        layoutIfNeeded()
        if let taken = terminalInputStateSnapshot()?.dimensions, taken.cols != size.cols || taken.rows != size.rows {
            resize(cols: size.cols, rows: size.rows)
        }
    }

    /// The size its view has for a grid: a little slack, so that rounding
    /// never costs the last column or row.
    static func size(ofGrid grid: CGSize) -> CGSize { CGSize(width: grid.width + 0.5, height: grid.height + 0.5) }

    /// Where the cursor's row ends, from the top of the screen.
    var cursorBottom: CGFloat? {
        guard let screen = terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)), screen.dimensions.rows > 0 else { return nil }
        return CGFloat(screen.cursorRow - screen.liveTopRow + 1) * gridSize.height / CGFloat(screen.dimensions.rows)
    }

    func setCursor(_ cursor: TerminalCursor, blinks: Bool) {
        switch cursor {
        case .block: setCursorStyle(blinks ? .blinkBlock : .steadyBlock)
        case .underline: setCursorStyle(blinks ? .blinkUnderline : .steadyUnderline)
        case .bar: setCursorStyle(blinks ? .blinkBar : .steadyBar)
        }
    }

    // MARK: What the emulator says

    nonisolated public override func send(source: Terminal, data: ArraySlice<UInt8>) {
        let bytes = Data(data)
        // On the main thread after what was fed before it, as the view
        // itself sends it on.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onAnswer?(bytes) }
        }
    }

    nonisolated public func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Data(data)
        MainActor.assumeIsolated { onType?(bytes) }
    }

    nonisolated public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated { onFit?(TermSize(cols: newCols, rows: newRows)) }
    }

    nonisolated public func scrolled(source: TerminalView, position: Double) {
        // At the top of what is loaded: the lines above it are asked for.
        guard position <= 0.001 else { return }
        DispatchQueue.main.async { [weak self] in self?.sayAtTop() }
    }

    /// Of a pointer's click with Command held.
    nonisolated public func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard case .web(let url)? = TouchedText.meaning(of: link) else { return }
        DispatchQueue.main.async { [weak self] in self?.onLink?(url) }
    }

    nonisolated public func clipboardCopy(source: TerminalView, content: Data) {
        guard let text = String(data: content, encoding: .utf8) else { return }
        DispatchQueue.main.async { [weak self] in self?.onCopy?(text) }
    }

    nonisolated public func setTerminalTitle(source: TerminalView, title: String) {}
    nonisolated public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated public func bell(source: TerminalView) {}
    nonisolated public func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    nonisolated public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// Lets a touch through to the terminal at once unless it is on an address
/// or a file, and after two touches, which select a word.
private final class TextTouches: NSObject, UIGestureRecognizerDelegate {
    var target: (CGPoint) -> TouchedText? = { _ in nil }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool { target(gesture.location(in: gesture.view)) != nil }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { Self.touches(of: other, in: gesture) == 1 }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        Self.touches(of: other, in: gesture).map { $0 > 1 } ?? false
    }

    private static func touches(of other: UIGestureRecognizer, in gesture: UIGestureRecognizer) -> Int? {
        other.view === gesture.view ? (other as? UITapGestureRecognizer)?.numberOfTapsRequired : nil
    }
}
#endif

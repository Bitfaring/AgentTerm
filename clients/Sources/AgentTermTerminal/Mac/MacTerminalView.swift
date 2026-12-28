#if os(macOS)
import AgentTermProtocol
import AppKit
import Carbon.HIToolbox
import GhosttyVt
import QuartzCore

/// The Mac's terminal: a `TerminalEngine`, what `TerminalRenderer` draws of
/// it, and the keyboard, the input methods and the mouse of it.
///
/// Nothing runs while nothing changes: a frame is drawn when there is
/// something new to show, at most once for each refresh of the display.
@MainActor
public class MacTerminalView: NSView, @preconcurrency NSTextInputClient, NSUserInterfaceValidations {
    /// What the user typed, pasted or did with the mouse.
    public final var onType: ((Data) -> Void)?
    /// What the emulator answers the program, apart from what the user
    /// types (#293): a replay holds back only these.
    public final var onAnswer: ((Data) -> Void)?
    /// Another grid fits the view.
    public final var onFit: ((TermSize) -> Void)?
    public final var onLink: ((URL) -> Void)?
    public final var onCopy: ((String) -> Void)?
    /// Scrolled to the first line there is.
    public final var onTop: (() -> Void)?

    let engine: TerminalEngine
    var renderer: TerminalRenderer?
    /// Over one another: the text, the cursor and the scroll bar's knob.
    let textLayer = CALayer(), cursorLayer = CALayer(), knobLayer = CALayer()
    /// The strips of the text that are on show, in `textLayer`.
    var strips: [Int: CALayer] = [:]
    private var link: CADisplayLink?
    private var occlusion: NSObjectProtocol?
    private var keyWindow: [NSObjectProtocol] = []

    public final var font: NSFont {
        didSet {
            guard font != oldValue else { return }
            measure()
        }
    }
    var scale: CGFloat = 2
    private(set) var metrics: CellMetrics
    /// The grid it was told to have; until then, the one that fits.
    public private(set) final var grid: TermSize

    public init(font: NSFont, scrollback: Int) {
        self.font = font
        scale = NSScreen.main?.backingScaleFactor ?? 2
        metrics = CellMetrics(font: GlyphAtlas.pixelFont(font, scale: scale))
        grid = TermSize(cols: 80, rows: 24)
        engine = TerminalEngine(size: grid, scrollback: scrollback)
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.masksToBounds = true
        layer?.backgroundColor = TerminalStyle.background.cgColor
        for part in [textLayer, cursorLayer, knobLayer] {
            part.anchorPoint = .zero
            part.actions = Self.still
            layer?.addSublayer(part)
        }
        cursorLayer.isHidden = true
        knobLayer.opacity = 0
        knobLayer.backgroundColor = NSColor(white: 1, alpha: 0.35).cgColor
        engine.setColors(TerminalStyle.engineColors)
        engine.onAnswer = { [weak self] bytes in self?.onAnswer?(bytes) }
        engine.onCopy = { [weak self] text in self?.onCopy?(text) }
        // The frame a program wants left on screen while it draws the next.
        engine.onHold = { [weak self] in
            guard let self else { return }
            self.holds += 1
            self.renderer?.capture(self.engine)
        }
    }

    /// Nothing of it fades or slides by itself.
    static let still: [String: CAAction] = [
        "contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "opacity": NSNull(), "hidden": NSNull(), "sublayers": NSNull(),
        "backgroundColor": NSNull(),
    ]

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    isolated deinit {
        link?.invalidate()
        autoscroll?.invalidate()
        for token in keyWindow + [occlusion].compactMap({ $0 }) { NotificationCenter.default.removeObserver(token) }
    }

    public override var isFlipped: Bool { true }
    public override var isOpaque: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    // MARK: The grid and its size

    private func measure() {
        metrics = CellMetrics(font: GlyphAtlas.pixelFont(font, scale: scale))
        renderer?.setFont(font, scale: scale)
        cursorShown = nil
        fit()
    }

    /// The size in points of a grid of this terminal's cells.
    public final func size(of grid: TermSize) -> CGSize {
        CGSize(width: CGFloat(grid.cols * metrics.width) / scale, height: CGFloat(grid.rows * metrics.height) / scale)
    }

    /// The size in points of the grid it has.
    public final var gridSize: CGSize { size(of: grid) }

    private func fit() {
        updateGeometry()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let fitting = TerminalMetrics.grid(for: bounds.size, cell: size(of: TermSize(cols: 1, rows: 1)))
        if fitting != fitted {
            fitted = fitting
            onFit?(fitting)
        }
        redraw()
    }

    private var fitted: TermSize?

    private func updateGeometry() {
        engine.geometry = TerminalEngine.Geometry(
            cellWidth: metrics.width, cellHeight: metrics.height, padding: 0, width: max(1, Int(bounds.width * scale)),
            height: max(1, Int(bounds.height * scale)))
    }

    public final func resize(to size: TermSize) {
        grid = size
        engine.resize(size)
        shift = 0
        redraw()
    }

    public override func setFrameSize(_ size: NSSize) {
        let old = frame.size
        super.setFrameSize(size)
        guard old != size else { return }
        fit()
    }

    // MARK: Output

    public final func feed(_ data: Data) {
        TerminalTiming.fed()
        engine.feed(data)
        if engine.isAlternate { shift = 0 }
        quietLater()
        if engine.isHeld { limitHold() }
        output()
    }

    private var lastDrawn: CFTimeInterval = 0

    /// Drawn at once after a quiet moment, which is what typing gives: the
    /// echo is on screen a refresh sooner than if it waited for the display.
    /// What keeps coming is drawn once for each refresh.
    private func output() {
        guard let link else { return needsFrame = true }
        needsFrame = true
        let refresh = 1 / Double(max(window?.screen?.maximumFramesPerSecond ?? 60, 1))
        if link.isPaused || lastDrawn == 0, CACurrentMediaTime() - lastDrawn >= refresh { drawFrame(isEcho: true) }
        // Asked of again only while something is left to draw.
        link.isPaused = !needsFrame && !engine.isHeld
    }

    /// A program that asked to wait with drawing and never says it is done
    /// is not waited for.
    private var holds = 0
    private var limitedHold = 0
    private func limitHold() {
        guard limitedHold != holds else { return }
        limitedHold = holds
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, holds] in
            guard let self, self.engine.isHeld, self.holds == holds else { return }
            self.engine.endHold()
            self.redraw()
        }
    }

    /// Once the terminal is quiet: packs the lines above the screen and
    /// lets go of the strips that are not shown.
    private var isWaitingForQuiet = false
    private var lastUsed: CFTimeInterval = 0
    private func quietLater() {
        lastUsed = CACurrentMediaTime()
        guard !isWaitingForQuiet else { return }
        isWaitingForQuiet = true
        lookForQuiet()
    }

    private func lookForQuiet() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            if self.lastUsed > CACurrentMediaTime() - 1.5 { return self.lookForQuiet() }
            self.isWaitingForQuiet = false
            self.engine.compress()
            if self.renderer?.rest() == true { self.redraw() }
        }
    }

    public final func keepLines(_ count: Int) {
        engine.keepLines(count)
        quietLater()
        redraw()
    }

    public final func setCursor(_ cursor: TerminalCursor, blinks: Bool) {
        engine.setCursor(cursor, blinks: blinks)
        redraw()
    }

    // MARK: Drawing

    private var needsFrame = true

    final func redraw() {
        needsFrame = true
        link?.isPaused = false
    }

    /// Of a window that is about to be shown, too: its first picture is there
    /// as it opens.
    private var isInSight: Bool {
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        return window.occlusionState.contains(.visible) || lastDrawn == 0
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for token in keyWindow + [occlusion].compactMap({ $0 }) { NotificationCenter.default.removeObserver(token) }
        keyWindow = []
        occlusion = nil
        link?.invalidate()
        link = nil
        guard let window else { return forgetPictures() }
        occlusion = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.sightChanged() }
        }
        keyWindow = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.focusChanged() }
            }
        }
        let link = displayLink(target: self, selector: #selector(refresh))
        link.add(to: .main, forMode: .common)
        link.isPaused = false
        self.link = link
        viewDidChangeBackingProperties()
        redraw()
    }

    // Hidden with what it is in: Settings are shown over the terminals.
    public override func viewDidHide() {
        super.viewDidHide()
        forgetPictures()
    }

    /// Drawn at once, so that no empty terminal is seen first.
    public override func viewDidUnhide() {
        super.viewDidUnhide()
        redraw()
        drawFrame(isEcho: false)
    }

    private func sightChanged() {
        TerminalTiming.seen(window?.occlusionState.contains(.visible) == true)
        if isInSight { redraw() } else { forgetPictures() }
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let now = window?.backingScaleFactor, now != scale else { return }
        scale = now
        measure()
    }

    /// The pictures, which are most of what a terminal takes, are there only
    /// while it is seen.
    private func forgetPictures() {
        renderer = nil
        for strip in strips.values { strip.removeFromSuperlayer() }
        strips = [:]
        cursorLayer.contents = nil
        cursorShown = nil
        needsFrame = true
    }

    @objc private func refresh() {
        if !drawFrame(isEcho: false) { link?.isPaused = true }
    }

    /// Whether there may be more to draw at the next refresh.
    @discardableResult
    private func drawFrame(isEcho: Bool) -> Bool {
        guard needsFrame, isInSight, bounds.width > 0, bounds.height > 0 else { return false }
        let renderer = renderer ?? TerminalRenderer(font: font, scale: scale)
        self.renderer = renderer
        if !engine.isHeld { renderer.capture(engine) }
        renderer.update(from: engine)
        let width = max(1, Int(bounds.width * scale)), height = max(1, Int(bounds.height * scale))
        // The other picture is still on screen: at the next refresh.
        guard let picture = renderer.draw(width: width, height: height, composing: composing, shift: shift) else { return true }
        needsFrame = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place(picture, on: renderer.background)
        placeCursor(renderer)
        placeKnob()
        CATransaction.commit()
        if isEcho { CATransaction.flush() }
        TerminalTiming.shown(in: self)
        lastDrawn = CACurrentMediaTime()
        quietLater()
        return true
    }

    var backgroundShown: UInt32?

    // MARK: The keyboard's focus and the cursor

    private var hasKeyboard: Bool { window?.isKeyWindow == true && window?.firstResponder === self }

    public override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.focusChanged() }
        return true
    }

    public override func resignFirstResponder() -> Bool {
        unmarkText()
        DispatchQueue.main.async { [weak self] in self?.focusChanged() }
        return true
    }

    private func focusChanged() {
        if engine.isOn(1004), hasKeyboard != saidFocused {
            saidFocused = hasKeyboard
            onType?(Data((hasKeyboard ? "\u{1b}[I" : "\u{1b}[O").utf8))
        }
        redraw()
    }
    private var saidFocused = false

    private struct CursorLook: Equatable {
        var cursor: TerminalRenderer.Cursor
        var isFocused: Bool
        // periphery:ignore - another value has the cursor drawn again
        var isComposing: Bool
    }
    /// What the cursor's own picture is of.
    private var cursorShown: CursorLook?
    /// Something was typed: it is seen from that moment.
    var startsBlinkingAnew = false
    /// It blinks for so long and then stays: a terminal left alone does
    /// nothing at all, nor does the system for it.
    private static let blinkTime = 1.2, blinks: Float = 250

    private func placeCursor(_ renderer: TerminalRenderer) {
        var look = CursorLook(cursor: renderer.cursor, isFocused: hasKeyboard, isComposing: !composing.isEmpty)
        (look.cursor.column, look.cursor.row) = (0, 0)
        if look != cursorShown {
            cursorShown = look
            cursorLayer.contents = renderer.cursorPicture(isFocused: look.isFocused)
            cursorLayer.isHidden = cursorLayer.contents == nil
            cursorLayer.contentsScale = scale
            startsBlinkingAnew = true
        }
        let place = renderer.cursorFrame
        cursorLayer.frame = CGRect(x: place.minX / scale, y: place.minY / scale, width: place.width / scale, height: place.height / scale)
        let blinks = look.isFocused && look.cursor.blinks && !cursorLayer.isHidden
        guard blinks != (cursorLayer.animation(forKey: "blink") != nil) || startsBlinkingAnew else { return }
        startsBlinkingAnew = false
        cursorLayer.removeAnimation(forKey: "blink")
        guard blinks else { return }
        // The system blinks it: the app is not woken for it.
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [1, 0]
        blink.keyTimes = [0, 0.5, 1]
        blink.calculationMode = .discrete
        blink.duration = Self.blinkTime
        blink.repeatCount = Self.blinks
        blink.preferredFrameRateRange = CAFrameRateRange(minimum: 2, maximum: 10, preferred: 4)
        cursorLayer.add(blink, forKey: "blink")
    }

    // MARK: Scrolling

    /// How much of the row above the first is in sight, in pixels.
    var shift = 0
    var scrollRemainder = 0.0
    var barShownUntil: CFTimeInterval = 0
    var knobMoved = false

    // MARK: Keys

    /// While a key is given to the input method: the text it made of it, and
    /// whether it left the key itself to the terminal.
    var made: [String]?
    var isLeft = false

    // MARK: Input methods

    var composing = ""

    // MARK: The mouse

    var dragging: Drag?
    var autoscroll: Timer?
    var dragPlace = CGPoint.zero, dragsBlock = false

    // MARK: Copy, paste, find

    var findBar: TerminalFindBar?
}

extension TerminalEngine {
    /// Whether the program takes keys the old way, not by Kitty's protocol.
    var usesPlainKeys: Bool {
        var flags: UInt8 = 0
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_KITTY_KEYBOARD_FLAGS, &flags)
        return flags == 0
    }
}
#endif

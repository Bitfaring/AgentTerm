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
    private var renderer: TerminalRenderer?
    /// Over one another: the text, the cursor and the scroll bar's knob.
    private let textLayer = CALayer(), cursorLayer = CALayer(), knobLayer = CALayer()
    /// The strips of the text that are on show, in `textLayer`.
    private var strips: [Int: CALayer] = [:]
    private var link: CADisplayLink?
    private var occlusion: NSObjectProtocol?
    private var keyWindow: [NSObjectProtocol] = []

    public final var font: NSFont {
        didSet {
            guard font != oldValue else { return }
            measure()
        }
    }
    private var scale: CGFloat = 2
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
    private static let still: [String: CAAction] = [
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

    private var backgroundShown: UInt32?

    /// Puts the strips where they are now. One that only moved stays as it is.
    private func place(_ picture: [TerminalRenderer.Placed], on background: UInt32) {
        if background != backgroundShown {
            backgroundShown = background
            layer?.backgroundColor = CGColor(
                srgbRed: CGFloat(background >> 16 & 0xFF) / 255, green: CGFloat(background >> 8 & 0xFF) / 255, blue: CGFloat(background & 0xFF) / 255, alpha: 1)
        }
        var free = strips.filter { strip in !picture.contains { $0.id == strip.key } }
        for part in picture {
            let strip: CALayer
            if let known = strips[part.id] {
                strip = known
            } else if let (id, known) = free.popFirst() {
                strips[id] = nil
                strip = known
            } else {
                strip = CALayer()
                strip.anchorPoint = .zero
                strip.isOpaque = true
                strip.actions = Self.still
                textLayer.addSublayer(strip)
            }
            strips[part.id] = strip
            if strip.contents as AnyObject? !== part.surface {
                strip.contentsScale = scale
                strip.contents = part.surface
                strip.bounds = CGRect(x: 0, y: 0, width: CGFloat(part.surface.width) / scale, height: CGFloat(part.surface.height) / scale)
            }
            strip.position = CGPoint(x: 0, y: CGFloat(part.y) / scale)
        }
        for (id, strip) in free {
            strip.removeFromSuperlayer()
            strips[id] = nil
        }
    }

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
    private var startsBlinkingAnew = false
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
    private var shift = 0
    private var scrollRemainder = 0.0
    private var barShownUntil: CFTimeInterval = 0

    public final var isScrolledUp: Bool {
        let bar = engine.scrollbar
        return bar.offset + bar.length < bar.total || shift > 0
    }

    /// The first row in sight, counted from the first line there is.
    final func topRow(of _: Int) -> Int { engine.scrollbar.offset }

    final var linesAbove: Int? { engine.linesOnMain }
    final var isOnOtherScreen: Bool { engine.isAlternate }

    public final func scroll(toRow row: Int) {
        engine.scroll(toRow: row)
        shift = 0
        scrolled()
    }

    public final func scrollToBottom() {
        guard isScrolledUp else { return }
        engine.scrollToBottom()
        shift = 0
        redraw()
    }

    private func scrollPage(up: Bool) {
        engine.scroll(by: up ? -(grid.rows - 1) : grid.rows - 1)
        shift = 0
        scrolled()
    }

    /// Moves the lines by pixels: down, to earlier ones, for more than zero.
    private func scroll(byPixels pixels: Int) {
        let height = metrics.height, bar = engine.scrollbar
        // From the first line's top, as if all lines were in one long picture.
        let last = (bar.total - bar.length) * height
        let place = min(max(0, bar.offset * height - shift - pixels), last)
        let row = (place + height - 1) / height
        if row != bar.offset { engine.scroll(toRow: row) }
        shift = row * height - place
        scrolled()
        if place == 0 { onTop?() }
    }

    private func scrolled() {
        barShownUntil = CACurrentMediaTime() + Self.knobTime
        knobMoved = true
        redraw()
    }

    /// How long the knob is seen after the last scrolling.
    private static let knobTime = 1.25
    private var knobMoved = false

    private func placeKnob() {
        guard knobMoved || isDraggingKnob, let knob = knobFrame else { return }
        knobMoved = false
        let width: CGFloat = 6
        knobLayer.cornerRadius = width / 2
        knobLayer.frame = CGRect(x: bounds.width - width - 2, y: knob.top / scale, width: width, height: knob.height / scale)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.8, 1]
        fade.duration = Self.knobTime
        knobLayer.add(fade, forKey: "fade")
    }

    private var knobFrame: (top: Double, height: Double)? {
        let bar = engine.scrollbar
        guard bar.total > bar.length, bar.length > 0 else { return nil }
        let all = Double(bounds.height * scale)
        let height = max(Double(24 * scale), all * Double(bar.length) / Double(bar.total))
        let place = (Double(bar.offset) - Double(shift) / Double(metrics.height)) / Double(bar.total - bar.length)
        return (place * (all - height), height)
    }

    public override func scrollWheel(with event: NSEvent) {
        let isPrecise = event.hasPreciseScrollingDeltas
        // A wheel that clicks gives lines, a trackpad points.
        let pixels = event.scrollingDeltaY * (isPrecise ? scale : CGFloat(metrics.height) * 3)
        guard pixels != 0 else { return }
        let mods = modifiers(event.modifierFlags)
        let toProgram = engine.tracksMouse && !event.modifierFlags.contains(.shift)
        guard toProgram || engine.isAlternate else { return scroll(byPixels: Int(pixels.rounded())) }
        // A program takes whole rows.
        scrollRemainder += Double(pixels) / Double(metrics.height)
        let rows = Int(scrollRemainder)
        scrollRemainder -= Double(rows)
        guard rows != 0 else { return }
        var bytes = Data()
        for _ in 0..<min(abs(rows), 100) {
            if toProgram {
                bytes += engine.encodeMouse(GHOSTTY_MOUSE_ACTION_PRESS, rows > 0 ? .wheelUp : .wheelDown, isHeld: false, mods: mods, at: place(of: event))
            } else if engine.isOn(1007) {
                bytes += engine.encode(TerminalEngine.Key(code: rows > 0 ? GHOSTTY_KEY_ARROW_UP : GHOSTTY_KEY_ARROW_DOWN))
            }
        }
        if !bytes.isEmpty { onType?(bytes) }
    }

    // MARK: Keys

    private func modifiers(_ flags: NSEvent.ModifierFlags) -> GhosttyMods {
        var mods = 0
        if flags.contains(.shift) { mods |= Int(GHOSTTY_MODS_SHIFT) }
        if flags.contains(.control) { mods |= Int(GHOSTTY_MODS_CTRL) }
        if flags.contains(.option) { mods |= Int(GHOSTTY_MODS_ALT) }
        if flags.contains(.command) { mods |= Int(GHOSTTY_MODS_SUPER) }
        if flags.contains(.capsLock) { mods |= Int(GHOSTTY_MODS_CAPS_LOCK) }
        return GhosttyMods(mods)
    }

    /// Sent on, with the terminal back at its last lines.
    final func sendTyped(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        scrollToBottom()
        if engine.hasSelection {
            engine.selectNothing()
            redraw()
        }
        startsBlinkingAnew = true
        onType?(bytes)
    }

    private func press(_ event: NSEvent, text: String) {
        var key = TerminalEngine.Key(code: MacKeys.key(for: event.keyCode))
        key.action = event.isARepeat ? GHOSTTY_KEY_ACTION_REPEAT : GHOSTTY_KEY_ACTION_PRESS
        key.mods = modifiers(event.modifierFlags)
        key.unshifted = event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        key.text = text
        if !text.isEmpty, event.modifierFlags.contains(.shift) { key.consumed = GhosttyMods(GHOSTTY_MODS_SHIFT) }
        sendTyped(engine.encode(key))
    }

    /// What a key types, but for control characters and the ones AppKit
    /// makes up for keys without any: those the emulator knows by the key.
    private static func typed(_ characters: String?) -> String {
        guard let characters, let first = characters.unicodeScalars.first, first.value >= 0x20, first.value != 0x7F,
            !(0xF700...0xF8FF).contains(first.value)
        else { return "" }
        return characters
    }

    /// While a key is given to the input method: the text it made of it, and
    /// whether it left the key itself to the terminal.
    private var made: [String]?
    private var isLeft = false

    public override func keyDown(with event: NSEvent) {
        TerminalTiming.pressed()
        let flags = event.modifierFlags
        if flags.contains(.command) {
            if NSApp.mainMenu?.performKeyEquivalent(with: event) != true { super.keyDown(with: event) }
            return
        }
        if !hasMarkedText() {
            // Page Up and Down look through the lines, unless a program has
            // the whole screen; so do Shift with them, Home and End.
            let plain = flags.intersection([.shift, .control, .option])
            if !engine.isAlternate, plain.isEmpty || plain == .shift {
                switch Int(event.keyCode) {
                case kVK_PageUp: return scrollPage(up: true)
                case kVK_PageDown: return scrollPage(up: false)
                case kVK_Home where plain == .shift: return scroll(toRow: 0)
                case kVK_End where plain == .shift: return scrollToBottom()
                default: break
                }
            }
            // Option and an arrow go by words, as in the Mac's own terminal.
            if plain == .option, engine.usesPlainKeys {
                if event.keyCode == UInt16(kVK_LeftArrow) { return sendTyped(Data("\u{1b}b".utf8)) }
                if event.keyCode == UInt16(kVK_RightArrow) { return sendTyped(Data("\u{1b}f".utf8)) }
            }
            // Control and Option (Meta) are the terminal's, not the input method's.
            if flags.contains(.control) { return press(event, text: "") }
            if flags.contains(.option) { return press(event, text: Self.typed(event.characters(byApplyingModifiers: flags.intersection(.shift)))) }
        }
        let wasComposing = hasMarkedText()
        made = []
        isLeft = false
        interpretKeyEvents([event])
        let texts = made ?? []
        made = nil
        if texts.count == 1, !wasComposing, !hasMarkedText(), !isLeft {
            // One key, its text: given as a key, for programs that ask for keys.
            return texts[0] == event.characters ? press(event, text: texts[0]) : sendTyped(Data(texts[0].utf8))
        }
        // A word an input method finished, and then the key if it did not
        // use it: Return after "việt" both ends the word and runs the line.
        for text in texts { sendTyped(Data(text.utf8)) }
        if hasMarkedText() { return }
        if isLeft || (texts.isEmpty && !wasComposing) { press(event, text: Self.typed(event.characters)) }
    }

    public override func keyUp(with event: NSEvent) {
        guard !engine.usesPlainKeys, !event.modifierFlags.contains(.command), !hasMarkedText() else { return }
        var key = TerminalEngine.Key(code: MacKeys.key(for: event.keyCode))
        key.action = GHOSTTY_KEY_ACTION_RELEASE
        key.mods = modifiers(event.modifierFlags)
        key.unshifted = event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        let bytes = engine.encode(key)
        if !bytes.isEmpty { onType?(bytes) }
    }

    public override func doCommand(by selector: Selector) {
        // Return, Delete, the arrows: the terminal makes its own of the key.
        isLeft = true
    }

    // MARK: Input methods

    private var composing = ""

    public func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        if !composing.isEmpty {
            composing = ""
            redraw()
        }
        guard !text.isEmpty else { return }
        if made != nil { made?.append(text) } else { sendTyped(Data(text.utf8)) }
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        composing = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        if !composing.isEmpty { scrollToBottom() }
        redraw()
    }

    public func unmarkText() {
        guard !composing.isEmpty else { return }
        composing = ""
        redraw()
    }

    public func hasMarkedText() -> Bool { !composing.isEmpty }
    public func markedRange() -> NSRange { composing.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: composing.utf16.count) }
    public func selectedRange() -> NSRange { NSRange(location: composing.utf16.count, length: 0) }
    public func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    public func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    public func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// Where the input method's own window goes: at the cursor.
    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window, let place = renderer?.cursorFrame else { return .zero }
        let rect = NSRect(x: place.minX / scale, y: place.minY / scale, width: place.width / scale, height: place.height / scale)
        return window.convertToScreen(convert(rect, to: nil))
    }

    // MARK: The mouse

    /// In pixels from the top left of the grid.
    private func place(of event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x * scale, y: point.y * scale - CGFloat(shift))
    }

    private func isForProgram(_ event: NSEvent) -> Bool { engine.tracksMouse && !event.modifierFlags.contains(.shift) }

    private func send(_ event: NSEvent, _ action: GhosttyMouseAction, _ button: TerminalEngine.Button?, isHeld: Bool) {
        let bytes = engine.encodeMouse(action, button, isHeld: isHeld, mods: modifiers(event.modifierFlags), at: place(of: event))
        if !bytes.isEmpty { onType?(bytes) }
    }

    private enum Drag { case selecting, program, knob(from: Double) }
    private var dragging: Drag?
    private var isDraggingKnob: Bool { if case .knob = dragging { true } else { false } }
    private var autoscroll: Timer?
    private var dragPlace = CGPoint.zero, dragsBlock = false

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = place(of: event)
        if event.modifierFlags.contains(.command), let url = engine.link(at: point) {
            onLink?(url)
            return
        }
        if let bar = knobFrame, CACurrentMediaTime() < barShownUntil, point.x > (bounds.width - 12) * scale {
            let y = point.y + CGFloat(shift)
            if y >= bar.top, y <= bar.top + bar.height {
                dragging = .knob(from: y - bar.top)
                return
            }
        }
        if isForProgram(event) {
            dragging = .program
            return send(event, GHOSTTY_MOUSE_ACTION_PRESS, .left, isHeld: true)
        }
        dragging = .selecting
        engine.beginSelecting(at: point, time: event.timestamp, repeatWithin: NSEvent.doubleClickInterval, distance: 4 * scale)
        redraw()
    }

    public override func mouseDragged(with event: NSEvent) {
        switch dragging {
        case .program: send(event, GHOSTTY_MOUSE_ACTION_MOTION, .left, isHeld: true)
        case .knob(let from):
            guard let bar = knobFrame else { return }
            let room = Double(bounds.height * scale) - bar.height
            guard room > 0 else { return }
            let lines = engine.scrollbar
            let share = min(max(0, (place(of: event).y + CGFloat(shift) - from) / room), 1)
            scroll(toRow: Int((share * Double(lines.total - lines.length)).rounded()))
        case .selecting:
            dragPlace = place(of: event)
            dragsBlock = event.modifierFlags.contains(.option)
            engine.dragSelection(to: dragPlace, isBlock: dragsBlock)
            updateAutoscroll()
            redraw()
        case nil: break
        }
    }

    public override func mouseUp(with event: NSEvent) {
        autoscroll?.invalidate()
        autoscroll = nil
        switch dragging {
        case .program: send(event, GHOSTTY_MOUSE_ACTION_RELEASE, .left, isHeld: false)
        case .selecting: engine.endSelecting(at: place(of: event))
        case .knob, nil: break
        }
        dragging = nil
        redraw()
    }

    /// Goes on while a drag is held past the top or the bottom.
    private func updateAutoscroll() {
        guard engine.isDraggedPastAnEdge else {
            autoscroll?.invalidate()
            autoscroll = nil
            return
        }
        guard autoscroll == nil else { return }
        let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.engine.scrollOn(at: self.dragPlace, isBlock: self.dragsBlock)
                self.updateAutoscroll()
                self.scrolled()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoscroll = timer
    }

    public override func rightMouseDown(with event: NSEvent) {
        if isForProgram(event) { send(event, GHOSTTY_MOUSE_ACTION_PRESS, .right, isHeld: true) } else { super.rightMouseDown(with: event) }
    }

    public override func rightMouseUp(with event: NSEvent) {
        if isForProgram(event) { send(event, GHOSTTY_MOUSE_ACTION_RELEASE, .right, isHeld: false) } else { super.rightMouseUp(with: event) }
    }

    public override func otherMouseDown(with event: NSEvent) {
        if isForProgram(event) { send(event, GHOSTTY_MOUSE_ACTION_PRESS, .middle, isHeld: true) }
    }

    public override func otherMouseUp(with event: NSEvent) {
        if isForProgram(event) { send(event, GHOSTTY_MOUSE_ACTION_RELEASE, .middle, isHeld: false) }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .cursorUpdate], owner: self))
    }

    public override func mouseMoved(with event: NSEvent) {
        updatePointer(event)
        // Only a program that follows every move (mode 1003).
        if engine.isOn(1003), isForProgram(event) { send(event, GHOSTTY_MOUSE_ACTION_MOTION, nil, isHeld: false) }
    }

    public override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        updatePointer(event)
    }

    public override func cursorUpdate(with event: NSEvent) { updatePointer(event) }

    /// A hand over what ⌘-click opens.
    private func updatePointer(_ event: NSEvent) {
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(point) else { return }
        let place = CGPoint(x: point.x * scale, y: point.y * scale - CGFloat(shift))
        if event.modifierFlags.contains(.command), engine.link(at: place) != nil {
            NSCursor.pointingHand.set()
        } else if engine.tracksMouse {
            NSCursor.arrow.set()
        } else {
            NSCursor.iBeam.set()
        }
    }

    // MARK: Copy, paste, find

    @objc public func copy(_ sender: Any?) {
        guard let text = engine.selectedText, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc public func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        sendTyped(Data(SentText.text(text, bracketedPaste: engine.pastesInBrackets).utf8))
    }

    @objc public override func selectAll(_ sender: Any?) {
        engine.selectAll()
        redraw()
    }

    public final var selectedText: String? { engine.selectedText }
    public final var pastesInBrackets: Bool { engine.pastesInBrackets }

    public func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): engine.hasSelection
        case #selector(paste(_:)): NSPasteboard.general.availableType(from: [.string, .fileURL, .png, .tiff]) != nil
        default: true
        }
    }

    private var findBar: TerminalFindBar?

    @objc public func performFindPanelAction(_ sender: Any?) { performTextFinderAction(sender) }

    public override func performTextFinderAction(_ sender: Any?) {
        switch NSTextFinder.Action(rawValue: (sender as? NSValidatedUserInterfaceItem)?.tag ?? 1) {
        case .nextMatch: findNext(older: true)
        case .previousMatch: findNext(older: false)
        case .hideFindInterface: endFinding()
        default: showFindBar()
        }
    }

    private func showFindBar() {
        let bar = findBar ?? TerminalFindBar()
        if findBar == nil {
            bar.onFind = { [weak self] text in
                guard let self else { return }
                self.show(self.engine.find(text))
            }
            bar.onNext = { [weak self] older in self?.findNext(older: older) }
            bar.onClose = { [weak self] in self?.endFinding() }
            bar.setFrameOrigin(NSPoint(x: bounds.width - bar.frame.width - 12, y: 8))
            bar.autoresizingMask = [.minXMargin, .maxYMargin]
            addSubview(bar)
            findBar = bar
        }
        bar.takeKeyboard()
    }

    private func findNext(older: Bool) {
        guard findBar != nil else { return showFindBar() }
        show(engine.findNext(older: older))
    }

    private func show(_ found: (total: Int, index: Int?)) {
        shift = 0
        findBar?.show(total: found.total, index: found.index)
        redraw()
    }

    private func endFinding() {
        engine.endFinding()
        guard let findBar else { return }
        findBar.removeFromSuperview()
        self.findBar = nil
        window?.makeFirstResponder(self)
        redraw()
    }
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

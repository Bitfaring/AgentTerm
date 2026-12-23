import AgentTermKit
import AppKit

/// The terminal that is on screen: draws what the core has in view, and gives it what is typed,
/// clicked and turned.
final class TerminalView: NSView {
    private static let padding = NSEdgeInsets(top: 8, left: 10, bottom: 4, right: 14)
    /// A cursor nobody types at stops blinking, and the window then does nothing at all.
    private static let blinksFor: TimeInterval = 10
    private static let blinkEvery: TimeInterval = 0.53
    private static let scrollEvery: TimeInterval = 0.04

    private let model: WindowModel
    private var grid: Grid
    private var screen: Screen?
    /// The session `screen` was read from, and the one that is to be.
    private var screenOf: SessionID?
    private var session: SessionID?
    private var over = Over()
    private var typedAt = Date.distantPast
    private var blink: Timer?
    private var selecting: Timer?
    private var wheel: CGFloat = 0
    /// What a click opens, while Command is held.
    private var link: String?
    /// The key that is being handled, while an input method has it.
    private var handled: NSEvent?
    /// Where on the thumb the scroll bar is held.
    private var heldThumb: CGFloat?
    private var fontOf: (String, Double, CGFloat)

    init(model: WindowModel) {
        self.model = model
        fontOf = (model.settings.font, model.settings.fontSize, 2)
        grid = Grid(family: fontOf.0, size: fontOf.1, scale: fontOf.2)
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.isOpaque = true
        registerForDraggedTypes([.fileURL, .string])
        setAccessibilityRole(.textArea)
        setAccessibilityLabel(Words.terminal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("it is made in code") }

    /// Of a character, in points.
    var cell: CGSize { grid.cell }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // What is shown

    /// Reads what is in view, when something changed.
    func read() {
        guard let core = model.core, let session, session == model.state.open else { return }
        if session == screenOf, let screen {
            if core.draw(screen) { changed() }
            return
        }
        // The old one stays until the new one is there, all at once.
        if let fresh = Screen(), core.draw(fresh) {
            (screen, screenOf) = (fresh, session)
            changed()
        }
    }

    func sessionChanged(to open: SessionID?) {
        session = open
        if open == nil, model.state.opening == nil {
            (screen, screenOf) = (nil, nil)
            model.gridSize = nil
        }
        over.composing = ""
        needsDisplay = true
    }

    private func changed() {
        needsDisplay = true
        guard let info = screen?.info, info.cols > 0 else { return }
        let size = (Int(info.cols), info.count / Int(info.cols))
        if model.gridSize.map({ $0 != size }) ?? true { model.gridSize = size }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(Theme.cgColor(Theme.terminal))
        context.fill(bounds)
        guard let screen else { return }
        grid.draw(screen, in: context, at: origin, over: over)
        if let (_, thumb) = scrollBar {
            let bar = CGRect(x: thumb.maxX - 8, y: thumb.minY + 2, width: 5, height: thumb.height - 4)
            context.setFillColor(CGColor(gray: 1, alpha: heldThumb == nil ? 0.18 : 0.35))
            context.addPath(CGPath(roundedRect: bar, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
            context.fillPath()
        }
    }

    private var room: CGRect {
        let inset = Self.padding
        return CGRect(
            x: inset.left, y: inset.top, width: max(bounds.width - inset.left - inset.right, 1),
            height: max(bounds.height - inset.top - inset.bottom, 1))
    }

    /// Where the first cell is. A session that has another window's size may not fit in this one:
    /// then it is moved up as far as the cursor needs.
    private var origin: CGPoint {
        guard let info = screen?.info, info.has_cursor else { return room.origin }
        let needed = CGFloat(info.cursor_y + 1) * grid.cell.height
        let rows = max((needed - room.height) / grid.cell.height, 0).rounded(.up)
        return CGPoint(x: room.minX, y: room.minY - rows * grid.cell.height)
    }

    override func layout() {
        super.layout()
        fit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        fit()
    }

    /// Says how many cells there is room for, after a change of the window or of the font.
    func fit() {
        let settings = model.settings
        let font = (settings.font, settings.fontSize, window?.backingScaleFactor ?? 2)
        if font != fontOf {
            fontOf = font
            grid = Grid(family: font.0, size: font.1, scale: font.2)
        }
        layer?.contentsScale = font.2
        needsDisplay = true
        guard window != nil, bounds.width > 1, bounds.height > 1 else { return }
        model.core?.resize(cols: Int(room.width / grid.cell.width), rows: Int(room.height / grid.cell.height))
    }

    // The cursor

    override func becomeFirstResponder() -> Bool {
        over.hasFocus = window?.isKeyWindow ?? false
        touch()
        return true
    }

    override func resignFirstResponder() -> Bool {
        over.hasFocus = false
        unmarkText()
        needsDisplay = true
        return true
    }

    func windowKeyChanged() {
        over.hasFocus = window?.isKeyWindow == true && window?.firstResponder === self
        if !over.hasFocus { link = nil }
        touch()
    }

    /// Something is done here: the cursor is lit, and blinks for a while.
    func touch() {
        typedAt = Date()
        over.isLit = true
        needsDisplay = true
        guard blink == nil, model.settings.blinks, over.hasFocus else { return }
        blink = Timer.scheduledTimer(withTimeInterval: Self.blinkEvery, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        let isOver =
            !model.settings.blinks || !over.hasFocus || Date().timeIntervalSince(typedAt) > Self.blinksFor
        over.isLit = isOver || !over.isLit
        if isOver {
            blink?.invalidate()
            blink = nil
        }
        needsDisplay = true
    }

    // The keyboard

    override func keyDown(with event: NSEvent) {
        guard let core = model.core, model.isTerminalSeen else { return }
        let flags = event.modifierFlags
        if flags.contains(.command) { return super.keyDown(with: event) }
        touch()
        if hasMarkedText() { return compose(event) }
        let modifiers = Modifiers(flags)
        if let key = Key(event) {
            if modifiers == .shift, key == .pageUp || key == .pageDown {
                let page = max(Int(screen?.info.lines_in_view ?? 1) - 1, 1)
                return core.act("scroll", String(key == .pageUp ? -page : page))
            }
            return core.key(key, modifiers)
        }
        let isAlt = flags.contains(.option) && model.settings.optionIsAlt
        if flags.contains(.control) || isAlt, let text = event.characters(byApplyingModifiers: []), !text.isEmpty {
            return core.type(text, modifiers)
        }
        compose(event)
    }

    private func compose(_ event: NSEvent) {
        handled = event
        interpretKeyEvents([event])
        handled = nil
    }

    /// What an input method leaves to the terminal, as Return after it was used to take a word.
    override func doCommand(by selector: Selector) {
        guard let handled, let key = Key(handled) else { return }
        model.core?.key(key, Modifiers(handled.modifierFlags))
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let window else { return }
        follow(convert(window.mouseLocationOutsideOfEventStream, from: nil), event.modifierFlags)
    }

    // The clipboard

    @objc func copy(_ sender: Any?) {
        guard let text = model.core?.selectedText, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        guard model.isTerminalSeen, let text = NSPasteboard.general.string(forType: .string) else { return }
        touch()
        model.act("paste", text)
    }

    override func selectAll(_ sender: Any?) { model.act("selectAll") }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let board = sender.draggingPasteboard
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        guard let files, !files.isEmpty else {
            guard let text = board.string(forType: .string) else { return false }
            model.act("paste", text)
            return true
        }
        // They are of no use on another computer.
        guard model.state.current == Computer.here else { return false }
        if files.count == 1, files[0].pathExtension.lowercased() == "wasm" {
            model.act("lookAtPluginFile", files[0].path)
        } else {
            model.act("paste", files.map { Self.quoted($0.path) }.joined(separator: " "))
        }
        window?.makeFirstResponder(self)
        return true
    }

    /// As a shell takes it for one word.
    static func quoted(_ path: String) -> String {
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-+,:@%"))
        guard path.unicodeScalars.contains(where: { !plain.contains($0) }) else { return path }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // The mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        let options: NSTrackingArea.Options = [
            .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .inVisibleRect,
        ]
        addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { showPointer() }

    private func showPointer() { (link == nil ? NSCursor.iBeam : .pointingHand).set() }

    private func place(_ point: CGPoint) -> Place {
        Place(point: CGPoint(x: point.x - origin.x, y: point.y - origin.y), cell: grid.cell)
    }

    private func mouse(_ action: MouseAction, _ button: MouseButton, _ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        model.core?.mouse(action, button, place(point), Modifiers(event.modifierFlags), at: event.timestamp)
    }

    /// Finds the link under the pointer, while Command is held.
    private func follow(_ point: CGPoint, _ flags: NSEvent.ModifierFlags) {
        let isAsked = flags.contains(.command) && bounds.contains(point) && model.isTerminalSeen
        let found = isAsked ? model.core?.link(at: place(point)) : nil
        guard found != link else { return }
        link = found
        toolTip = found.map(Words.openLink)
        showPointer()
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        follow(point, event.modifierFlags)
        if model.isTerminalSeen { mouse(.move, .none, event) }
    }

    override func mouseExited(with event: NSEvent) {
        link = nil
        toolTip = nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard model.isTerminalSeen else { return }
        touch()
        let point = convert(event.locationInWindow, from: nil)
        follow(point, event.modifierFlags)
        if let link { return model.browse(link) }
        if let (track, thumb) = scrollBar, track.contains(point) {
            heldThumb = thumb.contains(point) ? point.y - thumb.minY : thumb.height / 2
            return scroll(to: point.y)
        }
        mouse(.press, .left, event)
        // Goes on through the lines while the pointer is held above or below.
        selecting = Timer.scheduledTimer(withTimeInterval: Self.scrollEvery, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.goOnSelecting() }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if heldThumb != nil { return scroll(to: convert(event.locationInWindow, from: nil).y) }
        if selecting != nil { mouse(.move, .none, event) }
    }

    override func mouseUp(with event: NSEvent) {
        if heldThumb != nil {
            heldThumb = nil
            needsDisplay = true
        }
        guard selecting != nil else { return }
        selecting?.invalidate()
        selecting = nil
        mouse(.release, .left, event)
    }

    private func goOnSelecting() {
        guard let window, let core = model.core, !(core.wantsMouse) else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard point.y < room.minY || point.y > room.maxY else { return }
        core.act("scroll", point.y < room.minY ? "-1" : "1")
        core.mouse(.move, .none, place(point), Modifiers(NSEvent.modifierFlags), at: ProcessInfo.processInfo.systemUptime)
    }

    private func isForProgram(_ event: NSEvent) -> Bool {
        model.isTerminalSeen && !event.modifierFlags.contains(.shift) && model.core?.wantsMouse == true
    }

    override func rightMouseDown(with event: NSEvent) {
        if isForProgram(event) { mouse(.press, .right, event) } else { super.rightMouseDown(with: event) }
    }
    override func rightMouseUp(with event: NSEvent) {
        if isForProgram(event) { mouse(.release, .right, event) } else { super.rightMouseUp(with: event) }
    }
    override func otherMouseDown(with event: NSEvent) { if isForProgram(event) { mouse(.press, .middle, event) } }
    override func otherMouseUp(with event: NSEvent) { if isForProgram(event) { mouse(.release, .middle, event) } }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard model.isTerminalSeen, !isForProgram(event) else { return nil }
        window?.makeFirstResponder(self)
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        return menu
    }

    override func scrollWheel(with event: NSEvent) {
        guard let core = model.core, model.isTerminalSeen else { return }
        if event.phase == .began { wheel = 0 }
        // A trackpad says points, a wheel lines.
        wheel -= event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / grid.cell.height : event.scrollingDeltaY * 3
        let whole = wheel.rounded(.towardZero)
        guard whole != 0 else { return }
        wheel -= whole
        let point = convert(event.locationInWindow, from: nil)
        core.wheel(Int(whole), place(point), Modifiers(event.modifierFlags))
    }

    /// The whole of it and the thumb, when there is something to scroll to.
    private var scrollBar: (track: CGRect, thumb: CGRect)? {
        guard let info = screen?.info, info.lines_in_view > 0, info.lines > info.lines_in_view else { return nil }
        let width = Self.padding.right
        let track = CGRect(x: bounds.maxX - width, y: 0, width: width, height: bounds.height)
        let height = max(track.height * CGFloat(info.lines_in_view) / CGFloat(info.lines), 28)
        let most = CGFloat(info.lines - info.lines_in_view)
        let y = (track.height - height) * CGFloat(info.lines_above) / most
        return (track, CGRect(x: track.minX, y: y, width: width, height: height))
    }

    private func scroll(to y: CGFloat) {
        guard let info = screen?.info, let (track, thumb) = scrollBar, let heldThumb else { return }
        let part = ((y - heldThumb) / max(track.height - thumb.height, 1)).clamped(to: 0...1)
        let wanted = part * CGFloat(info.lines - info.lines_in_view)
        let lines = Int(wanted.rounded()) - Int(info.lines_above)
        if lines != 0 { model.act("scroll", String(lines)) }
    }

    // For who does not see it

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityValue() -> Any? { text }

    /// What is in view.
    var text: String {
        guard let screen, screen.info.cols > 0, let cells = screen.info.cells else { return "" }
        let cols = Int(screen.info.cols)
        let rows = (0..<(screen.info.count / cols)).map { y in
            var row = ""
            var x = 0
            while x < cols {
                let cell = cells[y * cols + x]
                let one = cell.codepoint == 0 ? " " : Unicode.Scalar(cell.codepoint).map { String(Character($0)) }
                row += screen.cluster(y * cols + x) ?? one ?? " "
                x += cell.flags & 1 << 16 != 0 ? 2 : 1
            }
            return row.replacingOccurrences(of: " +$", with: "", options: .regularExpression)
        }
        return rows.joined(separator: "\n")
    }
}

/// What an input method composes, as Telex does for Vietnamese.
extension TerminalView: @preconcurrency NSTextInputClient {
    private func plain(_ string: Any) -> String { (string as? NSAttributedString)?.string ?? string as? String ?? "" }

    func insertText(_ string: Any, replacementRange: NSRange) {
        over.composing = ""
        needsDisplay = true
        let text = plain(string)
        if model.isTerminalSeen, !text.isEmpty { model.core?.type(text) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        over.composing = plain(string)
        needsDisplay = true
    }

    func unmarkText() {
        // What is composed is taken as it is, as other apps do when they lose the keys.
        let text = over.composing
        over.composing = ""
        needsDisplay = true
        if !text.isEmpty { model.core?.type(text) }
        inputContext?.discardMarkedText()
    }

    func selectedRange() -> NSRange { NSRange(location: over.composing.utf16.count, length: 0) }

    func markedRange() -> NSRange {
        hasMarkedText() ? NSRange(location: 0, length: over.composing.utf16.count) : NSRange(location: NSNotFound, length: 0)
    }

    func hasMarkedText() -> Bool { !over.composing.isEmpty }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// Where the list of candidates goes: at the cursor.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window, let info = screen?.info else { return .zero }
        let cell = grid.cell
        let at = CGPoint(
            x: origin.x + CGFloat(info.cursor_x) * cell.width, y: origin.y + CGFloat(info.cursor_y) * cell.height)
        return window.convertToScreen(convert(CGRect(origin: at, size: cell), to: nil))
    }
}

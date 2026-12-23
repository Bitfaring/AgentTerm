import AgentTermKit
import SwiftUI
import UIKit

struct Terminal: UIViewRepresentable {
    let model: PhoneModel
    /// So that a change of the font is heard of.
    let preferences: Preferences

    func makeUIView(context: Context) -> PhoneTerminalView { PhoneTerminalView(model: model) }
    func updateUIView(_ view: PhoneTerminalView, context: Context) { view.fit() }
}

/// Draws the session on screen, and types into it.
final class PhoneTerminalView: UIView {
    private static let padding = UIEdgeInsets(top: 4, left: 6, bottom: 2, right: 6)
    /// Less is only on the way to another size.
    private static let smallest = (cols: 10, rows: 2)
    /// A cursor nobody types at stops blinking, and the app then draws nothing at all.
    private static let blinksFor: TimeInterval = 10
    private static let blinkEvery: TimeInterval = 0.53
    /// How much of its speed a flight keeps each second, and where it ends, in points a second.
    private static let friction = 0.13
    private static let slowest = 30.0

    private let model: PhoneModel
    private var grid: GridPainter
    private var fontOf: (Double, CGFloat)
    private var screen: Screen?
    /// The session `screen` was read from.
    private var screenOf: SessionID?
    private var over = Over()
    private var typedAt = Date.distantPast
    private var blink: Timer?

    private var scrolled: CGFloat = 0
    private var touched = CGPoint.zero
    private var flight: CADisplayLink?
    private var speed = 0.0

    private var selectedFrom = CGPoint.zero
    private var link: String?
    private var isOffering = false
    private lazy var menu = UIEditMenuInteraction(delegate: self)

    /// What was typed since the last key that is no character. A keyboard that changes what it typed,
    /// as Telex does for "ê" after "e", is told of it, and what it changes is rubbed out first.
    private var line = Line()
    /// What the keyboard chose of it, to put something else there: so does the one for Telex.
    private var chosen: NSRange?
    weak var inputDelegate: (any UITextInputDelegate)?
    lazy var tokenizer: any UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
    var markedTextStyle: [NSAttributedString.Key: Any]?

    // Of a terminal's keyboard
    var autocorrectionType = UITextAutocorrectionType.no
    var autocapitalizationType = UITextAutocapitalizationType.none
    var spellCheckingType = UITextSpellCheckingType.no
    var smartQuotesType = UITextSmartQuotesType.no
    var smartDashesType = UITextSmartDashesType.no
    var smartInsertDeleteType = UITextSmartInsertDeleteType.no
    var inlinePredictionType = UITextInlinePredictionType.no
    var keyboardAppearance = UIKeyboardAppearance.dark
    var keyboardType = UIKeyboardType.default

    init(model: PhoneModel) {
        self.model = model
        fontOf = (model.preferences.fontSize, 3)
        grid = GridPainter(family: "", size: fontOf.0, scale: fontOf.1)
        super.init(frame: .zero)
        model.terminal = self
        backgroundColor = UIColor(cgColor: Theme.cgColor(Theme.terminal))
        isOpaque = true
        contentMode = .redraw
        clipsToBounds = true
        addInteraction(menu)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.allowedScrollTypesMask = .all
        addGestureRecognizer(pan)
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
        addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(pressed)))
        isAccessibilityElement = true
        accessibilityLabel = Words.terminal
        accessibilityIdentifier = "session"
        accessibilityTraits = .allowsDirectInteraction
        sessionChanged()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("it is made in code") }

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window == nil else { return fit() }
        flight?.invalidate()
        blink?.invalidate()
        (flight, blink) = (nil, nil)
    }

    // What is shown

    /// Reads what is in view, when something changed.
    func read() {
        guard let core = model.core, let open = model.state.open else { return }
        if open == screenOf, let screen {
            guard core.draw(screen) else { return }
        } else {
            // The old one stays until the new one is there, all at once.
            guard let fresh = Screen(), core.draw(fresh) else { return }
            (screen, screenOf) = (fresh, open)
        }
        // Typing, and what else the core ends it for.
        if isOffering, link == nil, core.selectedText == nil { menu.dismissMenu() }
        setNeedsDisplay()
    }

    func sessionChanged() {
        if model.state.shown == nil { (screen, screenOf) = (nil, nil) }
        if model.state.open != screenOf { startLine() }
        read()
        setNeedsDisplay()
    }

    private var room: CGRect { bounds.inset(by: Self.padding) }

    /// How much smaller all of it is drawn: another device's size may not fit, and is shown whole.
    private var shrunk: CGFloat {
        guard let info = screen?.info, info.cols > 0 else { return 1 }
        let (cols, rows) = (CGFloat(info.cols), CGFloat(info.count / Int(info.cols)))
        let across = room.width / (cols * grid.cell.width)
        return max(min(1, across, room.height / (rows * grid.cell.height)), 0.05)
    }

    private var cell: CGSize {
        CGSize(width: grid.cell.width * shrunk, height: grid.cell.height * shrunk)
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.setFillColor(Theme.cgColor(Theme.terminal))
        context.fill(bounds)
        guard let screen else { return }
        context.translateBy(x: room.minX, y: room.minY)
        context.scaleBy(x: shrunk, y: shrunk)
        grid.draw(screen, in: context, at: .zero, over: over)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fit()
    }

    /// Says how many cells there is room for.
    func fit() {
        let font = (model.preferences.fontSize, traitCollection.displayScale)
        if font != fontOf, font.1 > 0 {
            fontOf = font
            grid = GridPainter(family: "", size: font.0, scale: font.1)
        }
        setNeedsDisplay()
        let cols = Int(room.width / grid.cell.width)
        let rows = Int(room.height / grid.cell.height)
        guard window != nil, cols >= Self.smallest.cols, rows >= Self.smallest.rows else { return }
        model.core?.resize(cols: cols, rows: rows)
    }

    // The cursor

    override func becomeFirstResponder() -> Bool {
        let isIt = super.becomeFirstResponder()
        over.hasFocus = isIt
        light()
        return isIt
    }

    override func resignFirstResponder() -> Bool {
        let isGone = super.resignFirstResponder()
        over.hasFocus = !isGone
        startLine()
        setNeedsDisplay()
        return isGone
    }

    /// The cursor is seen while something is done here, and blinks after.
    private func light() {
        typedAt = Date()
        over.isLit = true
        setNeedsDisplay()
        guard blink == nil, model.preferences.blinks, over.hasFocus else { return }
        blink = Timer.scheduledTimer(withTimeInterval: Self.blinkEvery, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        let isOver =
            !model.preferences.blinks || !over.hasFocus || Date().timeIntervalSince(typedAt) > Self.blinksFor
        over.isLit = isOver || !over.isLit
        if isOver {
            blink?.invalidate()
            blink = nil
        }
        setNeedsDisplay()
    }

    // Touch

    private func place(_ point: CGPoint) -> Place {
        Place(point: CGPoint(x: point.x - room.minX, y: point.y - room.minY), cell: cell)
    }

    @objc private func tapped() {
        flight?.invalidate()
        flight = nil
        if isOffering { return menu.dismissMenu() }
        if !isFirstResponder { _ = becomeFirstResponder() }
    }

    private func scroll(by distance: CGFloat) {
        scrolled += distance / cell.height
        let lines = scrolled.rounded(.towardZero)
        guard lines != 0 else { return }
        scrolled -= lines
        model.core?.wheel(Int(lines), place(touched), [])
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            flight?.invalidate()
            flight = nil
            scrolled = 0
            touched = pan.location(in: self)
        case .changed:
            scroll(by: -pan.translation(in: self).y)
            pan.setTranslation(.zero, in: self)
        case .ended:
            speed = -pan.velocity(in: self).y
            flight = CADisplayLink(target: self, selector: #selector(fly))
            flight?.add(to: .main, forMode: .common)
        default: break
        }
    }

    @objc private func fly(_ link: CADisplayLink) {
        let time = link.targetTimestamp - link.timestamp
        scroll(by: speed * time)
        speed *= pow(Self.friction, time)
        guard abs(speed) < Self.slowest else { return }
        link.invalidate()
        flight = nil
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        guard pinch.state == .changed else { return }
        // By halves: each step gives the program another size.
        let size = (model.preferences.fontSize * pinch.scale * 2).rounded() / 2
        guard size != model.preferences.fontSize else { return }
        model.preferences.fontSize = size
        pinch.scale = 1
        fit()
    }

    // Selecting

    /// As a double click: the word that is there, and more by words as the finger moves. With Shift,
    /// so that it is never the program's.
    @objc private func pressed(_ press: UILongPressGestureRecognizer) {
        let point = press.location(in: self)
        touched = point
        func select(_ action: MouseAction) {
            let button: MouseButton = action == .move ? .none : .left
            model.core?.mouse(action, button, place(point), .shift, at: ProcessInfo.processInfo.systemUptime)
        }
        switch press.state {
        case .began:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            selectedFrom = point
            select(.press)
            select(.release)
            select(.press)
        case .changed: select(.move)
        case .ended, .cancelled:
            select(.release)
            offer()
        default: break
        }
    }

    private func offer() {
        link = model.core?.link(at: place(touched))
        guard link != nil || model.core?.selectedText != nil else { return }
        isOffering = true
        menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: touched))
    }

    // The clipboard, for a keyboard with a Command key too

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(copy(_:)): model.core?.selectedText != nil
        case #selector(paste(_:)): UIPasteboard.general.hasStrings
        case #selector(selectAll(_:)): true
        default: false
        }
    }

    override func copy(_ sender: Any?) {
        if let text = model.core?.selectedText, !text.isEmpty { UIPasteboard.general.string = text }
    }

    override func paste(_ sender: Any?) {
        if let text = UIPasteboard.general.string { paste(text: text) }
    }

    func paste(text: String) {
        startLine()
        model.act("paste", text)
    }

    override func selectAll(_ sender: Any?) {
        model.act("selectAll")
        DispatchQueue.main.async { self.offer() }
    }

    // Typing

    /// Of the row of keys, and of a keyboard.
    func press(_ key: Key, _ modifiers: Modifiers = []) {
        light()
        startLine()
        model.core?.key(key, modifiers.union(takeHeld()))
    }

    func type(_ text: String, _ modifiers: Modifiers) {
        light()
        startLine()
        model.core?.type(text, modifiers)
    }

    func takeHeld() -> Modifiers {
        defer { if !model.held.isEmpty { model.held = [] } }
        return model.held
    }

    private func startLine() {
        guard !line.text.isEmpty || line.marked != nil else { return }
        inputDelegate?.textWillChange(self)
        (line, chosen) = (Line(), nil)
        inputDelegate?.textDidChange(self)
    }

    /// Makes what was typed into this.
    private func change(to text: String) {
        light()
        chosen = nil
        let (rubbedOut, added) = line.change(to: text)
        for _ in 0..<rubbedOut { model.core?.key(.backspace) }
        if !added.isEmpty { model.core?.type(added) }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var others = presses
        for press in presses {
            guard let key = press.key, !key.modifierFlags.contains(.command) else { continue }
            let modifiers = Modifiers(key.modifierFlags)
            if let special = Key(key.keyCode) {
                self.press(special, modifiers)
            } else if !modifiers.isDisjoint(with: [.control, .alt]), !key.charactersIgnoringModifiers.isEmpty {
                type(key.charactersIgnoringModifiers, modifiers)
            } else {
                continue
            }
            others.remove(press)
        }
        if !others.isEmpty { super.pressesBegan(others, with: event) }
    }

    // For who does not see it

    override var accessibilityValue: String? {
        get { screen?.text }
        set {}
    }
}

extension PhoneTerminalView: @preconcurrency UIEditMenuInteractionDelegate {
    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        var actions: [UIAction] = []
        if let link {
            actions.append(UIAction(title: Words.openLink) { [weak self] _ in self?.model.browse(link) })
            actions.append(UIAction(title: Words.copyTheLink) { _ in UIPasteboard.general.string = link })
        }
        actions.append(UIAction(title: Words.copy) { [weak self] _ in self?.copy(nil) })
        actions.append(UIAction(title: Words.selectAll) { [weak self] _ in self?.selectAll(nil) })
        return UIMenu(children: actions)
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration
    ) -> CGRect {
        let both = CGRect(origin: touched, size: .zero).union(CGRect(origin: selectedFrom, size: .zero))
        return both.insetBy(dx: 0, dy: -cell.height).intersection(bounds)
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
        animator: any UIEditMenuInteractionAnimating
    ) {
        (isOffering, link) = (false, nil)
        // After what was chosen in it is done.
        animator.addCompletion { [weak self] in
            guard let self, !isOffering else { return }
            model.act("clearSelection")
        }
    }
}

extension Modifiers {
    init(_ flags: UIKeyModifierFlags) {
        self = []
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.alternate) { insert(.alt) }
    }
}

extension Key {
    /// The keys that are no character.
    init?(_ code: UIKeyboardHIDUsage) {
        switch code {
        case .keyboardEscape: self = .escape
        case .keyboardTab: self = .tab
        case .keyboardReturnOrEnter, .keypadEnter: self = .enter
        case .keyboardDeleteOrBackspace: self = .backspace
        case .keyboardDeleteForward: self = .delete
        case .keyboardUpArrow: self = .up
        case .keyboardDownArrow: self = .down
        case .keyboardLeftArrow: self = .left
        case .keyboardRightArrow: self = .right
        case .keyboardHome: self = .home
        case .keyboardEnd: self = .end
        case .keyboardPageUp: self = .pageUp
        case .keyboardPageDown: self = .pageDown
        case .keyboardInsert: self = .insert
        default:
            let first = UIKeyboardHIDUsage.keyboardF1.rawValue
            guard (first...UIKeyboardHIDUsage.keyboardF12.rawValue).contains(code.rawValue) else { return nil }
            self.init(rawValue: Key.f1.rawValue + Int32(code.rawValue - first))
        }
    }
}

// What a keyboard asks of a field of text

/// A place in the line that is typed, in UTF-16 as UIKit counts.
final class LinePosition: UITextPosition {
    let offset: Int
    init(_ offset: Int) { self.offset = offset }
}

final class LineRange: UITextRange {
    let range: NSRange
    init(_ range: NSRange) { self.range = range }
    override var start: UITextPosition { LinePosition(range.location) }
    override var end: UITextPosition { LinePosition(NSMaxRange(range)) }
    override var isEmpty: Bool { range.length == 0 }
}

/// The field is the line that is typed, with the caret at its end: the shell's own is not known.
extension PhoneTerminalView: UITextInput {
    private var end: Int { line.text.utf16.count }

    private func put(_ text: String, in range: NSRange) {
        line.marked = nil
        change(to: (line.text as NSString).replacingCharacters(in: range, with: text))
    }

    private func range(_ given: UITextRange) -> NSRange {
        guard let range = (given as? LineRange)?.range else { return NSRange(location: end, length: 0) }
        return NSIntersectionRange(range, NSRange(location: 0, length: end))
    }
    private func offset(_ given: UITextPosition) -> Int { min((given as? LinePosition)?.offset ?? end, end) }

    var hasText: Bool { true }

    func insertText(_ text: String) {
        if text == "\n" { return press(.enter) }
        if text == "\t" { return press(.tab) }
        let held = takeHeld()
        guard held.isEmpty else { return type(text, held) }
        put(text, in: chosen ?? NSRange(location: end, length: 0))
        // Return in what is dictated, or put in by a shortcut.
        if text.contains("\n") { startLine() }
    }

    func deleteBackward() {
        // Before what was typed here there is more, that only the shell knows.
        guard !line.text.isEmpty else { return press(.backspace) }
        if let chosen { return put("", in: chosen) }
        line.marked = nil
        change(to: String(line.text.dropLast()))
    }

    func replace(_ range: UITextRange, withText text: String) {
        put(text, in: self.range(range))
    }

    func setMarkedText(_ text: String?, selectedRange: NSRange) {
        let place = line.marked ?? chosen ?? NSRange(location: end, length: 0)
        let text = text ?? ""
        change(to: (line.text as NSString).replacingCharacters(in: place, with: text))
        line.marked = text.isEmpty ? nil : NSRange(location: place.location, length: text.utf16.count)
    }

    func unmarkText() { line.marked = nil }

    func text(in range: UITextRange) -> String? { (line.text as NSString).substring(with: self.range(range)) }

    var selectedTextRange: UITextRange? {
        get { LineRange(chosen ?? NSRange(location: end, length: 0)) }
        // The caret alone does not move: it is the shell's.
        set { chosen = newValue.map(range).flatMap { $0.length == 0 ? nil : $0 } }
    }
    var markedTextRange: UITextRange? { line.marked.map(LineRange.init) }
    var beginningOfDocument: UITextPosition { LinePosition(0) }
    var endOfDocument: UITextPosition { LinePosition(end) }

    func textRange(from: UITextPosition, to: UITextPosition) -> UITextRange? {
        let (one, other) = (offset(from), offset(to))
        return LineRange(NSRange(location: min(one, other), length: abs(one - other)))
    }
    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        let there = self.offset(position) + offset
        return (0...end).contains(there) ? LinePosition(there) : nil
    }
    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        self.position(from: position, offset: direction == .left || direction == .up ? -offset : offset)
    }
    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        let (one, two) = (offset(position), offset(other))
        return one < two ? .orderedAscending : one > two ? .orderedDescending : .orderedSame
    }
    func offset(from: UITextPosition, to: UITextPosition) -> Int { offset(to) - offset(from) }
    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        direction == .left || direction == .up ? range.start : range.end
    }
    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? { nil }
    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection {
        .leftToRight
    }
    func setBaseWritingDirection(_ direction: NSWritingDirection, for range: UITextRange) {}

    func firstRect(for range: UITextRange) -> CGRect { caret }
    func caretRect(for position: UITextPosition) -> CGRect { caret }
    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }
    func closestPosition(to point: CGPoint) -> UITextPosition? { endOfDocument }
    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { range.end }
    func characterRange(at point: CGPoint) -> UITextRange? { nil }

    /// The terminal's own cursor.
    private var caret: CGRect {
        guard let info = screen?.info else { return .zero }
        let at = CGPoint(
            x: room.minX + CGFloat(info.cursor_x) * cell.width, y: room.minY + CGFloat(info.cursor_y) * cell.height)
        return CGRect(origin: at, size: cell)
    }
}

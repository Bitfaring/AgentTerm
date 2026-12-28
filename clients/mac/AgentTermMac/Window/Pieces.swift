import AgentTermTerminal
import AppKit
import SwiftUI

extension NSColor {
    /// The colours of `Theme`, for what is drawn with AppKit.
    static let canvas = TerminalStyle.background
    static let panel = NSColor(Theme.panel)
    static let activityBar = NSColor(Theme.activityBar)
    static let raised = NSColor(white: 1, alpha: 0.06)
    static let hairline = NSColor(white: 1, alpha: 0.08)
}

/// The system's symbols, drawn in one colour, with the lighter parts some of
/// them have. Each is made once: the same
/// few are shown many times over.
@MainActor
enum Symbols {
    private static var made: [String: NSImage] = [:]

    static func image(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular, _ color: NSColor) -> NSImage? {
        let key = "\(name) \(size) \(weight.rawValue) \(color)"
        if let known = made[key] { return known }
        let look = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        guard let shape = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(look) else { return nil }
        // As wide as SwiftUI takes it to be: without the rounding up its
        // own size has.
        let image = NSImage(size: NSSize(width: shape.alignmentRect.width, height: shape.size.height), flipped: false) { room in
            shape.draw(in: NSRect(origin: .zero, size: shape.size))
            color.set()
            NSRect(origin: .zero, size: shape.size).fill(using: .sourceIn)
            return true
        }
        made[key] = image
        return image
    }
}

extension NSImage {
    /// Drawn upright in a view whose top is its zero, centred on a height.
    @MainActor
    func draw(atX x: CGFloat, middle: CGFloat, alpha: CGFloat = 1) {
        let step = CGFloat.pixel
        let room = NSRect(x: x.rounded(toMultipleOf: step), y: (middle - size.height / 2).rounded(toMultipleOf: step), width: size.width, height: size.height)
        draw(in: room, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
    }
}

extension CGFloat {
    func rounded(toMultipleOf step: CGFloat) -> CGFloat { (self / step).rounded() * step }

    /// A pixel of what is drawn into now, in points: half a point, or a
    /// whole one on a display that is not Retina, where a symbol begun
    /// halfway would be blurred.
    @MainActor
    static var pixel: CGFloat {
        guard let scale = NSGraphicsContext.current?.cgContext.userSpaceToDeviceSpaceTransform.a, abs(scale) > 0 else { return 0.5 }
        return 1 / abs(scale)
    }
}

/// Words on one line, cut where they do not fit.
@MainActor
struct Words {
    let text: NSAttributedString
    let size: NSSize

    init(_ words: String, _ font: NSFont, _ color: NSColor, cut: NSLineBreakMode = .byTruncatingTail) {
        let line = NSMutableParagraphStyle()
        line.lineBreakMode = cut
        text = NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: line])
        let exact = text.size()
        size = NSSize(width: (exact.width * 2).rounded(.up) / 2, height: exact.height.rounded(.up))
    }

    func draw(atX x: CGFloat, middle: CGFloat, width: CGFloat? = nil) {
        text.draw(
            with: NSRect(
                x: x.rounded(toMultipleOf: .pixel), y: (middle - size.height / 2).rounded(toMultipleOf: .pixel), width: width ?? size.width, height: size.height),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// Something to press that draws itself: for the pointer, for the keyboard
/// of VoiceOver, and for the tests, which press as VoiceOver does.
@MainActor
class PressView: NSView {
    var press: (() -> Void)?
    /// What its menu holds, asked each time it is opened.
    var contextMenu: (() -> [MenuEntry])?
    var isOn = true { didSet { if isOn != oldValue { showWhetherItCanBePressed() } } }
    /// A button, not a row or a tab: dimmed while it is held, as macOS's
    /// plain ones are, and reached with Tab where the user has the keyboard
    /// go through all controls.
    var isButton = false
    private var isHeld = false { didSet { if isHeld != oldValue { showWhetherItCanBePressed() } } }
    private(set) var isHovered = false { didSet { if isHovered != oldValue { hoverChanged() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    /// Its colours are its own, not mixed with what is behind it.
    override var allowsVibrancy: Bool { false }

    func hoverChanged() { needsDisplay = true }

    /// The names it goes by.
    func name(_ label: String, id: String, help: String? = nil) {
        if accessibilityLabel() != label { setAccessibilityLabel(label) }
        if accessibilityIdentifier() != id { setAccessibilityIdentifier(id) }
        if toolTip != help { toolTip = help }
        setAccessibilityHelp(help)
    }

    // MARK: The pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        // Moved from under the pointer, or to it, without the pointer moving.
        guard let window, isHovered else { return }
        isHovered = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = isOn }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    private func showWhetherItCanBePressed() { alphaValue = !isOn ? 0.5 : isHeld ? 0.75 : 1 }

    private func isOver(_ event: NSEvent) -> Bool { bounds.contains(convert(event.locationInWindow, from: nil)) }

    override func mouseDown(with event: NSEvent) { isHeld = isButton && isOn }
    override func mouseDragged(with event: NSEvent) { isHeld = isButton && isOn && isOver(event) }

    override func mouseUp(with event: NSEvent) {
        isHeld = false
        if isOn, isOver(event) { press?() }
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu.map { NSMenu($0()) } }

    // MARK: The keyboard

    private var takesKeys: Bool { isButton && isOn && press != nil && NSApp.isFullKeyboardAccessEnabled }

    /// Not by a click: the keyboard stays in the terminal then.
    override var acceptsFirstResponder: Bool { takesKeys && NSApp.currentEvent?.type != .leftMouseDown }
    override var canBecomeKeyView: Bool { takesKeys && !isHiddenOrHasHiddenAncestor }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }

    override func keyDown(with event: NSEvent) {
        if takesKeys, event.charactersIgnoringModifiers == " " { press?() } else { super.keyDown(with: event) }
    }

    // MARK: Words for the pointer

    /// What the parts of it say, each from its left edge to its right; the
    /// rest of it says `rest`. Side by side, as macOS shows the words of one
    /// part only.
    func help(_ rest: String, _ parts: [(from: CGFloat, to: CGFloat, words: String)]) {
        let parts = parts.sorted { $0.from < $1.from }
        var strips: [(from: CGFloat, to: CGFloat, words: String)] = []
        var x: CGFloat = 0
        for part in parts {
            if part.from > x { strips.append((x, part.from, rest)) }
            strips.append(part)
            x = part.to
        }
        if x < bounds.width { strips.append((x, bounds.width, rest)) }
        guard helpStrips.count != strips.count || !zip(helpStrips, strips).allSatisfy({ $0 == $1 }) || helpHeight != bounds.height else { return }
        helpStrips = strips
        // macOS does not keep them.
        helpWords = strips.map { $0.words as NSString }
        helpHeight = bounds.height
        removeAllToolTips()
        for (strip, words) in zip(strips, helpWords) {
            addToolTip(NSRect(x: strip.from, y: 0, width: strip.to - strip.from, height: bounds.height), owner: words, userData: nil)
        }
    }

    private var helpStrips: [(from: CGFloat, to: CGFloat, words: String)] = []
    private var helpWords: [NSString] = []
    private var helpHeight: CGFloat = 0

    // MARK: VoiceOver and the tests

    override func isAccessibilityEnabled() -> Bool { isOn }

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(accessibilityPerformShowMenu) { return contextMenu != nil }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isOn, let press else { return false }
        press()
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let contextMenu else { return false }
        let menu = NSMenu(contextMenu())
        DispatchQueue.main.async { [weak self] in _ = menu.popUp(positioning: nil, at: .zero, in: self) }
        return true
    }
}

/// A rounded button with a symbol and a word.
final class PillButton: PressView {
    struct Look: Equatable {
        var title = ""
        var symbol = ""
        var symbolColor = NSColor.labelColor
        var symbolWeight = NSFont.Weight.semibold
        /// Filled with this colour, its words white; without one it is
        /// raised from what is behind it, with a line around it.
        var fill: NSColor?
        /// A second symbol after the first, in place of the title: dimmed.
        var mark: String?
        var large = false
    }

    var look = Look() {
        didSet {
            guard look != oldValue else { return }
            measure()
        }
    }

    /// Not a colour of macOS's: the header would dim that once more.
    private static let markColor = NSColor(white: 1, alpha: 0.64)

    private var symbol: NSImage?
    private var mark: NSImage?
    private var title: Words?

    private var gap: CGFloat { look.large ? 8 : 6 }
    private var sides: CGFloat { look.fill != nil ? 11 : look.large ? 14 : 10 }

    private func measure() {
        symbol = Symbols.image(look.symbol, look.large ? 13 : 11, look.symbolWeight, look.fill == nil ? look.symbolColor : .white)
        mark = look.mark.flatMap { Symbols.image($0, look.large ? 12 : 10.5, .semibold, Self.markColor) }
        let weight: NSFont.Weight = look.fill == nil ? .medium : .semibold
        title = look.mark == nil ? Words(look.title, .systemFont(ofSize: look.large ? 13 : 12, weight: weight), look.fill == nil ? .labelColor : .white) : nil
        setFrameSize(fittingSize)
        needsDisplay = true
    }

    override var fittingSize: NSSize {
        let content = (symbol?.size.width ?? 0) + gap + (title?.size.width ?? mark?.size.width ?? 0)
        let height = max(symbol?.size.height ?? 0, title?.size.height ?? mark?.size.height ?? 0)
        return NSSize(width: content + 2 * sides, height: (height + (look.large ? 18 : 10)).rounded(.up))
    }

    override var intrinsicContentSize: NSSize { fittingSize }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isButton = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat = look.large ? 9 : 7
        let shape = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        if let fill = look.fill {
            fill.withAlphaComponent(isHovered ? 1 : 0.88).setFill()
        } else {
            (isHovered ? NSColor(white: 1, alpha: 0.12) : .raised).setFill()
        }
        shape.fill()
        if look.fill == nil {
            NSColor.hairline.setStroke()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5).stroke()
        }
        let dimmed: CGFloat = look.mark == nil ? 1 : 0.6
        symbol?.draw(atX: sides, middle: bounds.midY, alpha: dimmed)
        let x = sides + (symbol?.size.width ?? 0) + gap
        title?.draw(atX: x, middle: bounds.midY)
        mark?.draw(atX: x, middle: bounds.midY, alpha: dimmed)
    }
}

/// The × that closes a tab, a folder or a session (#169): a control of its
/// own size, 18 points square, not its 9-point glyph's, with a background
/// while the pointer is over it, so that a click beside the glyph closes
/// rather than selects.
final class CloseMark: PressView {
    static let side: CGFloat = 18

    init(help: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        name("Close", id: "xmark", help: help)
        isButton = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered {
            NSColor(white: 1, alpha: 0.14).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }
        guard let cross = Symbols.image("xmark", 9, .bold, isHovered ? .labelColor : .secondaryLabelColor) else { return }
        cross.draw(atX: (bounds.width - cross.size.width) / 2, middle: bounds.midY)
    }
}

/// A plain ground of one colour, whose top is its zero.
class Ground: NSView {
    var color: NSColor? { didSet { layer?.backgroundColor = color?.cgColor } }

    init(_ color: NSColor? = nil) {
        super.init(frame: .zero)
        wantsLayer = true
        self.color = color
        layer?.backgroundColor = color?.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
}

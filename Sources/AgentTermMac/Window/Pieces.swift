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

/// The system's symbols, drawn in one colour. Each is made once: the same
/// few are shown many times over.
@MainActor
enum Symbols {
    private static var made: [String: NSImage] = [:]

    static func image(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular, _ color: NSColor) -> NSImage? {
        let key = "\(name) \(size) \(weight.rawValue) \(color)"
        if let known = made[key] { return known }
        let look = NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.preferringMonochrome())
        guard let shape = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(look) else { return nil }
        let image = NSImage(size: shape.size, flipped: false) { room in
            shape.draw(in: room)
            color.set()
            room.fill(using: .sourceAtop)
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
        let room = NSRect(x: x, y: (middle - size.height / 2).rounded(toMultipleOf: 0.5), width: size.width, height: size.height)
        draw(in: room, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
    }
}

extension CGFloat {
    func rounded(toMultipleOf step: CGFloat) -> CGFloat { (self / step).rounded() * step }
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
        size = NSSize(width: exact.width.rounded(.up), height: exact.height.rounded(.up))
    }

    func draw(atX x: CGFloat, middle: CGFloat, width: CGFloat? = nil) {
        text.draw(
            with: NSRect(x: x, y: (middle - size.height / 2).rounded(toMultipleOf: 0.5), width: width ?? size.width, height: size.height),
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
    var isOn = true { didSet { if isOn != oldValue { alphaValue = isOn ? 1 : 0.5 } } }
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

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if isOn, bounds.contains(convert(event.locationInWindow, from: nil)) { press?() }
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu.map { NSMenu($0()) } }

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

    private var symbol: NSImage?
    private var mark: NSImage?
    private var title: Words?

    private var gap: CGFloat { look.large ? 8 : 6 }
    private var sides: CGFloat { look.fill != nil ? 11 : look.large ? 14 : 10 }

    private func measure() {
        symbol = Symbols.image(look.symbol, look.large ? 13 : 11, look.symbolWeight, look.fill == nil ? look.symbolColor : .white)
        mark = look.mark.flatMap { Symbols.image($0, look.large ? 12 : 10.5, .semibold, .secondaryLabelColor) }
        let weight: NSFont.Weight = look.fill == nil ? .medium : .semibold
        title = look.mark == nil ? Words(look.title, .systemFont(ofSize: look.large ? 13 : 12, weight: weight), look.fill == nil ? .labelColor : .white) : nil
        setFrameSize(fittingSize)
        needsDisplay = true
    }

    override var fittingSize: NSSize {
        let content = (symbol?.size.width ?? 0) + gap + (title?.size.width ?? mark?.size.width ?? 0)
        let height = max(symbol?.size.height ?? 0, title?.size.height ?? mark?.size.height ?? 0)
        return NSSize(width: (content + 2 * sides).rounded(.up), height: (height + (look.large ? 18 : 10)).rounded(.up))
    }

    override var intrinsicContentSize: NSSize { fittingSize }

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

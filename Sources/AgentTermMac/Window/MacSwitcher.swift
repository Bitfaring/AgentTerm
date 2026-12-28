import AgentTermProtocol
import AppKit

/// Which Mac is on screen: this one, or one it is paired with. In the
/// window's header, since everything in the window belongs to that Mac.
final class MacSwitcher: NSPopUpButton {
    private let model: AppModel
    private var words = Words("", .systemFont(ofSize: 12), .white)
    private var symbol: NSImage?
    private var isHovered = false { didSet { needsDisplay = true } }
    private static let arrows = Symbols.image("chevron.up.chevron.down", 8, .bold, .white)

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero, pullsDown: true)
        isBordered = false
        setAccessibilityTitle("Mac")
        setAccessibilityLabel("Mac")
        setAccessibilityIdentifier("mac-switcher")
        toolTip = "Use this Mac, or another Mac this one is paired with"
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The blue of the pairing button for this Mac, orange while another one
    /// is on screen.
    private var tint: NSColor {
        model.isRemote ? NSColor(red: 0.90, green: 0.50, blue: 0.12, alpha: 1) : NSColor(red: 0.33, green: 0.52, blue: 0.96, alpha: 1)
    }

    func update() {
        let name = model.remote?.name ?? "This Mac"
        words = Words(name, .systemFont(ofSize: 12, weight: .semibold), .white)
        symbol = Symbols.image(model.isRemote ? "macbook" : "desktopcomputer", 11, .bold, .white)
        setAccessibilityValue(name)
        // The first is the button's own, not one of the menu.
        menu?.show([.note(name)] + entries)
        needsDisplay = true
    }

    private var entries: [MenuEntry] {
        let model = model
        var entries = [MenuEntry(title: "This Mac", symbol: model.isRemote ? "desktopcomputer" : "checkmark") { model.switchTo(nil) }]
        if !model.remoteMacs.isEmpty {
            entries.append(.separator)
            entries += model.remoteMacs.map { mac in
                MenuEntry(title: mac.name, symbol: model.remote?.id == mac.id ? "checkmark" : "macbook") { model.switchTo(mac) }
            }
        }
        entries += [.separator, MenuEntry(title: "Pair with Another Mac…") { model.showPairMac = true }]
        if !model.remoteMacs.isEmpty {
            entries.append(MenuEntry(title: "Forget", submenu: model.remoteMacs.map { mac in MenuEntry(title: mac.name) { [weak self] in self?.forget(mac) } }))
        }
        return entries
    }

    private func forget(_ mac: RemoteMac) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Forget \(mac.name)?"
        alert.informativeText = "Sessions keep running on \(mac.name). To use it from here again you pair with it once more."
        alert.addButton(withTitle: "Forget").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [model] in if $0 == .alertFirstButtonReturn { model.forget(mac) } }
    }

    // MARK: Drawn as the pairing button is, filled: it says which Mac this
    // is rather than being one more button to start something. On another Mac
    // it takes that Mac's colour, which is hard to miss.

    override var fittingSize: NSSize {
        let content = (symbol?.size.width ?? 0) + 6 + words.size.width + 6 + (Self.arrows?.size.width ?? 0)
        return NSSize(width: (content + 22).rounded(.up), height: words.size.height + 10)
    }

    override var intrinsicContentSize: NSSize { fittingSize }
    /// Its colours are its own, not mixed with the header's.
    override var allowsVibrancy: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        tint.withAlphaComponent(isHovered ? 1 : 0.88).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        var x: CGFloat = 11
        symbol?.draw(atX: x, middle: bounds.midY)
        x += (symbol?.size.width ?? 0) + 6
        words.draw(atX: x, middle: bounds.midY)
        x += words.size.width + 6
        Self.arrows?.draw(atX: x, middle: bounds.midY, alpha: 0.75)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
}

import AgentTermProtocol
import AppKit

/// The bar at the window's left edge: Sessions and Settings, the window's
/// places, as the iPhone's tabs are. The place shown hides its list when
/// pressed again.
final class PlacesBar: Ground {
    static let width: CGFloat = 46
    private let model: AppModel
    private let sessions = PlaceButton(symbol: "terminal")
    private let settings = PlaceButton(symbol: "gearshape")

    init(model: AppModel) {
        self.model = model
        super.init(.activityBar)
        sessions.press = { model.show(.sessions) }
        settings.press = { model.show(.settings) }
        addSubview(sessions)
        addSubview(settings)
        update()
    }

    func update() {
        show(sessions, .sessions, "Sessions")
        show(settings, .settings, "Settings", shortcut: " (⌘,)")
    }

    private func show(_ button: PlaceButton, _ place: AppModel.Place, _ title: String, shortcut: String = "") {
        let selected = model.place == place
        button.isSelected = selected
        button.name(title, id: "place-\(place.rawValue)", help: selected && model.showSidebar ? "Hide the list of \(title)" : title + shortcut)
    }

    override func layout() {
        super.layout()
        let size = NSSize(width: Self.width, height: 40)
        sessions.frame = NSRect(origin: NSPoint(x: 0, y: 8), size: size)
        settings.frame = NSRect(origin: NSPoint(x: 0, y: bounds.height - 48), size: size)
    }
}

private final class PlaceButton: PressView {
    private let symbol: String
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            setAccessibilitySelected(isSelected)
            needsDisplay = true
        }
    }

    init(symbol: String) {
        self.symbol = symbol
        super.init(frame: .zero)
    }

    override func draw(_ dirtyRect: NSRect) {
        let color: NSColor = isSelected ? .labelColor : isHovered ? .labelColor.withAlphaComponent(0.72) : .secondaryLabelColor
        if let image = Symbols.image(symbol, 17, .regular, color) { image.draw(atX: (bounds.width - image.size.width) / 2, middle: bounds.midY) }
        // Which place is shown, as VS Code marks it.
        if isSelected {
            NSColor.controlAccentColor.setFill()
            NSRect(x: 0, y: 0, width: 2, height: bounds.height).fill()
        }
    }
}

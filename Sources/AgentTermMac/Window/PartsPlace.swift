import AgentTermProtocol
import AppKit

/// The middle of the window in Sessions: the strip of the project's tabs,
/// and those on show: one, or one on the left, one on the right and one
/// below the full width.
final class ProjectPlace: Ground {
    private let model: AppModel
    private var strip: TabStrip?
    private var empty: EmptyPlace?
    private var parts: [SplitPart: PartPlace] = [:]
    private var across: SplitDivider?
    private var down: SplitDivider?

    init(model: AppModel) {
        self.model = model
        super.init(.canvas)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        update()
    }

    func update() {
        let pane = model.paneLayout.focusedPane
        setAccessibilityIdentifier("pane-\(pane.id)")
        if !pane.tabs.isEmpty || model.paneLayout.isSplit {
            if strip == nil {
                let strip = TabStrip(model: model)
                self.strip = strip
                addSubview(strip)
            }
            strip?.show(pane)
        } else {
            strip?.removeFromSuperview()
            strip = nil
        }
        if pane.front == nil {
            showParts([])
            if empty == nil {
                let empty = EmptyPlace(model: model)
                self.empty = empty
                addSubview(empty)
            }
            empty?.update()
        } else {
            empty?.removeFromSuperview()
            empty = nil
            showParts(model.shownParts)
        }
        needsLayout = true
    }

    /// As they are seen: the tabs, then each part.
    override func accessibilityChildren() -> [Any]? {
        let views: [NSView?] = [strip, empty] + [SplitPart.main, .right, .below].map { parts[$0] } + [across, down]
        return NSAccessibility.unignoredChildren(from: views.compactMap { $0 })
    }

    private func showParts(_ shown: [SplitPart]) {
        let members = model.tabs(in: model.shownProject), split = model.tabSplit
        for part in parts.keys where !shown.contains(part) { parts.removeValue(forKey: part)?.removeFromSuperview() }
        for part in shown {
            let place = parts[part] ?? PartPlace(part, model: model)
            if parts[part] == nil {
                parts[part] = place
                addSubview(place, positioned: .below, relativeTo: nil)
            }
            let session = split.tab(in: part, members: members).flatMap { model.session(forTab: $0) }
            place.show(session, focused: split.focusedPart(members: members) == part, isOneOfSeveral: shown.count > 1)
        }
        across = divider(across, isShown: shown.contains(.right), .sideBySide) { [model] in model.setShares(across: $0) }
        down = divider(down, isShown: shown.contains(.below), .stacked) { [model] in model.setShares(down: $0) }
    }

    private func divider(_ old: SplitDivider?, isShown: Bool, _ axis: PaneLayout.Axis, _ share: @escaping (Double) -> Void) -> SplitDivider? {
        guard isShown else {
            old?.removeFromSuperview()
            return nil
        }
        if let old { return old }
        let divider = SplitDivider(axis)
        divider.dragged = { [weak self] in self?.needsLayout = true }
        divider.letGo = share
        // Over both sides, so that its handle can be caught on either.
        addSubview(divider)
        return divider
    }

    override func layout() {
        super.layout()
        let top = strip == nil ? 0 : TabStrip.height
        strip?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        var room = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        empty?.frame = room
        if let down, let below = parts[.below] {
            let (upper, lower) = down.divide(room, share: model.tabSplit.down)
            below.frame = lower
            room = upper
        }
        if let across, let right = parts[.right] {
            let (left, other) = across.divide(room, share: model.tabSplit.across)
            right.frame = other
            room = left
        }
        parts[.main]?.frame = room
        // Where a terminal would go, less the strip of tabs it will have then.
        if empty != nil {
            let strip = strip == nil ? model.tabStripHeight : 0
            model.terminalArea = CGSize(
                width: bounds.width - 2 * TerminalInsets.horizontal, height: room.height - TerminalInsets.top - TerminalInsets.bottom - strip)
        }
    }
}

/// One of the tabs on show, in its place.
private final class PartPlace: Ground {
    private let part: SplitPart
    private let model: AppModel
    private let place: SessionPlace
    private let ring = PartRing()
    /// Which place wrote the part's frame.
    private let token = UUID()

    init(_ part: SplitPart, model: AppModel) {
        self.part = part
        self.model = model
        place = SessionPlace(model: model)
        super.init(.canvas)
        addSubview(place)
        addSubview(ring)
        registerForDraggedTypes([DragView.carried])
    }

    func show(_ session: SessionInfo?, focused: Bool, isOneOfSeveral: Bool) {
        place.isHidden = session == nil
        if let session { place.show(session, focused: focused) }
        takesTabs = isOneOfSeveral
        ring.isFocused = focused && isOneOfSeveral
    }

    override func layout() {
        super.layout()
        place.frame = bounds
        ring.frame = bounds
        tellFrame()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        tellFrame()
    }

    override func setFrameOrigin(_ origin: NSPoint) {
        super.setFrameOrigin(origin)
        tellFrame()
    }

    /// Where it is in the window, for a click to find it.
    private func tellFrame() {
        guard let content = window?.contentView else { return model.setPaneFrame(nil, for: part, by: token) }
        var frame = convert(bounds, to: content)
        if !content.isFlipped { frame.origin.y = content.bounds.height - frame.maxY }
        model.setPaneFrame(frame, for: part, by: token)
    }

    // MARK: A tab dropped here is shown here

    private var takesTabs = false

    private var dragged: String? {
        guard takesTabs, let tab = model.draggedTab, model.tabs(in: model.shownProject).contains(tab) else { return nil }
        return tab
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        ring.isTarget = dragged != nil
        return dragged == nil ? [] : .move
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { dragged == nil ? [] : .move }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { ring.isTarget = false }
    override func draggingEnded(_ sender: any NSDraggingInfo) { ring.isTarget = false }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        ring.isTarget = false
        guard let dragged else { return false }
        model.showTab(dragged, in: part)
        return true
    }
}

/// The frame of the part the keyboard is in, when several are on show (the
/// owner's request, 2026-11-21), and the light over one a tab is dragged to.
private final class PartRing: NSView {
    var isFocused = false { didSet { if isFocused != oldValue { needsDisplay = true } } }
    var isTarget = false { didSet { if isTarget != oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.zPosition = 20
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }

    /// The layer's own border: a picture as large as the terminal would cost
    /// as much as the terminal's.
    override func updateLayer() {
        layer?.borderWidth = isFocused || isTarget ? 2 : 0
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(isTarget ? 1 : 0.85).cgColor
        layer?.backgroundColor = isTarget ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor : nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Between two parts, dragged to give one more room. A gutter rather than a
/// line, so that the parts read as parts.
private final class SplitDivider: NSView {
    private let axis: PaneLayout.Axis
    /// While it is dragged.
    private var share: Double?
    private var total: CGFloat = 0
    private var start: CGFloat = 0
    var dragged: (() -> Void)?
    var letGo: ((Double) -> Void)?

    private static let gutter: CGFloat = 6
    /// Wider than the gutter, so it is easy to catch.
    private static let handle: CGFloat = 12

    init(_ axis: PaneLayout.Axis) {
        self.axis = axis
        super.init(frame: .zero)
        wantsLayer = true
        layer?.zPosition = 30
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Divider")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private var isSideBySide: Bool { axis == .sideBySide }

    /// Places itself in a room, and says what is left on each side.
    func divide(_ room: NSRect, share fixed: Double) -> (NSRect, NSRect) {
        total = isSideBySide ? room.width : room.height
        start = isSideBySide ? room.minX : room.minY
        let first = max(0, (total - Self.gutter) * CGFloat(share ?? fixed)).rounded(toMultipleOf: 1 / (window?.backingScaleFactor ?? 2)), second = max(0, total - Self.gutter - first)
        let over = (Self.handle - Self.gutter) / 2
        if isSideBySide {
            frame = NSRect(x: room.minX + first - over, y: room.minY, width: Self.handle, height: room.height)
            return (
                NSRect(x: room.minX, y: room.minY, width: first, height: room.height), NSRect(x: room.maxX - second, y: room.minY, width: second, height: room.height)
            )
        }
        frame = NSRect(x: room.minX, y: room.minY + first - over, width: room.width, height: Self.handle)
        return (NSRect(x: room.minX, y: room.minY, width: room.width, height: first), NSRect(x: room.minX, y: room.maxY - second, width: room.width, height: second))
    }

    override func draw(_ dirtyRect: NSRect) {
        let over = (Self.handle - Self.gutter) / 2
        let gutter = isSideBySide ? bounds.insetBy(dx: over, dy: 0) : bounds.insetBy(dx: 0, dy: over)
        // Lighter than the parts on both sides, edged by a line on each, so
        // that where one ends is seen at once.
        NSColor(white: 0.17, alpha: 1).setFill()
        gutter.fill()
        NSColor(white: 1, alpha: 0.10).setFill()
        let lines =
            isSideBySide
            ? [NSRect(x: gutter.minX, y: 0, width: 1, height: gutter.height), NSRect(x: gutter.maxX - 1, y: 0, width: 1, height: gutter.height)]
            : [NSRect(x: 0, y: gutter.minY, width: gutter.width, height: 1), NSRect(x: 0, y: gutter.maxY - 1, width: gutter.width, height: 1)]
        for line in lines { line.fill(using: .sourceOver) }
        // A grip in the middle, which says it can be dragged.
        NSColor(white: 1, alpha: 0.35).setFill()
        let grip = isSideBySide ? NSSize(width: 2, height: 28) : NSSize(width: 28, height: 2)
        NSBezierPath(roundedRect: NSRect(x: gutter.midX - grip.width / 2, y: gutter.midY - grip.height / 2, width: grip.width, height: grip.height), xRadius: 1, yRadius: 1)
            .fill()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: isSideBySide ? .resizeLeftRight : .resizeUpDown) }

    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard let superview, total > 0 else { return }
        let point = superview.convert(event.locationInWindow, from: nil)
        share = min(max(Double(((isSideBySide ? point.x : point.y) - start) / total), 0.1), 0.9)
        dragged?()
    }

    override func mouseUp(with event: NSEvent) {
        guard let share else { return }
        letGo?(share)
        self.share = nil
    }
}

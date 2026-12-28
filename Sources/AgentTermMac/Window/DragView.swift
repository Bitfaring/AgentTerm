import AppKit
import UniformTypeIdentifiers

/// Something that can be picked up, and dropped on: a tab, a session or a
/// folder. What is dragged is known from the model; what the drag itself
/// carries is plain data, which a terminal does not take for text to insert.
@MainActor
class DragView: PressView, NSDraggingSource {
    /// Picked up. Without it, the view is not to be dragged.
    var pickUp: (() -> Void)?
    /// Let go of, dropped somewhere or not.
    var letGo: (() -> Void)?
    /// What would be done with what is dragged over it; nothing, when empty.
    var takes: ((NSDraggingInfo) -> NSDragOperation)?
    var take: ((NSDraggingInfo) -> Bool)?
    /// Whether what is over it would land here, for a mark that says so.
    private(set) var isTarget = false { didSet { if isTarget != oldValue { targetChanged() } } }

    static let carried = NSPasteboard.PasteboardType(UTType.data.identifier)
    private static let farEnough: CGFloat = 4
    private var pressedAt: NSPoint?

    /// Where what is dragged will land.
    private lazy var landing: CALayer = {
        let mark = CALayer()
        mark.backgroundColor = NSColor.controlAccentColor.cgColor
        mark.cornerRadius = 1.25
        return mark
    }()
    /// Where its mark is; it may be beside the view, in the gap before it.
    var landingPlace: NSRect { .zero }

    func targetChanged() {
        guard isTarget else { return landing.removeFromSuperlayer() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        landing.frame = landingPlace
        layer?.addSublayer(landing)
        CATransaction.commit()
    }

    func acceptDrops() { registerForDraggedTypes([Self.carried, .fileURL]) }

    /// The folders and files of a drag from the Finder.
    static func files(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    // MARK: Picked up

    override func mouseDown(with event: NSEvent) { pressedAt = event.locationInWindow }

    override func mouseDragged(with event: NSEvent) {
        super.mouseDragged(with: event)
        guard let pickUp, let from = pressedAt, hypot(event.locationInWindow.x - from.x, event.locationInWindow.y - from.y) > Self.farEnough else { return }
        pressedAt = nil
        pickUp()
        let carried = NSPasteboardItem()
        carried.setData(Data(), forType: Self.carried)
        let item = NSDraggingItem(pasteboardWriter: carried)
        item.setDraggingFrame(bounds, contents: picture)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard pressedAt != nil else { return }
        pressedAt = nil
        super.mouseUp(with: event)
    }

    private var picture: NSImage? {
        guard let drawn = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: drawn)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(drawn)
        return image
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) { letGo?() }

    // MARK: Dropped on

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = takes?(sender) ?? []
        // A file from the Finder goes to the end wherever it is dropped.
        isTarget = operation == .move
        return operation
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { isTarget = false }
    override func draggingEnded(_ sender: any NSDraggingInfo) { isTarget = false }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isTarget = false
        return take?(sender) ?? false
    }
}

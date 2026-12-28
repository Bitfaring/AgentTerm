import CoreGraphics

/// Where the Mac shows another device's screen in a pane: in the middle, with
/// a frame around it and room around that.
public struct FramedGrid: Equatable, Sendable {
    /// How far the frame is from the text.
    static let outset: CGFloat = 10
    /// How far the frame stays from the pane's edges: on the edge, it looked
    /// stuck to the usage band under it (SIZE-17).
    static let gap: CGFloat = 10
    public static let margin = outset + gap

    /// How much the grid is scaled down to fit, 1 for not at all. One larger
    /// than the pane, an iPad's in a short part of the window, is shown whole,
    /// as the iPhone shows the Mac's: at its own size, its last rows, where
    /// the prompt is, were cut off under the pane (SIZE-9).
    public let scale: CGFloat
    /// The grid as it is seen.
    public let rect: CGRect
    /// The frame around it.
    public var frame: CGRect { rect.insetBy(dx: -Self.outset, dy: -Self.outset) }

    public init(grid: CGSize, in pane: CGSize) {
        let room = CGSize(width: max(1, pane.width - 2 * Self.margin), height: max(1, pane.height - 2 * Self.margin))
        scale = grid.width > 0 && grid.height > 0 ? min(1, room.width / grid.width, room.height / grid.height) : 1
        let shown = CGSize(width: grid.width * scale, height: grid.height * scale)
        rect = CGRect(
            x: max(0, ((pane.width - shown.width) / 2).rounded(.down)), y: max(0, ((pane.height - shown.height) / 2).rounded(.up)), width: shown.width,
            height: shown.height)
    }
}

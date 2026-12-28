import AgentTermProtocol
import SwiftUI

#if os(iOS)
import SwiftTerm
#endif

/// Works out how many columns and rows fit an area before any terminal is
/// shown in it.
///
/// A session has to be started with some size. If that size is a guess, the
/// shell draws its first prompt for the wrong width, and zsh in particular
/// leaves a stray "%" on screen: it prints the mark and then pads the line
/// to what it believes is the width, and the padding wraps when the real
/// width is smaller.
@MainActor
public enum TerminalMetrics {
    /// By font and size: a font picked anew is measured anew.
    private static var cache: [String: (cell: CGSize, extraWidth: CGFloat)] = [:]

    #if os(macOS)
    /// The grid a terminal with this font would pick for an area this large,
    /// on a display of so many pixels a point: letters are whole pixels
    /// wide, so the same area holds another grid on another display (#370).
    public static func grid(for area: CGSize, fontSize: CGFloat, scale: CGFloat) -> TermSize? {
        grid(for: area, metrics: measure(fontSize: fontSize, scale: scale))
    }
    #else
    /// The grid a terminal with this font would pick for an area this large.
    public static func grid(for area: CGSize, fontSize: CGFloat) -> TermSize? { grid(for: area, metrics: measure(fontSize: fontSize)) }
    #endif

    private static func grid(for area: CGSize, metrics: (cell: CGSize, extraWidth: CGFloat)) -> TermSize? {
        guard area.width > 0, area.height > 0, metrics.cell.width > 0, metrics.cell.height > 0 else { return nil }
        return grid(for: CGSize(width: area.width - metrics.extraWidth, height: area.height), cell: metrics.cell)
    }

    static func grid(for area: CGSize, cell: CGSize) -> TermSize {
        // A hair more than it is: what comes out a whole number of cells is
        // not to lose one to rounding.
        TermSize(cols: max(Int(area.width / cell.width + 0.001), 2), rows: max(Int(area.height / cell.height + 0.001), 2))
    }

    #if os(macOS)
    /// The Mac's own terminal gives all of its width to the grid.
    private static func measure(fontSize: CGFloat, scale: CGFloat) -> (cell: CGSize, extraWidth: CGFloat) {
        let key = "\(TerminalStyle.fontName ?? "") \(fontSize) \(scale)"
        if let known = cache[key] { return known }
        let metrics = CellMetrics(font: GlyphAtlas.pixelFont(TerminalStyle.font(size: fontSize), scale: scale))
        let result = (cell: CGSize(width: CGFloat(metrics.width) / scale, height: CGFloat(metrics.height) / scale), extraWidth: CGFloat(0))
        cache[key] = result
        return result
    }
    #else
    /// Cell size, and the width the view keeps for itself (a scroll bar),
    /// taken from a terminal view rather than from font tables so they match
    /// what the real view will do.
    private static func measure(fontSize: CGFloat) -> (cell: CGSize, extraWidth: CGFloat) {
        let key = "\(TerminalStyle.fontName ?? "") \(fontSize)"
        if let known = cache[key] { return known }
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        // Never drawn, so it can always be closed at once.
        defer { view.updateUiClosed() }
        view.font = TerminalStyle.font(size: fontSize)
        // Two widths tell the cell width apart from the fixed extra.
        view.resize(cols: 80, rows: 20)
        let narrow = view.getOptimalFrameSize().size
        view.resize(cols: 160, rows: 40)
        let wide = view.getOptimalFrameSize().size
        let cellWidth = (wide.width - narrow.width) / 80
        let cellHeight = (wide.height - narrow.height) / 20
        let result = (cell: CGSize(width: cellWidth, height: cellHeight), extraWidth: max(0, narrow.width - cellWidth * 80))
        cache[key] = result
        return result
    }
    #endif
}

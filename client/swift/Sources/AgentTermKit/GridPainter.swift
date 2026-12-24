import AgentTermCore
import CoreText
import Foundation

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

private enum Flags {
    static let bold: UInt32 = 1
    static let italic: UInt32 = 1 << 1
    static let faint: UInt32 = 1 << 2
    static let inverse: UInt32 = 1 << 4
    static let invisible: UInt32 = 1 << 5
    static let strikethrough: UInt32 = 1 << 6
    static let underline: UInt32 = 7 << 8
    static let wide: UInt32 = 1 << 16
    static let selected: UInt32 = 1 << 17
    /// How the bold and italic bits of a cell, taken together, number the four faces.
    static let face = bold | italic
}

/// What is drawn over the terminal's own cells.
public struct Over {
    public var hasFocus = false
    /// Whether a blinking cursor is lit.
    public var isLit = true
    /// What an input method is composing, not typed yet.
    public var composing = ""

    public init() {}
}

/// Draws a terminal's screen. Text in the terminal's own font goes out a run at a time, with the
/// numbers of its glyphs kept; what that font lacks is laid out by Core Text, and kept too. Inside
/// all is in pixels.
@MainActor
public final class GridPainter {
    private final class Face {
        let font: CTFont
        var glyphs: [UInt32: CGGlyph] = [:]
        init(_ font: CTFont) { self.font = font }
    }

    /// Text in another font, and how far it is moved to be in the middle of its cells.
    private struct Placed {
        let line: CTLine
        let left: CGFloat
    }

    private struct PlacedKey: Hashable {
        let text: String
        let flags: UInt32
        let color: UInt32
        let isFaint: Bool
    }

    private struct Run {
        var glyphs: [CGGlyph] = []
        var start = 0
        var face = 0
        var color: UInt32 = 0
        var isFaint = false
    }

    /// More characters of other fonts than are on a few full screens.
    private static let placedKept = 4096

    public let scale: CGFloat
    private let faces: [Face]
    private let width: CGFloat
    private let height: CGFloat
    private let baseline: CGFloat
    /// Of lines under and through text.
    private let line: CGFloat
    private let underline: CGFloat
    private let strike: CGFloat
    private var placed: [PlacedKey: Placed] = [:]
    private var colors: [UInt64: CGColor] = [:]

    /// Of a cell, in points.
    public var cell: CGSize { CGSize(width: width / scale, height: height / scale) }

    /// Of `family`, or of the system's own when that is empty or gone.
    public init(family: String, size: CGFloat, scale: CGFloat) {
        let pixels = size * scale
        let chosen = Self.font(family, pixels)
        faces = (0..<4).map { bits in
            var traits: CTFontSymbolicTraits = []
            if UInt32(bits) & Flags.bold != 0 { traits.insert(.traitBold) }
            if UInt32(bits) & Flags.italic != 0 { traits.insert(.traitItalic) }
            return Face(CTFontCreateCopyWithSymbolicTraits(chosen, pixels, nil, traits, [.traitBold, .traitItalic]) ?? chosen)
        }
        let font = faces[0].font
        var (zero, glyph, advance) = (UniChar(48), CGGlyph(0), CGSize.zero)
        CTFontGetGlyphsForCharacters(font, &zero, &glyph, 1)
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
        let (above, below) = (CTFontGetAscent(font), CTFontGetDescent(font))
        self.scale = scale
        width = max(advance.width.rounded(), 1)
        height = max((above + below + CTFontGetLeading(font)).rounded(), 1)
        line = max(CTFontGetUnderlineThickness(font).rounded(), 1)
        baseline = ((height - above - below) / 2 + above).rounded()
        underline = min(max((baseline - CTFontGetUnderlinePosition(font)).rounded(), baseline + 1), height - line)
        strike = (baseline - CTFontGetXHeight(font) / 2).rounded()
    }

    private static func font(_ family: String, _ size: CGFloat) -> CTFont {
        #if canImport(AppKit)
        let chosen = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size)
        return (family.isEmpty ? nil : chosen) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        #else
        return UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        #endif
    }

    private func rect(_ x: Int, _ y: Int) -> CGRect {
        CGRect(x: CGFloat(x) * width, y: CGFloat(y) * height, width: width, height: height)
    }

    /// Into a context with its start at the top left, in points; `origin` is the first cell's corner.
    public func draw(_ screen: Screen, in context: CGContext, at origin: CGPoint, over: Over) {
        let info = screen.info
        let cols = Int(info.cols)
        guard cols > 0, let start = info.cells else { return }
        let cells = UnsafeBufferPointer(start: start, count: info.count)
        context.saveGState()
        defer { context.restoreGState() }
        context.scaleBy(x: 1 / scale, y: 1 / scale)
        context.translateBy(x: (origin.x * scale).rounded(), y: (origin.y * scale).rounded())
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let seen = context.boundingBoxOfClipPath
        for y in 0..<(cells.count / cols) where rect(0, y).maxY > seen.minY && rect(0, y).minY < seen.maxY {
            let row = UnsafeBufferPointer(rebasing: cells[(y * cols)..<((y + 1) * cols)])
            backgrounds(row, y, context)
            var run = Run()
            var x = 0
            while x < cols {
                glyph(row[x], x, y, y * cols + x, screen, &run, context)
                x += row[x].flags & Flags.wide != 0 ? 2 : 1
            }
            flush(&run, y, context)
            lines(row, y, context)
        }
        if info.has_cursor { cursor(info, cells, screen, over, context) }
    }

    // Colors

    private func color(_ argb: UInt32, isFaint: Bool = false) -> CGColor {
        let key = UInt64(argb) | (isFaint ? 1 << 32 : 0)
        if let known = colors[key] { return known }
        if colors.count > 8192 { colors.removeAll() }
        let made = Theme.cgColor(isFaint ? Theme.faded(argb) : argb)
        colors[key] = made
        return made
    }

    private func foreground(_ cell: ATCell) -> UInt32 {
        if cell.flags & Flags.inverse != 0 { return cell.background == 0 ? Theme.terminal : cell.background }
        return cell.foreground == 0 ? Theme.terminalText : cell.foreground
    }

    /// 0 where it is the terminal's own.
    private func background(_ cell: ATCell) -> UInt32 {
        if cell.flags & Flags.selected != 0 { return Theme.selection }
        if cell.flags & Flags.inverse != 0 { return cell.foreground == 0 ? Theme.terminalText : cell.foreground }
        return cell.background
    }

    private func backgrounds(_ row: UnsafeBufferPointer<ATCell>, _ y: Int, _ context: CGContext) {
        var start = 0
        while start < row.count {
            let argb = background(row[start])
            var end = start + 1
            while end < row.count, background(row[end]) == argb { end += 1 }
            if argb != 0 {
                context.setFillColor(color(argb))
                context.fill(rect(start, y).union(rect(end - 1, y)))
            }
            start = end
        }
    }

    // Text

    /// Adds a cell to the run, or draws it by itself.
    private func glyph(
        _ cell: ATCell, _ x: Int, _ y: Int, _ index: Int, _ screen: Screen, _ run: inout Run, _ context: CGContext,
        over: UInt32? = nil
    ) {
        guard cell.codepoint > 32, cell.flags & Flags.invisible == 0 else { return }
        let argb = over ?? foreground(cell)
        let isFaint = cell.flags & Flags.faint != 0
        if Self.isBox(cell.codepoint) {
            let boxes = Boxes(context: context, scale: scale) { self.color($0) }
            if boxes.draw(cell.codepoint, in: rect(x, y), isFaint ? Theme.faded(argb) : argb) { return }
        }
        let cluster = screen.cluster(index)
        let face = Int(cell.flags & Flags.face)
        let isWide = cell.flags & Flags.wide != 0
        let glyph = cluster == nil && !isWide ? number(of: cell.codepoint, face) : 0
        guard glyph != 0 else {
            let one = Unicode.Scalar(cell.codepoint).map { String(Character($0)) }
            if let text = cluster ?? one { other(text, cell.flags, argb, isFaint, x, y, context) }
            return
        }
        let follows = run.start + run.glyphs.count == x
        if !(follows && run.face == face && run.color == argb && run.isFaint == isFaint) { flush(&run, y, context) }
        if run.glyphs.isEmpty { (run.start, run.face, run.color, run.isFaint) = (x, face, argb, isFaint) }
        run.glyphs.append(glyph)
    }

    /// Where those are that the core draws. Most text is not, and need not be asked about.
    private static func isBox(_ codepoint: UInt32) -> Bool {
        (0x2500...0x259F).contains(codepoint) || (0xE0B0...0xE0BF).contains(codepoint)
    }

    /// 0 when the font has none.
    private func number(of codepoint: UInt32, _ face: Int) -> CGGlyph {
        let face = faces[face]
        if let known = face.glyphs[codepoint] { return known }
        var glyphs: [CGGlyph] = [0, 0]
        if let scalar = Unicode.Scalar(codepoint) {
            let units = Array(String(Character(scalar)).utf16)
            if !CTFontGetGlyphsForCharacters(face.font, units, &glyphs, units.count) { glyphs[0] = 0 }
        }
        face.glyphs[codepoint] = glyphs[0]
        return glyphs[0]
    }

    private func flush(_ run: inout Run, _ y: Int, _ context: CGContext) {
        guard !run.glyphs.isEmpty else { return }
        // The text's own space goes up.
        let positions = run.glyphs.indices.map {
            CGPoint(x: CGFloat(run.start + $0) * width, y: -(CGFloat(y) * height + baseline))
        }
        context.setFillColor(color(run.color, isFaint: run.isFaint))
        context.textPosition = .zero
        CTFontDrawGlyphs(faces[run.face].font, run.glyphs, positions, run.glyphs.count, context)
        run.glyphs.removeAll(keepingCapacity: true)
    }

    private func other(
        _ text: String, _ flags: UInt32, _ argb: UInt32, _ isFaint: Bool, _ x: Int, _ y: Int, _ context: CGContext
    ) {
        let kind = flags & (Flags.face | Flags.wide)
        let key = PlacedKey(text: text, flags: kind, color: argb, isFaint: isFaint)
        if placed.count >= Self.placedKept { placed.removeAll() }
        let found = placed[key] ?? place(text, kind, color(argb, isFaint: isFaint))
        placed[key] = found
        let cell = rect(x, y)
        context.textPosition = CGPoint(x: cell.minX + found.left, y: cell.minY + baseline)
        CTLineDraw(found.line, context)
    }

    private func place(_ text: String, _ flags: UInt32, _ color: CGColor) -> Placed {
        let isWide = flags & Flags.wide != 0
        let room = width * (isWide ? 2 : 1)
        // A sign one cell wide, as ✓ and ⏺, is text in the text's color. Emoji take two.
        let isSign = !isWide && text.unicodeScalars.count == 1
        let said = isSign ? text + "\u{FE0E}" : text
        func lay(_ font: CTFont) -> (CTLine, CGFloat) {
            let named: [NSAttributedString.Key: Any] = [
                .init(kCTFontAttributeName as String): font,
                .init(kCTForegroundColorAttributeName as String): color,
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: said, attributes: named))
            return (line, CTLineGetTypographicBounds(line, nil, nil, nil))
        }
        let font = faces[Int(flags & Flags.face)].font
        var (line, taken) = lay(font)
        if taken > room * 1.02 {
            // Made to fit rather than cut off, or drawn over the next cell.
            (line, taken) = lay(CTFontCreateCopyWithAttributes(font, CTFontGetSize(font) * room / taken, nil, nil))
        }
        return Placed(line: line, left: ((room - taken) / 2).rounded())
    }

    private func lines(_ row: UnsafeBufferPointer<ATCell>, _ y: Int, _ context: CGContext) {
        for (x, cell) in row.enumerated() {
            let kind = (cell.flags & Flags.underline) >> 8
            let isStruck = cell.flags & Flags.strikethrough != 0
            guard kind != 0 || isStruck else { continue }
            let area = rect(x, y)
            context.setFillColor(color(foreground(cell), isFaint: cell.flags & Flags.faint != 0))
            func fill(_ left: CGFloat, _ top: CGFloat, _ width: CGFloat) {
                context.fill(CGRect(x: left, y: top, width: width, height: line))
            }
            if isStruck { fill(area.minX, area.minY + strike, area.width) }
            let top = area.minY + underline
            switch kind {
            case 0: break
            case 2:
                fill(area.minX, min(top + line, area.maxY - line), area.width)
                fill(area.minX, top - line, area.width)
            case 3:
                // Up on the first half of each cell and down on the other.
                let (low, high) = (area.maxY - line, top - line)
                context.setStrokeColor(color(foreground(cell)))
                context.setLineWidth(line)
                context.addLines(between: [
                    CGPoint(x: area.minX, y: low), CGPoint(x: area.midX, y: high), CGPoint(x: area.maxX, y: low),
                ])
                context.strokePath()
            case 4, 5:
                let step = area.width / (kind == 4 ? 4 : 2)
                for left in stride(from: area.minX, to: area.maxX - 0.5, by: step) { fill(left, top, max(step * 0.6, 1)) }
            default: fill(area.minX, top, area.width)
            }
        }
    }

    // The cursor

    private func cursor(
        _ info: ATScreenInfo, _ cells: UnsafeBufferPointer<ATCell>, _ screen: Screen, _ over: Over, _ context: CGContext
    ) {
        let (x, y) = (Int(info.cursor_x), Int(info.cursor_y))
        let index = y * Int(info.cols) + x
        guard cells.indices.contains(index) else { return }
        var area = rect(x, y)
        guard over.composing.isEmpty else { return composition(over.composing, area, context) }
        let cell = cells[index]
        if cell.flags & Flags.wide != 0 { area.size.width *= 2 }
        let bar = max((2 * scale).rounded(), 1)
        context.setFillColor(color(Theme.cursor))
        context.setStrokeColor(color(Theme.cursor, isFaint: !over.hasFocus))
        func outline() { context.stroke(area.insetBy(dx: line / 2, dy: line / 2), width: line) }
        switch info.cursor_style {
        case _ where !over.hasFocus: outline()
        case _ where !over.isLit: break
        case 0: context.fill(CGRect(x: area.minX, y: area.minY, width: bar, height: area.height))
        case 2: context.fill(CGRect(x: area.minX, y: area.maxY - bar, width: area.width, height: bar))
        case 3: outline()
        default:
            context.fill(area)
            // The character under it, in the color behind it.
            var under = cell
            under.flags &= Flags.face | Flags.wide
            var run = Run()
            glyph(under, x, y, index, screen, &run, context, over: Theme.terminal)
            flush(&run, y, context)
        }
    }

    private func composition(_ text: String, _ cell: CGRect, _ context: CGContext) {
        let font = faces[0].font
        let named: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): color(Theme.terminalText),
        ]
        let laid = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: named))
        let taken = CTLineGetTypographicBounds(laid, nil, nil, nil).rounded(.up)
        context.setFillColor(color(Theme.terminal))
        context.fill(CGRect(x: cell.minX, y: cell.minY, width: taken + 2 * scale, height: cell.height))
        context.textPosition = CGPoint(x: cell.minX, y: cell.minY + baseline)
        CTLineDraw(laid, context)
        context.setFillColor(color(Theme.cursor))
        context.fill(CGRect(x: cell.minX, y: cell.minY + underline, width: taken, height: line))
        context.fill(CGRect(x: cell.minX + taken, y: cell.minY, width: 2 * scale, height: cell.height))
    }
}

#if os(macOS)
import AppKit
import GhosttyVt
import IOSurface

/// A color as the pixels have it: 0xAARRGGBB, blue first in memory.
typealias Pixel = UInt32

struct Box {
    var x: Int32, y: Int32, width: Int32, height: Int32
    var color: Pixel
}

struct Glyph {
    var x: Int32, y: Int32
    var offset: UInt32
    var width: UInt16, height: UInt16
    var color: Pixel
    var isColor: Bool
}

/// Pixels that are drawn into, and the rows of them that may be.
struct Canvas {
    let pixels: UnsafeMutablePointer<UInt32>
    /// Pixels from one row to the next.
    let stride: Int
    let width: Int
    var top = 0, bottom: Int

    func fill(_ color: Pixel, x: Int, y: Int, width: Int, height: Int) {
        let from = max(top, y), to = min(bottom, y + height), left = max(0, x), right = min(self.width, x + width)
        guard from < to, left < right else { return }
        for row in from..<to { (pixels + row * stride + left).update(repeating: color, count: right - left) }
    }

    func draw(_ box: Box, dy: Int) { fill(box.color, x: Int(box.x), y: Int(box.y) + dy, width: Int(box.width), height: Int(box.height)) }

    func draw(_ glyph: Glyph, dy: Int, from ink: UnsafePointer<UInt8>) {
        let y = Int(glyph.y) + dy, x = Int(glyph.x), width = Int(glyph.width)
        let first = max(0, top - y), last = min(Int(glyph.height), bottom - y), left = max(0, -x), right = min(width, self.width - x)
        guard first < last, left < right else { return }
        let source = ink + Int(glyph.offset)
        if glyph.isColor {
            source.withMemoryRebound(to: UInt32.self, capacity: width * Int(glyph.height)) { source in
                for row in first..<last {
                    let line = pixels + (y + row) * stride + x, from = source + row * width
                    for column in left..<right { line[column] = Self.over(from[column], line[column]) }
                }
            }
            return
        }
        let redBlue = glyph.color & 0xFF00FF, green = glyph.color & 0x00FF00
        for row in first..<last {
            let line = pixels + (y + row) * stride + x, from = source + row * width
            for column in left..<right {
                // As much of the letter's color as it covers of the pixel, in
                // two parts at once: red and blue, then green.
                let cover = UInt32(from[column]), share = cover &+ (cover >> 7), rest = 256 &- share, under = line[column]
                let both = (redBlue &* share &+ (under & 0xFF00FF) &* rest) >> 8 & 0xFF00FF
                line[column] = 0xFF00_0000 | both | (green &* share &+ (under & 0x00FF00) &* rest) >> 8 & 0x00FF00
            }
        }
    }

    /// A pixel already multiplied by how much it covers, over another.
    private static func over(_ pixel: UInt32, _ under: UInt32) -> UInt32 {
        let cover = pixel >> 24, rest = 256 &- (cover &+ (cover >> 7))
        let both = (((under & 0xFF00FF) &* rest) >> 8 & 0xFF00FF) &+ (pixel & 0xFF00FF)
        return 0xFF00_0000 | both & 0xFF00FF | ((((under & 0x00FF00) &* rest) >> 8 & 0x00FF00) &+ (pixel & 0x00FF00)) & 0x00FF00
    }
}

/// Draws one terminal, on the processor and only what changed: a typed letter
/// is a few rows of some sixty. What a graphics processor saves is little of
/// that, and its driver and pictures took more memory than the rest of the app.
///
/// The picture is in strips of a few rows each. One without anything in it is
/// not there at all, the others are as wide as what is written in them, and
/// scrolling moves them: only the strips that come into sight are drawn.
@MainActor
final class TerminalRenderer {
    private struct Row {
        var backgrounds: [Box] = []
        var glyphs: [Glyph] = []
        var lines: [Box] = []
        /// Something in it reaches out of the row, a mark over a capital.
        var reachesUp = false, reachesDown = false
        /// Says what is in it: the same for two rows that look the same,
        /// nothing for one without anything in it.
        var mark: UInt64 = 0
        /// How far to the right it goes, in pixels.
        var right = 0

        mutating func finish() {
            guard !(backgrounds.isEmpty && glyphs.isEmpty && lines.isEmpty) else { return }
            var mark = Mark()
            for boxes in [backgrounds, lines] {
                mark.add(UInt64(boxes.count))
                for box in boxes {
                    mark.add(box.x, box.y)
                    mark.add(box.width, box.height)
                    mark.add(UInt64(box.color))
                    right = max(right, Int(box.x + box.width))
                }
            }
            for glyph in glyphs {
                mark.add(glyph.x, glyph.y)
                mark.add(UInt64(glyph.offset) << 32 | UInt64(glyph.color))
                right = max(right, Int(glyph.x) + Int(glyph.width))
            }
            self.mark = max(1, mark.value)
        }

        mutating func clear() {
            mark = 0
            right = 0
            backgrounds.removeAll(keepingCapacity: true)
            glyphs.removeAll(keepingCapacity: true)
            lines.removeAll(keepingCapacity: true)
            reachesUp = false
            reachesDown = false
        }
    }

    private struct Mark {
        private(set) var value: UInt64 = 0xCBF2_9CE4_8422_2325
        mutating func add(_ part: UInt64) {
            value = (value ^ part) &* 0x9E37_79B9_7F4A_7C15
            value ^= value >> 32
        }
        mutating func add(_ first: Int32, _ second: Int32) { add(UInt64(UInt32(bitPattern: first)) << 32 | UInt64(UInt32(bitPattern: second))) }
    }

    struct Cursor: Equatable {
        var column = 0, row = 0, columns = 1
        var isShown = false, blinks = false
        var style = GHOSTTY_CURSOR_STYLE_BLOCK
        var color: UInt32 = 0
        var text = "", glyphStyle = GlyphAtlas.Style()
    }

    private(set) var atlas: GlyphAtlas
    private var drawnGeneration = -1
    /// The row above the first in sight, drawn while scrolled by less than a
    /// row, and then those in sight.
    private var rows: [Row] = []
    private var columns = 0
    private var colors = GhosttyRenderStateColors()
    private var palette = [UInt32](repeating: 0, count: 256)
    private(set) var cursor = Cursor()
    var background: UInt32 { Self.value(colors.background) }
    private var foreground: UInt32 { Self.value(colors.foreground) }
    var selectionColor: UInt32 = 0x3A4A6B
    private var shift = 0
    private var isComposing = false
    /// The first row in sight, counted from the first line there is.
    private var top = 0

    /// A few rows of the picture, in memory the system shows them from.
    private struct Strip {
        var surface: IOSurface
        /// What its rows look like; nil for one that was not known.
        var marks: [UInt64?]
        /// As wide as what is in it asks for.
        var needed: Int
    }
    private static let rowsOfAStrip = 4
    /// As wide as is needed, but not another width with every letter typed.
    private static let widthStep = 256

    /// Those on show, by where they are in all the lines.
    private var strips: [Int: Strip] = [:]
    /// No longer on show, to be drawn into next. At rest there are none.
    private var spare: [IOSurface] = []
    private var stripBackground: UInt32 = 0

    /// Where a strip goes: its top, in pixels from the terminal's.
    struct Placed {
        let id: Int, y: Int
        let surface: IOSurface
    }

    init(font: NSFont, scale: CGFloat) {
        atlas = GlyphAtlas.shared(font: font, scale: scale)
        colors.size = MemoryLayout<GhosttyRenderStateColors>.size
    }

    func setFont(_ font: NSFont, scale: CGFloat) {
        atlas = GlyphAtlas.shared(font: font, scale: scale)
        drawnGeneration = -1
        forgetStrips()
    }

    /// For a terminal that is quiet: keeps only what is shown. True when
    /// some of that is wider than it need be, which the next drawing mends.
    func rest() -> Bool {
        spare = []
        isNarrowing = strips.values.contains { $0.surface.width > $0.needed }
        return isNarrowing
    }
    private var isNarrowing = false

    private func forgetStrips() {
        spare += strips.values.map(\.surface)
        strips = [:]
    }

    private static func surface(width: Int, height: Int) -> IOSurface? {
        let rowBytes = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, width * 4)
        guard
            let surface = IOSurface(properties: [
                .width: width, .height: height, .bytesPerElement: 4, .bytesPerRow: rowBytes, .pixelFormat: 0x4247_5241 as UInt32,  // "BGRA"
            ])
        else { return nil }
        if let space = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, space) }
        return surface
    }

    private static func value(_ color: GhosttyColorRgb) -> UInt32 { UInt32(color.r) << 16 | UInt32(color.g) << 8 | UInt32(color.b) }

    private static func pixel(_ color: UInt32) -> Pixel { 0xFF00_0000 | color }

    // MARK: Taking in what changed

    /// Takes the screen as it is now. A program that draws a frame in steps
    /// is not to be seen halfway: then what was taken before is drawn on.
    func capture(_ engine: TerminalEngine) {
        var overscan = GhosttyRenderStateOverscan(above: 1, below: 0)
        if rows.isEmpty { ghostty_render_state_set(engine.renderState, GHOSTTY_RENDER_STATE_OPT_OVERSCAN, &overscan) }
        ghostty_render_state_update(engine.renderState, engine.terminal)
        top = engine.scrollbar.offset
    }

    /// Makes again what changed in the screen last taken.
    func update(from engine: TerminalEngine) {
        let state = engine.renderState
        var dirty = GHOSTTY_RENDER_STATE_DIRTY_FALSE
        ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_DIRTY, &dirty)
        var columnCount: UInt16 = 0, rowCount: UInt16 = 0
        ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLS, &columnCount)
        ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_ROWS, &rowCount)
        let isAll =
            dirty == GHOSTTY_RENDER_STATE_DIRTY_FULL || Int(columnCount) != columns || Int(rowCount) + 1 != rows.count || atlas.generation != drawnGeneration
        guard isAll || dirty != GHOSTTY_RENDER_STATE_DIRTY_FALSE else { return takeCursor(engine) }
        if isAll {
            columns = Int(columnCount)
            if rows.count != Int(rowCount) + 1 { rows = Array(repeating: Row(), count: Int(rowCount) + 1) }
            beginAtlas()
            ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors)
            withUnsafeBytes(of: colors.palette) { bytes in
                let all = bytes.bindMemory(to: GhosttyColorRgb.self)
                for index in 0..<256 { palette[index] = Self.value(all[index]) }
            }
            var have = GhosttyRenderStateOverscan()
            ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_OVERSCAN, &have)
            if have.above == 0 { rows[0].clear() }
        } else {
            ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors)
        }
        takeRows(engine, all: isAll)
        // Drawing a character may have begun the texture anew: then what the
        // rows point to is gone.
        if atlas.generation != drawnGeneration {
            beginAtlas()
            takeRows(engine, all: true)
        }
        ghostty_render_state_clean(state)
        takeCursor(engine)
    }

    /// A mark says where in the atlas a letter is: of another, it says nothing.
    private func beginAtlas() {
        guard drawnGeneration != atlas.generation else { return }
        drawnGeneration = atlas.generation
        forgetStrips()
    }

    private func takeRows(_ engine: TerminalEngine, all: Bool) {
        var iterator = engine.rowIterator
        guard ghostty_render_state_get(engine.renderState, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &iterator) == GHOSTTY_SUCCESS else { return }
        var place: UInt16 = 0
        while all ? ghostty_render_state_row_iterator_next(iterator) : ghostty_render_state_row_iterator_next_dirty(iterator, &place) {
            var y: Int32 = 0
            ghostty_render_state_row_get(iterator, GHOSTTY_RENDER_STATE_ROW_DATA_VIEWPORT_Y, &y)
            let index = Int(y) + 1
            guard rows.indices.contains(index) else { continue }
            make(&rows[index], iterator, engine.rowCells)
            rows[index].finish()
        }
    }

    private func make(_ row: inout Row, _ iterator: GhosttyRenderStateRowIterator, _ cellsHandle: GhosttyRenderStateRowCells) {
        row.clear()
        var cells = cellsHandle
        guard ghostty_render_state_row_get(iterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &cells) == GHOSTTY_SUCCESS else { return }
        var selected = GhosttyRenderStateRowSelection()
        selected.size = MemoryLayout<GhosttyRenderStateRowSelection>.size
        let hasSelected = ghostty_render_state_row_get(iterator, GHOSTTY_RENDER_STATE_ROW_DATA_SELECTION, &selected) == GHOSTTY_SUCCESS
        let width = Int32(atlas.metrics.width), height = Int32(atlas.metrics.height), line = Int32(atlas.metrics.line)
        let plain = foreground, ground = background
        var column = -1
        while column + 1 < columns, ghostty_render_state_row_cells_next(cells) {
            column += 1
            var raw: GhosttyCell = 0
            ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw)
            let isSelected = hasSelected && column >= Int(selected.start_x) && column <= Int(selected.end_x)
            // Most of a screen is empty.
            if raw == 0, !isSelected { continue }
            var wide = GHOSTTY_CELL_WIDE_NARROW
            ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide)
            var scalar: UInt32 = 0
            ghostty_cell_get(raw, GHOSTTY_CELL_DATA_CODEPOINT, &scalar)
            var text = plain, back = ground
            var own = GhosttyColorRgb()
            if ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &own) == GHOSTTY_SUCCESS { back = Self.value(own) }
            var flags: UInt16 = 0
            var under: UInt32?
            var isStyled = false
            ghostty_cell_get(raw, GHOSTTY_CELL_DATA_HAS_STYLING, &isStyled)
            if isStyled {
                var style = GhosttyStyle()
                ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style)
                flags = style.flags
                text = color(style.fg_color, brighter: flags & 1 != 0) ?? plain
                under = color(style.underline_color, brighter: false)
                if flags & 1 << 4 != 0 { swap(&text, &back) }
                if flags & 1 << 2 != 0 { text = Self.between(text, back) }
                if flags & 1 << 5 != 0 { scalar = 0 }
            }
            if isSelected { back = selectionColor }
            let x = Int32(column) * width
            if back != ground {
                let color = Self.pixel(back)
                if let last = row.backgrounds.last, last.color == color, last.x + last.width == x {
                    row.backgrounds[row.backgrounds.count - 1].width += width
                } else {
                    row.backgrounds.append(Box(x: x, y: 0, width: width, height: height, color: color))
                }
            }
            if wide == GHOSTTY_CELL_WIDE_SPACER_TAIL || wide == GHOSTTY_CELL_WIDE_SPACER_HEAD { continue }
            let span = wide == GHOSTTY_CELL_WIDE_WIDE ? 2 : 1
            let ink = Self.pixel(text)
            if scalar > 0x20 {
                if !addBlock(scalar, x: x, ink, to: &row) {
                    var tag = GHOSTTY_CELL_CONTENT_CODEPOINT
                    ghostty_cell_get(raw, GHOSTTY_CELL_DATA_CONTENT_TAG, &tag)
                    let style = GlyphAtlas.Style(rawValue: UInt8(flags & 3))
                    let entry =
                        tag == GHOSTTY_CELL_CONTENT_CODEPOINT_GRAPHEME
                        ? atlas.entry(for: Self.cluster(cells), style: style, columns: span) : atlas.entry(for: scalar, style: style, columns: span)
                    add(entry, x: x, ink, to: &row)
                }
            }
            let length = width * Int32(span)
            let underline = (flags >> 8) & 7
            if underline != 0 {
                let ink = under.map(Self.pixel) ?? ink
                let y = Int32(atlas.metrics.underline)
                func dash(_ from: Int32, _ to: Int32, up: Int32 = 0) {
                    row.lines.append(Box(x: x + from, y: y - up, width: min(to, length) - from, height: line, color: ink))
                }
                switch underline {
                case 2:
                    dash(0, length)
                    dash(0, length, up: 2 * line)
                case 3:
                    // A wave, in steps of a quarter of a cell.
                    let step = max(1, (width + 2) / 4)
                    for index in 0..<(length + step - 1) / step { dash(index * step, (index + 1) * step, up: index % 2 == 0 ? 0 : line) }
                case 4, 5:
                    let step = max(1, underline == 4 ? line : width / 3)
                    for from in stride(from: 0, to: length, by: Int(step * 2)) { dash(from, from + step) }
                default: dash(0, length)
                }
            }
            if flags & 1 << 6 != 0 { row.lines.append(Box(x: x, y: height / 2, width: length, height: line, color: ink)) }
            if flags & 1 << 7 != 0 { row.lines.append(Box(x: x, y: 0, width: length, height: line, color: ink)) }
        }
    }

    private func add(_ entry: GlyphAtlas.Entry, x: Int32, _ color: Pixel, to row: inout Row) {
        guard entry.width > 0 else { return }
        row.glyphs.append(
            Glyph(
                x: x + Int32(entry.left), y: Int32(entry.top), offset: entry.offset, width: entry.width, height: entry.height, color: color,
                isColor: entry.isColor))
        if entry.top < 0 { row.reachesUp = true }
        if Int(entry.top) + Int(entry.height) > atlas.metrics.height { row.reachesDown = true }
    }

    /// The first eight colors are the bright ones for bold text, as before.
    private func color(_ color: GhosttyStyleColor, brighter: Bool) -> UInt32? {
        switch UInt32(color.tag) {
        case GHOSTTY_STYLE_COLOR_PALETTE.rawValue:
            let index = Int(color.value.palette)
            return palette[brighter && index < 8 ? index + 8 : index]
        case GHOSTTY_STYLE_COLOR_RGB.rawValue: return Self.value(color.value.rgb)
        default: return nil
        }
    }

    private static func between(_ a: UInt32, _ b: UInt32) -> UInt32 { ((a & 0xFEFEFE) >> 1) + ((b & 0xFEFEFE) >> 1) }

    private static func cluster(_ cells: GhosttyRenderStateRowCells) -> String {
        var scalars = [UInt32](repeating: 0, count: 32)
        let count = scalars.withUnsafeMutableBufferPointer { room in
            var buffer = GhosttyCodepointBuffer(ptr: room.baseAddress, cap: room.count, len: 0)
            ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF, &buffer)
            return min(buffer.len, room.count)
        }
        var text = String.UnicodeScalarView()
        for value in scalars.prefix(count) { if let scalar = Unicode.Scalar(value) { text.append(scalar) } }
        return String(text)
    }

    /// Halves, eighths and quarters of a cell, drawn as boxes: from a font
    /// they leave hairlines between one cell and the next.
    private func addBlock(_ scalar: UInt32, x: Int32, _ color: Pixel, to row: inout Row) -> Bool {
        guard (0x2580...0x259F).contains(scalar), !(0x2591...0x2593).contains(scalar) else { return false }
        let width = Float(atlas.metrics.width), height = Float(atlas.metrics.height)
        func box(_ left: Float, _ upper: Float, _ right: Float, _ lower: Float) {
            let left = Int32((left * width).rounded()), upper = Int32((upper * height).rounded())
            let right = Int32((right * width).rounded()), lower = Int32((lower * height).rounded())
            row.lines.append(Box(x: x + left, y: upper, width: right - left, height: lower - upper, color: color))
        }
        switch scalar {
        case 0x2580: box(0, 0, 1, 0.5)
        case 0x2581...0x2588: box(0, 1 - Float(scalar - 0x2580) / 8, 1, 1)
        case 0x2589...0x258F: box(0, 0, Float(0x2590 - scalar) / 8, 1)
        case 0x2590: box(0.5, 0, 1, 1)
        case 0x2594: box(0, 0, 1, 0.125)
        case 0x2595: box(0.875, 0, 1, 1)
        default:
            // Which quarters: upper left, upper right, lower left, lower right.
            let quarters: [UInt8] = [0b0010, 0b0001, 0b1000, 0b1011, 0b1001, 0b1110, 0b1101, 0b0100, 0b0110, 0b0111]
            let these = quarters[Int(scalar - 0x2596)]
            if these & 0b1000 != 0 { box(0, 0, 0.5, 0.5) }
            if these & 0b0100 != 0 { box(0.5, 0, 1, 0.5) }
            if these & 0b0010 != 0 { box(0, 0.5, 0.5, 1) }
            if these & 0b0001 != 0 { box(0.5, 0.5, 1, 1) }
        }
        return true
    }

    private func takeCursor(_ engine: TerminalEngine) {
        var its = GhosttyRenderStateCursor()
        its.size = MemoryLayout<GhosttyRenderStateCursor>.size
        ghostty_render_state_get(engine.renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR, &its)
        cursor = Cursor()
        cursor.isShown = its.visible && its.viewport_has_value
        guard its.viewport_has_value else { return }
        cursor.column = max(0, Int(its.viewport_x) - (its.wide_tail ? 1 : 0))
        cursor.row = Int(its.viewport_y)
        cursor.blinks = its.blinking
        cursor.style = its.visual_style
        cursor.color = colors.cursor_has_value ? Self.value(colors.cursor) : foreground
        // What is under it, drawn again over a block.
        var iterator = engine.rowIterator, cells = engine.rowCells
        ghostty_render_state_get(engine.renderState, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &iterator)
        while ghostty_render_state_row_iterator_next(iterator) {
            var y: Int32 = 0
            ghostty_render_state_row_get(iterator, GHOSTTY_RENDER_STATE_ROW_DATA_VIEWPORT_Y, &y)
            guard Int(y) == cursor.row else { continue }
            ghostty_render_state_row_get(iterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &cells)
            guard ghostty_render_state_row_cells_select(cells, UInt16(cursor.column)) == GHOSTTY_SUCCESS else { return }
            var raw: GhosttyCell = 0, wide = GHOSTTY_CELL_WIDE_NARROW, style = GhosttyStyle()
            ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw)
            ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide)
            ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style)
            cursor.columns = wide == GHOSTTY_CELL_WIDE_WIDE ? 2 : 1
            cursor.text = Self.cluster(cells)
            cursor.glyphStyle = GlyphAtlas.Style(rawValue: UInt8(style.flags & 3))
            return
        }
    }

    // MARK: Drawing

    /// How many characters are drawn, for the tests.
    var glyphCount: Int { rows.dropFirst().reduce(0) { $0 + $1.glyphs.count } }

    /// Draws what changed and gives back all there is to show, over the
    /// background; nil while what is to be drawn into is still on screen.
    /// - Parameters:
    ///   - composing: What an input method is composing, shown at the cursor.
    ///   - shift: How far the rows are moved down: less than a row.
    func draw(width: Int, height: Int, composing: String, shift: Int) -> [Placed]? {
        self.shift = shift
        // Made first: it may add characters to those that are kept.
        let overlay = makeComposing(composing)
        // Then what the rows are made of may be gone: made again next time.
        guard atlas.generation == drawnGeneration else { return nil }
        if stripBackground != background {
            stripBackground = background
            forgetStrips()
        }
        let rowHeight = atlas.metrics.height, perStrip = Self.rowsOfAStrip, overlaid = overlay == nil ? -1 : cursor.row + 1
        // The rows any of which is in sight; `rows` begins with one above.
        let first = shift > 0 ? 0 : 1, last = min(rows.count - 1, (height - shift + rowHeight - 1) / rowHeight)
        guard first <= last else { return [] }
        func strip(of index: Int) -> Int { Int((Double(top - 1 + index) / Double(perStrip)).rounded(.down)) }

        struct Change {
            var id: Int, indices: Range<Int>, marks: [UInt64?], needed: Int, surface: IOSurface
        }
        var changes: [Change] = [], empty: [Int] = []
        let ids = strip(of: first)...strip(of: last)
        for id in ids {
            // Of the strip's rows, in `rows`: not all of them may be known.
            let start = id * perStrip - (top - 1), indices = start..<start + perStrip
            let marks = indices.map { rows.indices.contains($0) ? mark(of: $0, overlay: $0 == overlaid ? overlay : nil) : nil }
            guard zip(indices, marks).contains(where: { $0 >= first && $0 <= last && $1 != 0 }) else {
                empty.append(id)
                continue
            }
            var right = overlay.map { indices.contains(overlaid) ? $0.right : 0 } ?? 0
            for index in max(0, start - 1)..<max(0, min(rows.count, indices.upperBound + 1)) { right = max(right, rows[index].right) }
            let step = Self.widthStep
            var wide = max(step, (right + step - 1) / step * step)
            // One that is on show stays as wide as it is, and becomes twice as
            // wide when that is too little: making one takes longer than
            // drawing in it, and a line that is typed grows with every key.
            let needed = min(width, wide)
            if !isNarrowing, let shown = strips[id]?.surface.width { wide = wide <= shown ? shown : max(wide, 2 * shown) }
            wide = min(width, wide)
            // The one on show will do, unless it was cut off by a narrower view.
            if let shown = strips[id], isNarrowing ? shown.surface.width == wide : shown.surface.width >= wide,
                zip(indices, zip(marks, shown.marks)).allSatisfy({ $0 < first || $0 > last || $1.0 == $1.1 })
            {
                continue
            }
            guard let surface = room(width: wide, height: perStrip * rowHeight, atMost: ids.count + 2) else {
                spare += changes.map(\.surface)
                return nil
            }
            changes.append(Change(id: id, indices: indices, marks: marks, needed: needed, surface: surface))
        }
        for change in changes { draw(change.indices, into: change.surface, overlay, at: overlaid) }
        for (id, strip) in strips where !ids.contains(id) || empty.contains(id) {
            spare.append(strip.surface)
            strips[id] = nil
        }
        for change in changes {
            if let old = strips[change.id] { spare.append(old.surface) }
            strips[change.id] = Strip(surface: change.surface, marks: change.marks, needed: change.needed)
        }
        isNarrowing = false
        return ids.compactMap { id in strips[id].map { Placed(id: id, y: (id * perStrip - top) * rowHeight + shift, surface: $0.surface) } }
    }

    /// Memory to draw a strip into that is not on screen any more, or new.
    private func room(width: Int, height: Int, atMost most: Int) -> IOSurface? {
        if let index = spare.firstIndex(where: { $0.width == width && $0.height == height && !$0.isInUse }) { return spare.remove(at: index) }
        if spare.count >= most {
            // Of a size that is no longer asked for.
            guard let index = spare.firstIndex(where: { $0.width != width || $0.height != height }) else { return nil }
            spare.remove(at: index)
        }
        return Self.surface(width: width, height: height)
    }

    /// What a row looks like, with what reaches into it from those beside it.
    private func mark(of index: Int, overlay: Row?) -> UInt64 {
        let above = index > 0 && rows[index - 1].reachesDown ? rows[index - 1].mark : 0
        let below = index + 1 < rows.count && rows[index + 1].reachesUp ? rows[index + 1].mark : 0
        let own = rows[index].mark, over = overlay?.mark ?? 0
        if above | below | over == 0 { return own }
        var mark = Mark()
        for part in [own, above, below, over] { mark.add(part) }
        return max(1, mark.value)
    }

    private func draw(_ indices: Range<Int>, into surface: IOSurface, _ overlay: Row?, at overlaid: Int) {
        let rowHeight = atlas.metrics.height
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        let stride = surface.bytesPerRow / 4, height = surface.height
        let pixels = surface.baseAddress.bindMemory(to: UInt32.self, capacity: stride * height)
        var canvas = Canvas(pixels: pixels, stride: stride, width: surface.width, bottom: height)
        canvas.fill(Self.pixel(background), x: 0, y: 0, width: canvas.width, height: height)
        atlas.pixels.withUnsafeBufferPointer { ink in
            for (place, index) in indices.enumerated() where rows.indices.contains(index) {
                let y = place * rowHeight, row = rows[index]
                canvas.top = y
                canvas.bottom = y + rowHeight
                for box in row.backgrounds { canvas.draw(box, dy: y) }
                if let ink = ink.baseAddress {
                    for glyph in row.glyphs { canvas.draw(glyph, dy: y, from: ink) }
                    if index > 0, rows[index - 1].reachesDown { for glyph in rows[index - 1].glyphs { canvas.draw(glyph, dy: y - rowHeight, from: ink) } }
                    if index + 1 < rows.count, rows[index + 1].reachesUp {
                        for glyph in rows[index + 1].glyphs { canvas.draw(glyph, dy: y + rowHeight, from: ink) }
                    }
                }
                for line in row.lines { canvas.draw(line, dy: y) }
                guard let overlay, index == overlaid else { continue }
                for box in overlay.backgrounds { canvas.draw(box, dy: y) }
                if let ink = ink.baseAddress { for glyph in overlay.glyphs { canvas.draw(glyph, dy: y, from: ink) } }
                for line in overlay.lines { canvas.draw(line, dy: y) }
            }
        }
    }

    /// Whether what is being composed is underlined: where an input method
    /// offers a choice of what the text becomes, as for Japanese and Chinese.
    /// Vietnamese has none, and a line under each word as it is typed only
    /// disturbs (the owner's report, 2026-12-27).
    var underlinesComposing = true

    /// What is being composed, over the row the cursor is in.
    private func makeComposing(_ composing: String) -> Row? {
        isComposing = !composing.isEmpty
        guard !composing.isEmpty else { return nil }
        let metrics = atlas.metrics, width = Int32(metrics.width), height = Int32(metrics.height), line = Int32(max(metrics.line, Int(atlas.scale)))
        var row = Row()
        let start = Int32(cursor.column) * width
        var x = start
        for character in composing {
            let span = Self.columns(of: character)
            row.backgrounds.append(Box(x: x, y: 0, width: width * Int32(span), height: height, color: Self.pixel(background)))
            add(atlas.entry(for: String(character), style: [], columns: span), x: x, Self.pixel(foreground), to: &row)
            x += width * Int32(span)
        }
        row.lines = [Box(x: x, y: 0, width: line, height: height, color: Self.pixel(cursor.color))]
        if underlinesComposing {
            row.lines.append(Box(x: start, y: Int32(metrics.underline), width: x - start, height: line, color: Self.pixel(foreground)))
        }
        row.finish()
        return row
    }

    /// The cursor's own picture, laid over the terminal's: it blinks and
    /// moves without a row being drawn. Nil where none is shown.
    func cursorPicture(isFocused: Bool) -> CGImage? {
        guard cursor.isShown, !isComposing else { return nil }
        let metrics = atlas.metrics, line = max(metrics.line, Int(atlas.scale)), width = metrics.width * cursor.columns, height = metrics.height
        let ink = Self.pixel(cursor.color)
        var letter = Row()
        if isFocused, cursor.style == GHOSTTY_CURSOR_STYLE_BLOCK, let first = cursor.text.unicodeScalars.first, first.value > 0x20 {
            add(atlas.entry(for: cursor.text, style: cursor.glyphStyle, columns: cursor.columns), x: 0, Self.pixel(background), to: &letter)
        }
        var pixels = [UInt32](repeating: 0, count: width * height)
        return pixels.withUnsafeMutableBufferPointer { buffer -> CGImage? in
            let canvas = Canvas(pixels: buffer.baseAddress!, stride: width, width: width, bottom: height)
            switch cursor.style {
            case _ where !isFocused || cursor.style == GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW:
                canvas.fill(ink, x: 0, y: 0, width: width, height: line)
                canvas.fill(ink, x: 0, y: height - line, width: width, height: line)
                canvas.fill(ink, x: 0, y: 0, width: line, height: height)
                canvas.fill(ink, x: width - line, y: 0, width: line, height: height)
            case GHOSTTY_CURSOR_STYLE_BAR: canvas.fill(ink, x: 0, y: 0, width: line, height: height)
            case GHOSTTY_CURSOR_STYLE_UNDERLINE: canvas.fill(ink, x: 0, y: height - line, width: width, height: line)
            default:
                canvas.fill(ink, x: 0, y: 0, width: width, height: height)
                atlas.pixels.withUnsafeBufferPointer { for glyph in letter.glyphs { canvas.draw(glyph, dy: 0, from: $0.baseAddress!) } }
            }
            return CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
        }
    }

    /// The columns a character being composed takes, near enough: the
    /// terminal itself says it of what is written.
    private static func columns(of character: Character) -> Int {
        guard let scalar = character.unicodeScalars.first else { return 1 }
        if WideGlyphs.shared.isWide(scalar) { return 2 }
        return scalar.properties.isEmojiPresentation ? 2 : 1
    }

    /// Where the cursor is, in pixels from the top left.
    var cursorFrame: CGRect {
        CGRect(
            x: cursor.column * atlas.metrics.width, y: cursor.row * atlas.metrics.height + shift, width: atlas.metrics.width * cursor.columns,
            height: atlas.metrics.height)
    }
}
#endif

#if os(macOS)
import AgentTermProtocol
import Foundation
import GhosttyVt

/// The terminal emulator behind `ScreenMirror`: libghostty-vt, the part of
/// Ghostty that turns a program's output into a screen, behind the few calls
/// the host needs. It has no window and draws nothing.
///
/// Not safe to use from two threads at once: every call, reading too, is
/// made on the queue of the session it belongs to.
final class ScreenEmulator {
    private let terminal: GhosttyTerminal
    private(set) var size: TermSize
    private let scrollback: Int
    private var narrowest = Int.max

    /// The most kept of a sequence that has begun and not ended, which a copy
    /// of the emulator needs (`primaryScreen`).
    private static let continuationLimit = 1024 * 1024
    /// The bytes of a page, and of a cell. A row takes one cell's more.
    private static let page = 512 * 1024, cell = 8

    init(size: TermSize, scrollback: Int) {
        var made: GhosttyTerminal?
        let result = ghostty_terminal_new(nil, &made, Self.cells(size.cols), Self.cells(size.rows))
        guard result == GHOSTTY_SUCCESS, let made else { fatalError("libghostty-vt made no terminal: \(result.rawValue)") }
        terminal = made
        self.size = size
        self.scrollback = scrollback
        // Lines are what is counted. The limit in bytes it also has, one
        // page unless told otherwise, is lifted.
        limitLines(cols: size.cols)
        set(GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, Int.max)
        set(GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, Self.continuationLimit)
        // An emoji of several characters (a flag, a skin tone) takes the
        // columns of one, as in the clients' emulator.
        set(GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, GhosttyTerminalModeConfig(mode: 2027, value: true))
        // Images are not sent to a client that attaches, so none are kept.
        set(GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, UInt64(0))
    }

    private init(copy: GhosttyTerminal, of original: ScreenEmulator) {
        terminal = copy
        size = original.size
        scrollback = original.scrollback
    }

    deinit { ghostty_terminal_free(terminal) }

    func feed(_ data: Data) {
        data.withUnsafeBytes { ghostty_terminal_vt_write(terminal, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
    }

    func resize(_ size: TermSize) {
        // Before it: narrower, the lines take more rows at once.
        limitLines(cols: size.cols)
        guard ghostty_terminal_resize(terminal, Self.cells(size.cols), Self.cells(size.rows), 0, 0) == GHOSTTY_SUCCESS else { return }
        self.size = size
    }

    /// Past its limit the library drops the oldest lines a whole page of
    /// memory at a time, and is left with fewer than the limit. So it is told
    /// a page more. A page has more rows the narrower they are, and is not
    /// made smaller when they get wider, so the narrowest there was counts.
    private func limitLines(cols: Int) {
        narrowest = min(narrowest, max(1, cols))
        let rowsOfAPage = Self.page / (Self.cell * (narrowest + 1)) + 1
        set(GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, scrollback + rowsOfAPage)
    }

    // MARK: What it holds

    /// Whether a full screen program's screen is in front of the session's own.
    var isAlternate: Bool { value(GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, GHOSTTY_TERMINAL_SCREEN_PRIMARY) == GHOSTTY_TERMINAL_SCREEN_ALTERNATE }

    /// The lines above the screen in front.
    var linesAbove: Int { value(GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, 0) }

    /// What the program asked for of the Kitty keyboard protocol.
    var keyboardFlags: UInt8 { value(GHOSTTY_TERMINAL_DATA_KITTY_KEYBOARD_FLAGS, 0) }

    /// Whether a private mode is on, by its number.
    func isOn(_ mode: UInt16) -> Bool {
        // The number of a private mode is the library's own value for it.
        value(GHOSTTY_TERMINAL_DATA_MODE, GhosttyTerminalModeConfig(mode: mode, value: false)).value
    }

    /// The bytes of memory its lines take.
    var memory: Int {
        var usage = GhosttyTerminalMemoryUsage()
        usage.size = MemoryLayout<GhosttyTerminalMemoryUsage>.size
        usage = value(GHOSTTY_TERMINAL_DATA_MEMORY_USAGE, usage)
        return Int(usage.primary_resident_bytes + usage.alternate_resident_bytes)
    }

    /// Packs the lines above the screen. What it holds is the same; a line
    /// is unpacked when it is read.
    func compress() {
        var outcome = GHOSTTY_TERMINAL_COMPRESSION_RESULT_COMPLETE
        _ = ghostty_terminal_compress(terminal, GHOSTTY_TERMINAL_COMPRESSION_MODE_FULL, &outcome)
    }

    /// The session's own screen while a full screen program's is in front of
    /// it, as it will be once the program leaves: a copy, since the library
    /// only reads the screen in front. Nil when it cannot be copied, in the
    /// middle of a sequence longer than is kept.
    func primaryScreen(leavingBy mode: Int) -> ScreenEmulator? {
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_snapshot_encode_alloc(terminal, nil, &bytes, &count) == GHOSTTY_SUCCESS else { return nil }
        defer { ghostty_free(nil, bytes, count) }
        var decoder: GhosttySnapshotDecoder?
        guard ghostty_snapshot_decoder_new_buf(nil, &decoder, bytes, count) == GHOSTTY_SUCCESS else { return nil }
        defer { ghostty_snapshot_decoder_free(decoder) }
        var copied: GhosttyTerminal?
        guard ghostty_snapshot_decoder_decode(decoder, &copied) == GHOSTTY_SUCCESS, let copied else { return nil }
        let copy = ScreenEmulator(copy: copied, of: self)
        copy.feed(Data("\u{1b}[?\(mode)l".utf8))
        return copy.isAlternate ? nil : copy
    }

    // MARK: Written out

    /// The screen in front as terminal output, with at most this many of the
    /// lines above it; then the margins, when asked for, and the cursor.
    func output(linesAbove: Int, margins: Bool) -> Data {
        let above = self.linesAbove
        let first = max(0, above - linesAbove), last = above + size.rows - 1
        guard let formatter = Formatter(terminal, GHOSTTY_FORMATTER_FORMAT_VT) else { return Data() }
        // A line that takes several rows stays one line for the client,
        // which wraps it again. Not where it was changed after it wrapped
        // and does not run on from row to row any more: the library would
        // leave such a row out, and all below it would be a row too high.
        formatter.set(GHOSTTY_FORMATTER_OPT_UNWRAP, true)
        formatter.set(GHOSTTY_FORMATTER_OPT_EXTRAS, GhosttyFormatterExtras(0))
        var out = Data()
        var start = first
        for row in brokenWraps(from: first, to: last) {
            guard let rows = rows(from: start, to: row) else { return out }
            formatter.write(rows, to: &out)
            out += Data("\r\n".utf8)
            start = row + 1
        }
        guard let rows = rows(from: start, to: last) else { return out }
        // The library's names for these are macros Swift does not see.
        let scrollingRegion = GhosttyFormatterExtras(1 << 2), cursor = GhosttyFormatterExtras(1 << 6)
        formatter.set(GHOSTTY_FORMATTER_OPT_EXTRAS, margins ? scrollingRegion | cursor : cursor)
        formatter.write(rows, to: &out)
        return out
    }

    /// The rows of the screen in front as plain text.
    var text: String {
        let above = linesAbove
        guard let formatter = Formatter(terminal, GHOSTTY_FORMATTER_FORMAT_PLAIN), let rows = rows(from: above, to: above + size.rows - 1) else { return "" }
        var out = Data()
        formatter.write(rows, to: &out)
        return String(decoding: out, as: UTF8.self)
    }

    /// The rows that are marked as going on in the next one, or the next one
    /// as going on from them, and do not: a program went back and changed one.
    private func brokenWraps(from first: Int, to last: Int) -> [Int] {
        var broken: [Int] = []
        var below = cell(0, last)
        for row in stride(from: last - 1, through: first, by: -1) {
            let start = cell(0, row)
            defer { below = start }
            guard let start, let below else { continue }
            let wraps = flag(start, GHOSTTY_ROW_DATA_WRAP), continues = flag(below, GHOSTTY_ROW_DATA_WRAP_CONTINUATION)
            guard wraps || continues else { continue }
            var end = start
            end.x = UInt16(size.cols - 1)
            let runsOn = width(end) == GHOSTTY_CELL_WIDE_SPACER_HEAD ? width(below) == GHOSTTY_CELL_WIDE_WIDE : hasText(end) && hasText(below)
            if !wraps || !continues || !runsOn { broken.append(row) }
        }
        return broken.reversed()
    }

    private func flag(_ cell: GhosttyGridRef, _ data: GhosttyRowData) -> Bool {
        var cell = cell, row = GhosttyRow(), result = false
        guard ghostty_grid_ref_row(&cell, &row) == GHOSTTY_SUCCESS else { return false }
        return ghostty_row_get(row, data, &result) == GHOSTTY_SUCCESS && result
    }

    private func hasText(_ reference: GhosttyGridRef) -> Bool {
        // The second column of a wide character holds none itself.
        width(reference) == GHOSTTY_CELL_WIDE_SPACER_TAIL || cell(reference, GHOSTTY_CELL_DATA_HAS_TEXT, false)
    }

    /// What a column is of a wide character. One that did not fit any more at
    /// the end of a row leaves the last column empty, as its "head".
    private func width(_ reference: GhosttyGridRef) -> GhosttyCellWide { cell(reference, GHOSTTY_CELL_DATA_WIDE, GHOSTTY_CELL_WIDE_NARROW) }

    private func cell<Value>(_ reference: GhosttyGridRef, _ data: GhosttyCellData, _ value: Value) -> Value {
        var reference = reference, cell = GhosttyCell(), result = value
        guard ghostty_grid_ref_cell(&reference, &cell) == GHOSTTY_SUCCESS else { return value }
        return withUnsafeMutablePointer(to: &result) { ghostty_cell_get(cell, data, $0) == GHOSTTY_SUCCESS } ? result : value
    }

    private func rows(from first: Int, to last: Int) -> GhosttySelection? {
        guard let start = cell(0, first), var end = cell(size.cols - 1, last) else { return nil }
        // Ending on the column a wide character left empty, the library
        // would take the first character of the next row too.
        if width(end) == GHOSTTY_CELL_WIDE_SPACER_HEAD { end.x -= 1 }
        var selection = GhosttySelection()
        selection.start = start
        selection.end = end
        return selection
    }

    /// The cell at a column and a row, counted from the first line kept.
    private func cell(_ column: Int, _ row: Int) -> GhosttyGridRef? {
        var point = GhosttyPoint()
        point.tag = GHOSTTY_POINT_TAG_SCREEN
        point.value.coordinate = GhosttyPointCoordinate(x: UInt16(column), y: UInt32(row))
        var found = GhosttyGridRef()
        return ghostty_terminal_grid_ref(terminal, point, &found) == GHOSTTY_SUCCESS ? found : nil
    }

    // MARK: The library's options and data

    private func set<Value>(_ option: GhosttyTerminalOption, _ value: Value) {
        withUnsafePointer(to: value) { _ = ghostty_terminal_set(terminal, option, $0) }
    }

    /// `value` has to be of the type the library's header gives for `data`.
    private func value<Value>(_ data: GhosttyTerminalData, _ value: Value) -> Value {
        var result = value
        return withUnsafeMutablePointer(to: &result) { ghostty_terminal_get(terminal, data, $0) == GHOSTTY_SUCCESS } ? result : value
    }

    private static func cells(_ count: Int) -> UInt16 { UInt16(clamping: max(1, count)) }
}

/// Writes rows of a terminal out, as terminal output or as plain text.
private struct Formatter: ~Copyable {
    private let formatter: GhosttyFormatter

    init?(_ terminal: GhosttyTerminal, _ format: GhosttyFormatterFormat) {
        var made: GhosttyFormatter?
        guard ghostty_formatter_terminal_new(nil, &made, terminal) == GHOSTTY_SUCCESS, let made else { return nil }
        formatter = made
        set(GHOSTTY_FORMATTER_OPT_EMIT, format)
        // Spaces a program wrote, and empty rows, are part of the screen.
        set(GHOSTTY_FORMATTER_OPT_TRIM, false)
    }

    deinit { ghostty_formatter_free(formatter) }

    func set<Value>(_ option: GhosttyFormatterOption, _ value: Value) {
        withUnsafePointer(to: value) { _ = ghostty_formatter_set(formatter, option, $0) }
    }

    func write(_ rows: GhosttySelection, to out: inout Data) {
        set(GHOSTTY_FORMATTER_OPT_SELECTION, rows)
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_formatter_format_alloc(formatter, nil, &bytes, &count) == GHOSTTY_SUCCESS, let bytes else { return }
        out.append(bytes, count: count)
        ghostty_free(nil, bytes, count)
    }
}
#endif

#if os(macOS)
import AgentTermProtocol
import Foundation
import GhosttyVt

/// The Mac's terminal emulator: libghostty-vt, the part of Ghostty that turns
/// a program's output into a screen, with what a view needs beside it: keys,
/// the mouse, selecting, finding and links. It draws nothing.
///
/// Only used on the main thread, which it hardly holds up: it takes in some
/// 500 MB of output a second.
@MainActor
final class TerminalEngine {
    let terminal: GhosttyTerminal
    let renderState: GhosttyRenderState
    let rowIterator: GhosttyRenderStateRowIterator
    let rowCells: GhosttyRenderStateRowCells
    private let keyEncoder: GhosttyKeyEncoder
    private let keyEvent: GhosttyKeyEvent
    private let mouseEncoder: GhosttyMouseEncoder
    private let mouseEvent: GhosttyMouseEvent
    private let gesture: GhosttySelectionGesture
    private let press: GhosttySelectionGestureEvent
    private let release: GhosttySelectionGestureEvent
    private let drag: GhosttySelectionGestureEvent
    private let tick: GhosttySelectionGestureEvent
    private var search: GhosttySearch?

    private(set) var size: TermSize
    /// Where the grid sits in the view, in the pixels positions are given in.
    var geometry = Geometry()

    struct Geometry: Equatable {
        var cellWidth = 1, cellHeight = 1, padding = 0, width = 1, height = 1
    }

    /// What the emulator answers the program: which terminal it is, where
    /// the cursor is.
    var onAnswer: ((Data) -> Void)?
    /// A program puts text on the clipboard (OSC 52).
    var onCopy: ((String) -> Void)?
    /// A program draws a frame in steps and asks that the screen stays as it
    /// is until it is done (mode 2026). Called as it begins, with the
    /// screen still as it was.
    private(set) var isHeld = false
    var onHold: (() -> Void)?

    init(size: TermSize, scrollback: Int) {
        func made<T>(_ what: String, _ make: (UnsafeMutablePointer<T?>) -> GhosttyResult) -> T {
            var value: T?
            let result = make(&value)
            guard result == GHOSTTY_SUCCESS, let value else { fatalError("libghostty-vt made no \(what): \(result.rawValue)") }
            return value
        }
        func event(_ type: GhosttySelectionGestureEventType) -> GhosttySelectionGestureEvent {
            made("gesture event") { ghostty_selection_gesture_event_new(nil, $0, type) }
        }
        self.size = size
        terminal = made("terminal") { ghostty_terminal_new(nil, $0, Self.cells(size.cols), Self.cells(size.rows)) }
        renderState = made("render state") { ghostty_render_state_new(nil, $0) }
        rowIterator = made("row iterator") { ghostty_render_state_row_iterator_new(nil, $0) }
        rowCells = made("row cells") { ghostty_render_state_row_cells_new(nil, $0) }
        keyEncoder = made("key encoder") { ghostty_key_encoder_new(nil, $0) }
        keyEvent = made("key event") { ghostty_key_event_new(nil, $0) }
        mouseEncoder = made("mouse encoder") { ghostty_mouse_encoder_new(nil, $0) }
        mouseEvent = made("mouse event") { ghostty_mouse_event_new(nil, $0) }
        gesture = made("gesture") { ghostty_selection_gesture_new(nil, $0) }
        press = event(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_PRESS)
        release = event(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_RELEASE)
        drag = event(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_DRAG)
        tick = event(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_AUTOSCROLL_TICK)

        set(GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, Int.max)
        keepLines(scrollback)
        // An emoji of several characters takes the columns of one, as on the host.
        set(GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, GhosttyTerminalModeConfig(mode: 2027, value: true))
        set(GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, UInt64(0))
        listen()
    }

    isolated deinit {
        if let search { ghostty_search_free(search) }
        ghostty_selection_gesture_free(gesture, terminal)
        for event in [press, release, drag, tick] { ghostty_selection_gesture_event_free(event) }
        ghostty_mouse_event_free(mouseEvent)
        ghostty_mouse_encoder_free(mouseEncoder)
        ghostty_key_event_free(keyEvent)
        ghostty_key_encoder_free(keyEncoder)
        ghostty_render_state_row_cells_free(rowCells)
        ghostty_render_state_row_iterator_free(rowIterator)
        ghostty_render_state_free(renderState)
        ghostty_terminal_free(terminal)
    }

    /// The calls back into this object. They come while output is taken in,
    /// so on the main thread, and never once the terminal is freed.
    private func listen() {
        let answer: GhosttyTerminalWritePtyFn = { _, pointer, bytes, count in
            guard let pointer, let bytes else { return }
            let data = Data(bytes: bytes, count: count)
            nonisolated(unsafe) let raw = pointer
            MainActor.assumeIsolated { Unmanaged<TerminalEngine>.fromOpaque(raw).takeUnretainedValue().onAnswer?(data) }
        }
        let hold: GhosttyTerminalRenderHoldFn = { _, pointer, held in
            guard let pointer else { return }
            nonisolated(unsafe) let raw = pointer
            MainActor.assumeIsolated { Unmanaged<TerminalEngine>.fromOpaque(raw).takeUnretainedValue().hold(held) }
        }
        let copy: GhosttyTerminalClipboardWriteFn = { _, pointer, write in
            guard let pointer, let write else { return }
            let request = write.pointee
            var text: String?
            for index in 0..<request.contents_len {
                guard let content = request.contents?[index] else { continue }
                let mime = TerminalEngine.string(content.mime)
                guard mime.isEmpty || mime.hasPrefix("text/plain") else { continue }
                text = TerminalEngine.string(content.data)
                break
            }
            var reply = GhosttyClipboardWriteReply()
            reply.size = MemoryLayout<GhosttyClipboardWriteReply>.size
            reply.result = text == nil ? GHOSTTY_CLIPBOARD_WRITE_RESULT_DENIED : GHOSTTY_CLIPBOARD_WRITE_RESULT_SUCCESS
            request.reply?(write, &reply)
            guard let text else { return }
            nonisolated(unsafe) let raw = pointer
            MainActor.assumeIsolated { Unmanaged<TerminalEngine>.fromOpaque(raw).takeUnretainedValue().onCopy?(text) }
        }
        // These options take the pointer itself, not a pointer to it.
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_USERDATA, Unmanaged.passUnretained(self).toOpaque())
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(answer, to: UnsafeRawPointer.self))
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_RENDER_HOLD, unsafeBitCast(hold, to: UnsafeRawPointer.self))
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CLIPBOARD_WRITE, unsafeBitCast(copy, to: UnsafeRawPointer.self))
    }

    private func hold(_ held: Bool) {
        isHeld = held
        if held { onHold?() }
    }

    /// Waits no longer for a program that never says it is done.
    func endHold() {
        set(GHOSTTY_TERMINAL_OPT_MODE, GhosttyTerminalModeConfig(mode: 2026, value: false))
        isHeld = false
    }

    nonisolated static func string(_ value: GhosttyString) -> String {
        guard let pointer = value.ptr, value.len > 0 else { return "" }
        return String(decoding: UnsafeBufferPointer(start: pointer, count: value.len), as: UTF8.self)
    }

    private static func cells(_ count: Int) -> UInt16 { UInt16(clamping: max(1, count)) }

    // MARK: Output, size, looks

    func feed(_ data: Data) {
        let wasAlternate = isAlternate
        data.withUnsafeBytes { ghostty_terminal_vt_write(terminal, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        if !isAlternate {
            linesOnMain = linesAbove
        } else if !wasAlternate {
            // What came before the other screen can no longer be asked for:
            // no fewer than there are.
            linesOnMain += data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
        }
    }

    /// The lines above the session's own screen, also while a program has
    /// the other one.
    private(set) var linesOnMain = 0

    func resize(_ size: TermSize) {
        // Before it: narrower, the lines take more rows at once.
        limitLines(cols: size.cols)
        let result = ghostty_terminal_resize(
            terminal, Self.cells(size.cols), Self.cells(size.rows), UInt32(geometry.cellWidth), UInt32(geometry.cellHeight))
        if result == GHOSTTY_SUCCESS { self.size = size }
    }

    /// Keeps at least this many lines above the screen, and at most a page
    /// of memory more.
    func keepLines(_ count: Int) {
        scrollback = count
        limitLines(cols: size.cols)
        if !isAlternate { linesOnMain = linesAbove }
    }

    private var scrollback = 0
    private var narrowest = Int.max
    /// The bytes of a page, and of a cell. A row takes one cell's more.
    private static let page = 512 * 1024, cell = 8

    /// Past its limit the library drops the oldest lines a whole page at a
    /// time, and is left with fewer than the limit: it is told a page more,
    /// as the host's is.
    private func limitLines(cols: Int) {
        narrowest = min(narrowest, max(1, cols))
        set(GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, scrollback + Self.page / (Self.cell * (narrowest + 1)) + 1)
    }

    struct Colors {
        var foreground, background, cursor: UInt32
        var palette: [UInt32]
    }

    func setColors(_ colors: Colors) {
        set(GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, Self.rgb(colors.foreground))
        set(GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, Self.rgb(colors.background))
        set(GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, Self.rgb(colors.cursor))
        var palette = [GhosttyColorRgb](repeating: GhosttyColorRgb(), count: 256)
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_COLOR_PALETTE_DEFAULT, &palette)
        for (index, color) in colors.palette.enumerated() { palette[index] = Self.rgb(color) }
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, palette)
    }

    private static func rgb(_ value: UInt32) -> GhosttyColorRgb {
        GhosttyColorRgb(r: UInt8(value >> 16 & 0xFF), g: UInt8(value >> 8 & 0xFF), b: UInt8(value & 0xFF))
    }

    func setCursor(_ cursor: TerminalCursor, blinks: Bool) {
        let style: GhosttyCursorStyle
        switch cursor {
        case .block: style = GHOSTTY_CURSOR_STYLE_BLOCK
        case .underline: style = GHOSTTY_CURSOR_STYLE_UNDERLINE
        case .bar: style = GHOSTTY_CURSOR_STYLE_BAR
        }
        set(GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_STYLE, style)
        set(GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_BLINK, blinks)
    }

    /// Packs the lines above the screen, for a terminal that is quiet.
    func compress() {
        var outcome = GHOSTTY_TERMINAL_COMPRESSION_RESULT_COMPLETE
        _ = ghostty_terminal_compress(terminal, GHOSTTY_TERMINAL_COMPRESSION_MODE_FULL, &outcome)
    }

    // MARK: What it holds

    var isAlternate: Bool { value(GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, GHOSTTY_TERMINAL_SCREEN_PRIMARY) == GHOSTTY_TERMINAL_SCREEN_ALTERNATE }
    var linesAbove: Int { value(GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, 0) }
    var tracksMouse: Bool { value(GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, false) }
    var pastesInBrackets: Bool { isOn(2004) }

    func isOn(_ mode: UInt16) -> Bool {
        value(GHOSTTY_TERMINAL_DATA_MODE, GhosttyTerminalModeConfig(mode: mode, value: false)).value
    }

    /// The first row in sight, of all the rows there are.
    var scrollbar: (total: Int, offset: Int, length: Int) {
        let bar = value(GHOSTTY_TERMINAL_DATA_SCROLLBAR, GhosttyTerminalScrollbar())
        return (Int(bar.total), Int(bar.offset), Int(bar.len))
    }

    func scroll(by rows: Int) { scroll(GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA) { $0.delta = rows } }
    func scroll(toRow row: Int) { scroll(GHOSTTY_TERMINAL_SCROLL_VIEWPORT_ROW) { $0.row = max(0, row) } }
    func scrollToBottom() { scroll(GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM) { $0.delta = 0 } }

    private func scroll(_ tag: GhosttyTerminalScrollViewportTag, _ fill: (inout GhosttyTerminalScrollViewportValue) -> Void) {
        var behavior = GhosttyTerminalScrollViewport()
        behavior.tag = tag
        fill(&behavior.value)
        ghostty_terminal_scroll_viewport(terminal, behavior)
    }

    private func value<Value>(_ data: GhosttyTerminalData, _ fallback: Value) -> Value {
        var value = fallback
        return ghostty_terminal_get(terminal, data, &value) == GHOSTTY_SUCCESS ? value : fallback
    }

    private func set<Value>(_ option: GhosttyTerminalOption, _ value: Value) {
        var value = value
        let result = ghostty_terminal_set(terminal, option, &value)
        assert(result == GHOSTTY_SUCCESS, "libghostty-vt refused option \(option.rawValue)")
    }

    // MARK: Keys

    struct Key {
        var code: GhosttyKey
        var action = GHOSTTY_KEY_ACTION_PRESS
        var mods: GhosttyMods = 0
        /// Those that went into the text.
        var consumed: GhosttyMods = 0
        var text = ""
        var unshifted: UInt32 = 0
    }

    /// The bytes a key sends, as the program asked for them: cursor keys,
    /// keypad, Kitty's keyboard protocol. Empty for one it is not to get.
    func encode(_ key: Key, optionIsAlt: Bool = true) -> Data {
        ghostty_key_encoder_set_from_terminal(keyEncoder, terminal)
        var option = optionIsAlt ? GHOSTTY_OPTION_AS_ALT_TRUE : GHOSTTY_OPTION_AS_ALT_FALSE
        ghostty_key_encoder_set(keyEncoder, GHOSTTY_KEY_ENCODER_OPT_MACOS_OPTION_AS_ALT, &option)
        ghostty_key_event_set_action(keyEvent, key.action)
        ghostty_key_event_set_key(keyEvent, key.code)
        ghostty_key_event_set_mods(keyEvent, key.mods)
        ghostty_key_event_set_consumed_mods(keyEvent, key.consumed)
        ghostty_key_event_set_composing(keyEvent, false)
        ghostty_key_event_set_unshifted_codepoint(keyEvent, key.unshifted)
        let text = Array(key.text.utf8)
        return text.withUnsafeBufferPointer { text in
            // Borrowed by the event: taken from it again before it goes.
            ghostty_key_event_set_utf8(keyEvent, GhosttyString(ptr: text.baseAddress, len: text.count))
            defer { ghostty_key_event_set_utf8(keyEvent, GhosttyString(ptr: nil, len: 0)) }
            return Self.bytes { ghostty_key_encoder_encode(keyEncoder, keyEvent, $0, $1, $2) }
        }
    }

    /// Calls an encoder with room enough, and again with more if it was not.
    private static func bytes(_ encode: (UnsafeMutablePointer<UInt8>?, Int, UnsafeMutablePointer<Int>) -> GhosttyResult) -> Data {
        var room = 128
        while true {
            var buffer = [UInt8](repeating: 0, count: room)
            var written = 0
            let result = encode(&buffer, room, &written)
            if result == GHOSTTY_SUCCESS { return Data(buffer.prefix(written)) }
            guard result == GHOSTTY_OUT_OF_SPACE, written > room else { return Data() }
            room = written
        }
    }

    // MARK: The mouse

    enum Button { case left, right, middle, wheelUp, wheelDown }

    /// What a program that asked for the mouse is sent of it.
    func encodeMouse(_ action: GhosttyMouseAction, _ button: Button?, isHeld: Bool, mods: GhosttyMods, at point: CGPoint) -> Data {
        ghostty_mouse_encoder_set_from_terminal(mouseEncoder, terminal)
        var size = GhosttyMouseEncoderSize()
        size.size = MemoryLayout<GhosttyMouseEncoderSize>.size
        size.screen_width = UInt32(max(1, geometry.width))
        size.screen_height = UInt32(max(1, geometry.height))
        size.cell_width = UInt32(max(1, geometry.cellWidth))
        size.cell_height = UInt32(max(1, geometry.cellHeight))
        size.padding_left = UInt32(geometry.padding)
        size.padding_right = UInt32(geometry.padding)
        size.padding_top = UInt32(geometry.padding)
        size.padding_bottom = UInt32(geometry.padding)
        ghostty_mouse_encoder_set(mouseEncoder, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size)
        var held = isHeld
        ghostty_mouse_encoder_set(mouseEncoder, GHOSTTY_MOUSE_ENCODER_OPT_ANY_BUTTON_PRESSED, &held)
        ghostty_mouse_event_set_action(mouseEvent, action)
        switch button {
        case .left: ghostty_mouse_event_set_button(mouseEvent, GHOSTTY_MOUSE_BUTTON_LEFT)
        case .right: ghostty_mouse_event_set_button(mouseEvent, GHOSTTY_MOUSE_BUTTON_RIGHT)
        case .middle: ghostty_mouse_event_set_button(mouseEvent, GHOSTTY_MOUSE_BUTTON_MIDDLE)
        case .wheelUp: ghostty_mouse_event_set_button(mouseEvent, GHOSTTY_MOUSE_BUTTON_FOUR)
        case .wheelDown: ghostty_mouse_event_set_button(mouseEvent, GHOSTTY_MOUSE_BUTTON_FIVE)
        case nil: ghostty_mouse_event_clear_button(mouseEvent)
        }
        ghostty_mouse_event_set_mods(mouseEvent, mods)
        ghostty_mouse_event_set_position(mouseEvent, GhosttyMousePosition(x: Float(point.x), y: Float(point.y)))
        return Self.bytes { ghostty_mouse_encoder_encode(mouseEncoder, mouseEvent, $0, $1, $2) }
    }

    // MARK: Selecting

    private func gridRef(at point: CGPoint) -> GhosttyGridRef? {
        let cell = cell(at: point)
        return gridRef(column: cell.column, row: cell.row)
    }

    private func gridRef(column: Int, row: Int) -> GhosttyGridRef? {
        var place = GhosttyPoint()
        place.tag = GHOSTTY_POINT_TAG_VIEWPORT
        place.value.coordinate = GhosttyPointCoordinate(x: UInt16(clamping: column), y: UInt32(clamping: row))
        var ref = GhosttyGridRef()
        return ghostty_terminal_grid_ref(terminal, place, &ref) == GHOSTTY_SUCCESS ? ref : nil
    }

    /// The cell in sight under a position, the nearest for one outside.
    func cell(at point: CGPoint) -> (column: Int, row: Int) {
        let column = Int(((point.x - Double(geometry.padding)) / Double(max(1, geometry.cellWidth))).rounded(.down))
        let row = Int(((point.y - Double(geometry.padding)) / Double(max(1, geometry.cellHeight))).rounded(.down))
        return (min(max(0, column), size.cols - 1), min(max(0, row), size.rows - 1))
    }

    private func set<Value>(_ event: GhosttySelectionGestureEvent, _ option: GhosttySelectionGestureEventOption, _ value: Value) {
        var value = value
        let result = ghostty_selection_gesture_event_set(event, option, &value)
        assert(result == GHOSTTY_SUCCESS, "libghostty-vt refused gesture option \(option.rawValue)")
    }

    private var gestureGeometry: GhosttySelectionGestureGeometry {
        GhosttySelectionGestureGeometry(
            columns: UInt32(size.cols), cell_width: UInt32(max(1, geometry.cellWidth)), padding_left: UInt32(geometry.padding),
            screen_height: UInt32(max(1, geometry.height)))
    }

    /// The left button went down: a second time in the same place selects a
    /// word, a third a line; once only takes away what was selected.
    func beginSelecting(at point: CGPoint, time: TimeInterval, repeatWithin interval: TimeInterval, distance: Double) {
        guard let ref = gridRef(at: point) else { return }
        set(press, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, ref)
        set(press, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, GhosttySurfacePosition(x: point.x, y: point.y))
        set(press, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_TIME_NS, UInt64(time * 1e9))
        set(press, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REPEAT_INTERVAL_NS, UInt64(interval * 1e9))
        set(press, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REPEAT_DISTANCE, distance)
        select(by: press, orNothing: true)
    }

    func dragSelection(to point: CGPoint, isBlock: Bool) {
        guard let ref = gridRef(at: point) else { return }
        set(drag, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, ref)
        set(drag, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, GhosttySurfacePosition(x: point.x, y: point.y))
        set(drag, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_GEOMETRY, gestureGeometry)
        set(drag, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_RECTANGLE, isBlock)
        select(by: drag, orNothing: false)
    }

    func endSelecting(at point: CGPoint) {
        if let ref = gridRef(at: point) { set(release, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, ref) }
        ghostty_selection_gesture_event(gesture, terminal, release, nil)
    }

    /// Whether a drag is held past the top or the bottom: then `scrollOn`
    /// is called again and again.
    var isDraggedPastAnEdge: Bool {
        var direction = GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE
        ghostty_selection_gesture_get(gesture, terminal, GHOSTTY_SELECTION_GESTURE_DATA_AUTOSCROLL, &direction)
        return direction != GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE
    }

    func scrollOn(at point: CGPoint, isBlock: Bool) {
        let cell = cell(at: point)
        set(tick, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_VIEWPORT, GhosttyPointCoordinate(x: UInt16(cell.column), y: UInt32(cell.row)))
        set(tick, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_GEOMETRY, gestureGeometry)
        set(tick, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, GhosttySurfacePosition(x: point.x, y: point.y))
        set(tick, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_RECTANGLE, isBlock)
        select(by: tick, orNothing: false)
    }

    private func select(by event: GhosttySelectionGestureEvent, orNothing: Bool) {
        var selection = GhosttySelection()
        if ghostty_selection_gesture_event(gesture, terminal, event, &selection) == GHOSTTY_SUCCESS {
            ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection)
        } else if orNothing {
            selectNothing()
        }
    }

    func selectNothing() { ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, nil) }

    func selectAll() {
        var selection = GhosttySelection()
        guard ghostty_terminal_select_all(terminal, &selection) == GHOSTTY_SUCCESS else { return }
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection)
    }

    private var selection: GhosttySelection? {
        var selection = GhosttySelection()
        return ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SELECTION, &selection) == GHOSTTY_SUCCESS ? selection : nil
    }

    var hasSelection: Bool { selection != nil }

    /// What is selected, as it is copied: a line that wrapped in one piece,
    /// without the blanks at its end.
    var selectedText: String? { selection.flatMap(text) }

    private func text(of selection: GhosttySelection) -> String? {
        var formatter: GhosttyFormatter?
        guard ghostty_formatter_terminal_new(nil, &formatter, terminal) == GHOSTTY_SUCCESS, let formatter else { return nil }
        defer { ghostty_formatter_free(formatter) }
        var yes = true, selection = selection
        ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &yes)
        ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_TRIM, &yes)
        ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection)
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_formatter_format_alloc(formatter, nil, &bytes, &count) == GHOSTTY_SUCCESS, let bytes else { return nil }
        defer { ghostty_free(nil, bytes, count) }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }

    // MARK: Links

    /// Characters that end an address written as plain text.
    private static let addressEnds = " \t\"'<>`|{}[]()│".unicodeScalars.map(\.value)
    /// What a sentence puts after one.
    private static let afterAddress = CharacterSet(charactersIn: ".,;:!?'\")]>")

    /// The web address under a position: one the program marked (OSC 8), or
    /// one written in the text.
    func link(at point: CGPoint) -> URL? {
        guard var ref = gridRef(at: point) else { return nil }
        let marked = Self.bytes { ghostty_grid_ref_hyperlink_uri(&ref, $0, $1, $2) }
        if !marked.isEmpty { return Self.webAddress(String(decoding: marked, as: UTF8.self)) }
        return Self.addressEnds.withUnsafeBufferPointer { ends in
            var options = GhosttyTerminalSelectWordOptions()
            options.size = MemoryLayout<GhosttyTerminalSelectWordOptions>.size
            options.ref = ref
            options.boundary_codepoints = ends.baseAddress
            options.boundary_codepoints_len = ends.count
            var word = GhosttySelection()
            guard ghostty_terminal_select_word(terminal, &options, &word) == GHOSTTY_SUCCESS, let text = text(of: word) else { return nil }
            let line = text.replacingOccurrences(of: "\n", with: "")
            guard let start = ["https://", "http://"].compactMap({ line.range(of: $0)?.lowerBound }).min() else { return nil }
            return Self.webAddress(String(line[start...]).trimmingCharacters(in: Self.afterAddress))
        }
    }

    private static func webAddress(_ text: String) -> URL? {
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false else { return nil }
        return url
    }

    // MARK: Finding

    /// Looks for a text in all the lines and selects the newest place it is
    /// in. How many places there are, and which is selected, the newest first.
    func find(_ text: String) -> (total: Int, index: Int?) {
        guard !text.isEmpty else {
            endFinding()
            return (0, nil)
        }
        if search == nil { ghostty_search_new(nil, &search, terminal) }
        let needle = Array(text.utf8)
        needle.withUnsafeBufferPointer {
            var value = GhosttyString(ptr: $0.baseAddress, len: $0.count)
            ghostty_search_set(search, GHOSTTY_SEARCH_OPT_NEEDLE, &value)
        }
        return findNext(older: true)
    }

    func findNext(older: Bool) -> (total: Int, index: Int?) {
        guard let search else { return (0, nil) }
        // It may have been written on since.
        ghostty_search_run(search)
        let moved = older ? ghostty_search_select_next(search) : ghostty_search_select_prev(search)
        var match = GhosttySelection()
        if moved == GHOSTTY_SUCCESS, ghostty_search_get(search, GHOSTTY_SEARCH_DATA_SELECTED_MATCH, &match) == GHOSTTY_SUCCESS {
            ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &match)
        } else {
            selectNothing()
        }
        var total = 0, index = 0
        ghostty_search_get(search, GHOSTTY_SEARCH_DATA_TOTAL_MATCHES, &total)
        let isOne = ghostty_search_get(search, GHOSTTY_SEARCH_DATA_SELECTED_INDEX, &index) == GHOSTTY_SUCCESS
        return (total, isOne ? index : nil)
    }

    func endFinding() {
        if let search { ghostty_search_free(search) }
        search = nil
    }
}
#endif

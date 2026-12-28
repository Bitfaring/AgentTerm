#if os(macOS)
import AgentTermProtocol
import AppKit
import Carbon.HIToolbox
import XCTest

@testable import AgentTermTerminal

/// TERM-1: the Mac's own terminal view. Its window is never shown and
/// nothing goes through the user's keyboard or clipboard.
@MainActor
final class MacTerminalViewTests: XCTestCase {
    private var view: FileTakingTerminalView!
    private var window: NSWindow!
    private var typed = Data()

    override func setUp() async throws {
        typed = Data()
        view = FileTakingTerminalView(font: .monospacedSystemFont(ofSize: 13, weight: .regular), scrollback: 1_000)
        view.onType = { [weak self] in self?.typed += $0 }
        view.onAnswer = { [weak self] in self?.typed += $0 }
        let size = view.size(of: TermSize(cols: 40, rows: 10))
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        view.frame = NSRect(origin: .zero, size: size)
        window.contentView?.addSubview(view)
        view.resize(to: TermSize(cols: 40, rows: 10))
    }

    override func tearDown() async throws {
        view.removeFromSuperview()
        view = nil
        window = nil
    }

    private func feed(_ text: String) { view.feed(Data(text.utf8)) }
    private var sent: String {
        defer { typed = Data() }
        return String(decoding: typed, as: UTF8.self)
    }

    private func key(_ code: Int, _ characters: String, _ flags: NSEvent.ModifierFlags = [], plain: String? = nil) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: plain ?? characters, isARepeat: false, keyCode: UInt16(code)))
    }

    private func mouse(_ type: NSEvent.EventType, column: Double, row: Double, _ flags: NSEvent.ModifierFlags = [], clicks: Int = 1, at time: Double)
        throws -> NSEvent
    {
        let cell = view.size(of: TermSize(cols: 1, rows: 1))
        let place = view.convert(NSPoint(x: column * cell.width, y: row * cell.height), to: nil)
        return try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type, location: place, modifierFlags: flags, timestamp: time, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: clicks, pressure: 1))
    }

    // MARK: Keys

    func testKeysSendWhatAProgramExpects() throws {
        view.keyDown(with: try key(kVK_Return, "\r"))
        XCTAssertEqual(sent, "\r")
        view.keyDown(with: try key(kVK_Delete, "\u{7f}"))
        XCTAssertEqual(sent, "\u{7f}")
        view.keyDown(with: try key(kVK_Tab, "\t"))
        XCTAssertEqual(sent, "\t")
        view.keyDown(with: try key(kVK_Escape, "\u{1b}"))
        XCTAssertEqual(sent, "\u{1b}")
        view.keyDown(with: try key(kVK_ANSI_C, "\u{3}", .control, plain: "c"))
        XCTAssertEqual(sent, "\u{3}")
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        view.keyDown(with: try key(kVK_UpArrow, up, [.function, .numericPad]))
        XCTAssertEqual(sent, "\u{1b}[A")
        // A program that asked for the other cursor keys gets those.
        feed("\u{1b}[?1h")
        view.keyDown(with: try key(kVK_UpArrow, up, [.function, .numericPad]))
        XCTAssertEqual(sent, "\u{1b}OA")
        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        view.keyDown(with: try key(kVK_LeftArrow, left, [.function, .numericPad, .option]))
        XCTAssertEqual(sent, "\u{1b}b")
        view.keyDown(with: try key(kVK_Tab, "\u{19}", .shift))
        XCTAssertEqual(sent, "\u{1b}[Z")
    }

    /// Shift Return is told apart by a program that asked for Kitty's keys.
    func testAProgramThatAsksGetsKittysKeys() throws {
        feed("\u{1b}[>1u")
        view.keyDown(with: try key(kVK_Return, "\r", .shift))
        XCTAssertEqual(sent, "\u{1b}[13;2u")
    }

    // MARK: Input methods

    /// As Telex types "việt": the word is marked while it is typed, and put
    /// in at its end.
    func testAWordBeingComposedIsSentOnlyWhenItIsDone() {
        let none = NSRange(location: NSNotFound, length: 0)
        for part in ["v", "vi", "vie", "viê", "viêt", "việt"] { view.setMarkedText(part, selectedRange: NSRange(location: part.utf16.count, length: 0), replacementRange: none) }
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertEqual(view.markedRange(), NSRange(location: 0, length: 4))
        XCTAssertEqual(sent, "")
        view.insertText("việt", replacementRange: none)
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(sent, "việt")
    }

    // MARK: The mouse

    func testDraggingSelectsAndADoubleClickAWord() throws {
        feed("hello brave world\r\nsecond line")
        view.mouseDown(with: try mouse(.leftMouseDown, column: 6.1, row: 0.5, at: 1))
        view.mouseDragged(with: try mouse(.leftMouseDragged, column: 10.9, row: 0.5, at: 1.1))
        view.mouseUp(with: try mouse(.leftMouseUp, column: 10.9, row: 0.5, at: 1.2))
        XCTAssertEqual(view.selectedText, "brave")
        view.mouseDown(with: try mouse(.leftMouseDown, column: 30, row: 5, at: 5))
        view.mouseUp(with: try mouse(.leftMouseUp, column: 30, row: 5, at: 5.1))
        XCTAssertNil(view.selectedText, "a click left the selection")
        for time in [10.0, 10.1] {
            view.mouseDown(with: try mouse(.leftMouseDown, column: 13.5, row: 0.5, at: time))
            view.mouseUp(with: try mouse(.leftMouseUp, column: 13.5, row: 0.5, at: time + 0.05))
        }
        XCTAssertEqual(view.selectedText, "world")
    }

    func testCommandClickOpensAnAddressAndNothingElse() throws {
        var opened: [String] = []
        view.onLink = { opened.append($0.absoluteString) }
        feed("see https://example.com/a?b=1, or\r\n\u{1b}]8;;https://example.org/\u{1b}\\here\u{1b}]8;;\u{1b}\\ \u{1b}]8;;file:///etc/hosts\u{1b}\\there\u{1b}]8;;\u{1b}\\")
        view.mouseDown(with: try mouse(.leftMouseDown, column: 8.5, row: 0.5, .command, at: 1))
        view.mouseDown(with: try mouse(.leftMouseDown, column: 1.5, row: 1.5, .command, at: 2))
        view.mouseDown(with: try mouse(.leftMouseDown, column: 6.5, row: 1.5, .command, at: 3))
        view.mouseDown(with: try mouse(.leftMouseDown, column: 1.5, row: 0.5, .command, at: 4))
        XCTAssertEqual(opened, ["https://example.com/a?b=1", "https://example.org/"])
    }

    func testAProgramThatAsksGetsTheMouse() throws {
        feed("\u{1b}[?1000h\u{1b}[?1006h")
        view.mouseDown(with: try mouse(.leftMouseDown, column: 3.5, row: 2.5, at: 1))
        view.mouseUp(with: try mouse(.leftMouseUp, column: 3.5, row: 2.5, at: 1.1))
        XCTAssertEqual(sent, "\u{1b}[<0;4;3M\u{1b}[<0;4;3m")
        // With Shift it is the user's.
        view.mouseDown(with: try mouse(.leftMouseDown, column: 3.5, row: 2.5, .shift, at: 5))
        view.mouseUp(with: try mouse(.leftMouseUp, column: 3.5, row: 2.5, .shift, at: 5.1))
        XCTAssertEqual(sent, "")
    }

    // MARK: Scrolling and finding

    func testScrolledUpItStaysWhileOutputComesAndTypingGoesBack() {
        feed((1...100).map { "line \($0)\r\n" }.joined())
        XCTAssertFalse(view.isScrolledUp)
        view.scroll(toRow: 20)
        XCTAssertTrue(view.isScrolledUp)
        feed("more\r\n")
        XCTAssertEqual(view.topRow(of: 0), 20, "output moved what is being read")
        view.sendTyped(Data("l".utf8))
        XCTAssertFalse(view.isScrolledUp, "typing did not go back to the prompt")
    }

    func testFindGoesFromTheNewestPlaceToEarlierOnes() {
        feed((1...100).map { "line \($0)\r\n" }.joined())
        XCTAssertEqual(view.engine.find("line 9").total, 11)
        XCTAssertEqual(view.selectedText, "line 9")
        XCTAssertEqual(view.engine.findNext(older: true).index, 1)
        XCTAssertEqual(view.engine.find("nothing like it").total, 0)
        XCTAssertNil(view.selectedText)
    }

    // MARK: What is drawn

    /// The pictures are drawn at two pixels a point whatever display the Mac
    /// has, CI's none, so their cells are not the view's own.
    private static let scale: CGFloat = 2
    private var drawnCell: CellMetrics { CellMetrics(font: GlyphAtlas.pixelFont(view.font, scale: Self.scale)) }

    /// Draws the screen and gives back its pixels, red green blue.
    private func picture(composing: String = "", shift: Int = 0, by given: TerminalRenderer? = nil) throws -> (
        width: Int, height: Int, pixel: (Int, Int) -> UInt32
    ) {
        let renderer = given ?? TerminalRenderer(font: view.font, scale: Self.scale)
        renderer.capture(view.engine)
        renderer.update(from: view.engine)
        let width = 40 * renderer.atlas.metrics.width, height = 10 * renderer.atlas.metrics.height
        let picture = try XCTUnwrap(renderer.draw(width: width, height: height, composing: composing, shift: shift))
        let stride = width
        var pixels = [UInt32](repeating: 0xFF00_0000 | renderer.background, count: stride * height)
        for strip in picture {
            let surface = strip.surface
            surface.lock(options: .readOnly, seed: nil)
            defer { surface.unlock(options: .readOnly, seed: nil) }
            let from = surface.baseAddress.assumingMemoryBound(to: UInt32.self)
            for y in 0..<surface.height where (0..<height).contains(strip.y + y) {
                for x in 0..<min(width, surface.width) { pixels[(strip.y + y) * stride + x] = from[y * surface.bytesPerRow / 4 + x] }
            }
        }
        if let folder = ProcessInfo.processInfo.environment["AGENTTERM_PICTURES"] {
            var copy = pixels
            let context = CGContext(
                data: &copy, width: width, height: height, bitsPerComponent: 8, bytesPerRow: stride * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            if let image = context?.makeImage() {
                let name = self.name.filter { $0.isLetter }
                try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/\(name).png"))
            }
        }
        return (width, height, { pixels[$1 * stride + $0] & 0xFFFFFF })
    }

    func testColorsAndBlocksAreDrawnWhereTheyBelong() throws {
        feed("\u{1b}[?25l\u{1b}[48;2;255;0;0m  \u{1b}[0m\u{1b}[38;2;0;255;0m█▄\u{1b}[0m")
        let picture = try picture()
        let cell = drawnCell
        XCTAssertEqual(picture.pixel(cell.width, cell.height / 2), 0xFF0000)
        XCTAssertEqual(picture.pixel(cell.width * 5 / 2, 1), 0x00FF00)
        XCTAssertEqual(picture.pixel(cell.width * 7 / 2, 1), 0x131419, "the upper half of a lower half block")
        XCTAssertEqual(picture.pixel(cell.width * 7 / 2, cell.height - 1), 0x00FF00)
        XCTAssertEqual(picture.pixel(cell.width * 9 / 2, cell.height / 2), 0x131419)
    }

    /// The sixteen colors programs name are those of the Mac's Terminal, as
    /// the iPhone has them: another table was taken once, whose blue could
    /// hardly be read on the terminal's background.
    func testTheSixteenColorsAreTheTerminalsOwn() throws {
        feed("\u{1b}[?25l" + (0..<16).map { "\u{1b}[\($0 < 8 ? 30 + $0 : 82 + $0)m█" }.joined())
        let picture = try picture(), cell = drawnCell
        let expected: [UInt32] = [
            0x000000, 0xC23621, 0x25BC24, 0xADAD27, 0x492EE1, 0xD338D3, 0x33BBC8, 0xCBCCCD, 0x818383, 0xFC391F, 0x31E722, 0xEAEC23, 0x5833FF, 0xF935F8,
            0x14F0F0, 0xE9EBEB,
        ]
        for (index, color) in expected.enumerated() {
            XCTAssertEqual(picture.pixel(cell.width * index + cell.width / 2, cell.height / 2), color, "color \(index)")
        }
    }

    /// Letters with marks, full-width characters, emoji, box lines and each
    /// kind of underline leave ink in their own cells.
    func testEveryKindOfTextLeavesInk() throws {
        let rows = ["Tiếng Việt Ấ Ộ Ữ", "日本語 한국어", "👍 🇻🇳 👩‍💻", "┌──┐ ├─┤", "\u{1b}[1mbold\u{1b}[0m \u{1b}[3mitalic\u{1b}[0m \u{1b}[4mline\u{1b}[0m \u{1b}[4:3mwave\u{1b}[0m \u{1b}[9mgone\u{1b}[0m"]
        feed("\u{1b}[?25l" + rows.joined(separator: "\r\n"))
        let picture = try picture()
        for row in rows.indices {
            let top = row * drawnCell.height
            var ink = 0
            for y in top..<top + drawnCell.height { for x in 0..<picture.width where picture.pixel(x, y) != 0x131419 { ink += 1 } }
            XCTAssertGreaterThan(ink, 300, "nothing was drawn of \(rows[row])")
        }
    }

    /// The cursor: full where the keyboard is, a frame where it is not.
    func testTheCursorShowsWhereTheKeyboardIs() throws {
        let renderer = TerminalRenderer(font: view.font, scale: Self.scale)
        feed("ab")
        _ = try picture(by: renderer)
        let cell = renderer.atlas.metrics
        XCTAssertEqual(renderer.cursorFrame, CGRect(x: 2 * cell.width, y: 0, width: cell.width, height: cell.height))
        func alpha(_ image: CGImage?) throws -> (corner: UInt8, middle: UInt8) {
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(image))
            func at(_ x: Int, _ y: Int) -> UInt8 { UInt8((bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) * 255) }
            return (at(0, 0), at(cell.width / 2, cell.height / 2))
        }
        let full = try alpha(renderer.cursorPicture(isFocused: true)), hollow = try alpha(renderer.cursorPicture(isFocused: false))
        XCTAssertEqual([full.corner, full.middle, hollow.corner, hollow.middle], [255, 255, 255, 0])
        feed("\u{1b}[?25l")
        _ = try picture(by: renderer)
        XCTAssertNil(renderer.cursorPicture(isFocused: true), "a hidden cursor is shown")
    }

    /// Only the rows that changed are drawn again: whatever is written, a
    /// picture drawn row by row is the one drawn whole.
    func testRowsDrawnAgainMakeTheSamePictureAsAllOfThem() throws {
        let renderer = TerminalRenderer(font: view.font, scale: Self.scale)
        let steps = [
            "first ẤỘ\r\nsecond gjpqy\r\nthird ẤỮ", "\u{1b}[2;1Hanother line\u{1b}[K", "\u{1b}[3;1Hplain    ", "\u{1b}[1;1H\u{1b}[41mred\u{1b}[0m",
            "\u{1b}[10;1H\r\nscrolled\r\nmore", "\u{1b}[4;1H┌──┐\r\n│日本│\r\n└──┘", "\u{1b}[2J",
        ]
        for step in steps {
            feed(step)
            let partly = try picture(by: renderer), whole = try picture()
            for y in 0..<whole.height {
                for x in 0..<whole.width where partly.pixel(x, y) != whole.pixel(x, y) { return XCTFail("other pixels at \(x), \(y) after \(step.debugDescription)") }
            }
        }
    }

    /// PERF-19: scrolled by whole rows and by parts of one, up and down, the
    /// strips that only moved and those drawn for it make the same picture
    /// as all of it drawn at once.
    func testScrollingMovesWhatIsDrawnAlready() throws {
        let renderer = TerminalRenderer(font: view.font, scale: Self.scale)
        feed((0..<60).map { "\u{1b}[3\($0 % 7 + 1)mline \($0) ẤỘgjpqy\u{1b}[0m" + ($0 % 5 == 0 ? "\r\n\r\n\r\n\r\n\r\n" : "\r\n") }.joined())
        for (row, shift) in [(90, 0), (90, 9), (89, 0), (88, 30), (70, 3), (71, 0), (20, 17), (21, 0), (0, 0), (1, 5), (1, 0), (95, 1)] {
            view.engine.scroll(toRow: row)
            let moved = try picture(shift: shift, by: renderer), whole = try picture(shift: shift)
            for y in 0..<whole.height {
                for x in 0..<whole.width where moved.pixel(x, y) != whole.pixel(x, y) { return XCTFail("other pixels at \(x), \(y) of row \(row), \(shift) lower") }
            }
        }
    }

    /// PERF-19: another picture is made a few times as a line grows, not every
    /// few letters: making one takes longer than drawing a key's echo.
    func testALineBeingTypedIsSeldomGivenAWiderPicture() throws {
        view.resize(to: TermSize(cols: 120, rows: 10))
        let renderer = TerminalRenderer(font: view.font, scale: Self.scale), cell = drawnCell
        feed("")
        var widths: [Int] = []
        for _ in 0..<100 {
            feed("a")
            renderer.capture(view.engine)
            renderer.update(from: view.engine)
            let strip = try XCTUnwrap(renderer.draw(width: 4000, height: 10 * cell.height, composing: "", shift: 0)?.first)
            if widths.last != strip.surface.width { widths.append(strip.surface.width) }
        }
        XCTAssertGreaterThanOrEqual(widths.last ?? 0, 99 * cell.width, "the end of the line is cut off")
        XCTAssertLessThanOrEqual(widths.count, 4, "\(widths)")

        // Quiet, it is as wide as the line only.
        XCTAssertTrue(renderer.rest(), "\(widths)")
        let quiet = try XCTUnwrap(renderer.draw(width: 4000, height: 10 * cell.height, composing: "", shift: 0)?.first).surface.width
        XCTAssertLessThan(quiet, widths.last ?? 0)
        XCTAssertGreaterThanOrEqual(quiet, 99 * cell.width, "the end of the line is cut off")
        XCTAssertFalse(renderer.rest(), "it would be drawn again and again")
    }

    /// PERF-19: what is empty takes no memory, what is short little of it,
    /// and what did not change is not drawn again.
    func testOnlyWhatIsWrittenAndWhatChangesIsDrawn() throws {
        let renderer = TerminalRenderer(font: view.font, scale: Self.scale), cell = drawnCell
        func strips(shift: Int = 0) throws -> [TerminalRenderer.Placed] {
            renderer.capture(view.engine)
            renderer.update(from: view.engine)
            return try XCTUnwrap(renderer.draw(width: 4000, height: 10 * cell.height, composing: "", shift: shift))
        }
        // The view draws its first frame by itself, and would take what is new
        // from the renderer here.
        feed("")
        XCTAssertTrue(try strips().isEmpty, "an empty screen has a picture")
        feed("$ \r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n$ ")
        let first = try strips()
        XCTAssertEqual(first.map(\.y), [0, 8 * cell.height], "not only the rows with something in them")
        XCTAssertLessThan(first[0].surface.width, 40 * cell.width, "a prompt is as wide as the terminal")
        feed("a")
        let second = try strips()
        XCTAssertTrue(second[0].surface === first[0].surface, "drawn again though nothing of it changed")
        XCTAssertFalse(second[1].surface === first[1].surface)
        feed("\r\n1\r\n2\r\n3\r\n4\r\n5\r\n6")
        view.engine.scroll(toRow: 0)
        let third = try strips()
        XCTAssertTrue(third[0].surface === first[0].surface, "drawn again though it was only scrolled")
        view.engine.scrollToBottom()
        feed("\u{1b}[2J")
        XCTAssertTrue(try strips().isEmpty)
    }

    /// What is being composed is drawn at the cursor and is gone after.
    func testWhatIsComposedIsDrawnAtTheCursor() throws {
        let renderer = TerminalRenderer(font: view.font, scale: Self.scale)
        feed("$ ")
        let before = try picture(by: renderer), during = try picture(composing: "việt", by: renderer), after = try picture(by: renderer)
        let cell = drawnCell
        func ink(_ picture: (width: Int, height: Int, pixel: (Int, Int) -> UInt32)) -> Int {
            var count = 0
            for y in 0..<cell.height { for x in 2 * cell.width..<6 * cell.width where picture.pixel(x, y) != 0x131419 { count += 1 } }
            return count
        }
        XCTAssertEqual(ink(before), 0)
        XCTAssertGreaterThan(ink(during), 300)
        XCTAssertEqual(ink(after), 0)
    }

    /// VN-4: a Vietnamese word being composed looks as it will once typed,
    /// with no line under it; Japanese keeps the line.
    func testAVietnameseWordBeingComposedIsNotUnderlined() throws {
        let renderer = TerminalRenderer(font: view.font, scale: Self.scale)
        feed("$ ")
        let cell = drawnCell
        func underlined() throws -> Bool {
            let picture = try picture(composing: "viet", by: renderer)
            return (2 * cell.width..<6 * cell.width).allSatisfy { picture.pixel($0, renderer.atlas.metrics.underline) != 0x131419 }
        }
        renderer.underlinesComposing = MacTerminalView.underlinesComposing(in: ["ja"])
        XCTAssertTrue(try underlined())
        renderer.underlinesComposing = MacTerminalView.underlinesComposing(in: ["vi"])
        XCTAssertFalse(try underlined())
    }

    /// Lines of a frame meet from one cell to the next.
    func testLinesMeetBetweenCells() throws {
        feed("\u{1b}[?25l╭──╮\r\n│  │\r\n├──┤\r\n╰──╯ ╔══╗ ┏━━┓\r\n     ╚══╝ ┗━━┛")
        let picture = try picture(), cell = drawnCell
        let middle = cell.height / 2, upright = cell.width / 2
        for x in cell.width..<3 * cell.width { XCTAssertEqual(picture.pixel(x, middle), 0xDBDEE6, "a gap at \(x)") }
        for y in cell.height..<3 * cell.height { XCTAssertEqual(picture.pixel(upright, y), 0xDBDEE6, "a gap at \(y)") }
    }

    /// A program that draws a frame in steps (mode 2026) is not seen halfway.
    func testAFrameIsNotSeenHalfway() throws {
        let renderer = TerminalRenderer(font: view.font, scale: Self.scale)
        feed("done")
        renderer.capture(view.engine)
        renderer.update(from: view.engine)
        view.engine.onHold = { [view] in renderer.capture(view!.engine) }
        feed("\u{1b}[2J\u{1b}[Hwhole\u{1b}[?2026h\u{1b}[2J\u{1b}[Hhal")
        XCTAssertTrue(view.engine.isHeld)
        renderer.update(from: view.engine)
        XCTAssertEqual(renderer.glyphCount, 5, "what is on screen is not the last whole frame")
        feed("f a frame\u{1b}[?2026l")
        XCTAssertFalse(view.engine.isHeld)
    }

    /// TERM-7 (#372): hidden with what it is in, as the terminals are while
    /// Settings are on show, it has no pictures; shown again, it draws what
    /// came meanwhile, with nothing more having to come.
    func testShownAgainItDrawsWhatCameWhileItWasHidden() throws {
        let around = try XCTUnwrap(view.superview)
        around.isHidden = true
        feed("while hidden")
        XCTAssertTrue(view.strips.isEmpty, "it draws where nobody sees it")
        around.isHidden = false
        XCTAssertFalse(view.strips.isEmpty, "what came is not drawn")
        around.isHidden = true
        XCTAssertTrue(view.strips.isEmpty, "its pictures are kept while it is hidden")
    }

    /// The grid that fits an area is the same before a terminal is there, on
    /// a display of one pixel a point and of two (#370).
    func testTheGridWorkedOutBeforehandIsTheViews() {
        var fits: TermSize?
        view.onFit = { fits = $0 }
        var grids: [TermSize?] = []
        for scale in [1, 2] as [CGFloat] {
            view.scale = scale
            // Another font and back: its cells are measured again.
            for size in [12, 13] as [CGFloat] { view.font = .monospacedSystemFont(ofSize: size, weight: .regular) }
            for area in [CGSize(width: 801, height: 503), CGSize(width: 1234.5, height: 777)] {
                view.frame = NSRect(origin: .zero, size: area)
                XCTAssertEqual(fits, TerminalMetrics.grid(for: area, fontSize: 13, scale: scale), "at \(scale)")
                grids.append(fits)
            }
        }
        XCTAssertNotEqual(grids.prefix(2), grids.suffix(2), "the two displays do not differ, and nothing is told by this")
    }
}
#endif

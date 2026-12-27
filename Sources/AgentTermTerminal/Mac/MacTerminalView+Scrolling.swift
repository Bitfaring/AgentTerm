#if os(macOS)
import AgentTermProtocol
import AppKit
import Carbon.HIToolbox
import GhosttyVt
import QuartzCore

/// Scrolling, and the knob that shows where.
extension MacTerminalView {
    public final var isScrolledUp: Bool {
        let bar = engine.scrollbar
        return bar.offset + bar.length < bar.total || shift > 0
    }

    /// The first row in sight, counted from the first line there is.
    final func topRow(of _: Int) -> Int { engine.scrollbar.offset }

    final var linesAbove: Int? { engine.linesOnMain }

    final var isOnOtherScreen: Bool { engine.isAlternate }

    public final func scroll(toRow row: Int) {
        engine.scroll(toRow: row)
        shift = 0
        scrolled()
    }

    public final func scrollToBottom() {
        guard isScrolledUp else { return }
        engine.scrollToBottom()
        shift = 0
        redraw()
    }

    func scrollPage(up: Bool) {
        engine.scroll(by: up ? -(grid.rows - 1) : grid.rows - 1)
        shift = 0
        scrolled()
    }

    /// Moves the lines by pixels: down, to earlier ones, for more than zero.
    func scroll(byPixels pixels: Int) {
        let height = metrics.height, bar = engine.scrollbar
        // From the first line's top, as if all lines were in one long picture.
        let last = (bar.total - bar.length) * height
        let place = min(max(0, bar.offset * height - shift - pixels), last)
        let row = (place + height - 1) / height
        if row != bar.offset { engine.scroll(toRow: row) }
        shift = row * height - place
        scrolled()
        if place == 0 { onTop?() }
    }

    func scrolled() {
        barShownUntil = CACurrentMediaTime() + Self.knobTime
        knobMoved = true
        redraw()
    }

    /// How long the knob is seen after the last scrolling.
    private static let knobTime = 1.25

    func placeKnob() {
        guard knobMoved || isDraggingKnob, let knob = knobFrame else { return }
        knobMoved = false
        let width: CGFloat = 6
        knobLayer.cornerRadius = width / 2
        knobLayer.frame = CGRect(x: bounds.width - width - 2, y: knob.top / scale, width: width, height: knob.height / scale)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.8, 1]
        fade.duration = Self.knobTime
        knobLayer.add(fade, forKey: "fade")
    }

    var knobFrame: (top: Double, height: Double)? {
        let bar = engine.scrollbar
        guard bar.total > bar.length, bar.length > 0 else { return nil }
        let all = Double(bounds.height * scale)
        let height = max(Double(24 * scale), all * Double(bar.length) / Double(bar.total))
        let place = (Double(bar.offset) - Double(shift) / Double(metrics.height)) / Double(bar.total - bar.length)
        return (place * (all - height), height)
    }

    public override func scrollWheel(with event: NSEvent) {
        let isPrecise = event.hasPreciseScrollingDeltas
        // A wheel that clicks gives lines, a trackpad points.
        let pixels = event.scrollingDeltaY * (isPrecise ? scale : CGFloat(metrics.height) * 3)
        guard pixels != 0 else { return }
        let mods = modifiers(event.modifierFlags)
        let toProgram = engine.tracksMouse && !event.modifierFlags.contains(.shift)
        guard toProgram || engine.isAlternate else { return scroll(byPixels: Int(pixels.rounded())) }
        // A program takes whole rows.
        scrollRemainder += Double(pixels) / Double(metrics.height)
        let rows = Int(scrollRemainder)
        scrollRemainder -= Double(rows)
        guard rows != 0 else { return }
        var bytes = Data()
        for _ in 0..<min(abs(rows), 100) {
            if toProgram {
                bytes += engine.encodeMouse(GHOSTTY_MOUSE_ACTION_PRESS, rows > 0 ? .wheelUp : .wheelDown, isHeld: false, mods: mods, at: place(of: event))
            } else if engine.isOn(1007) {
                bytes += engine.encode(TerminalEngine.Key(code: rows > 0 ? GHOSTTY_KEY_ARROW_UP : GHOSTTY_KEY_ARROW_DOWN))
            }
        }
        if !bytes.isEmpty { onType?(bytes) }
    }
}
#endif

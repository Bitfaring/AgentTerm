#if os(macOS)
import AgentTermProtocol
import AppKit
import Carbon.HIToolbox
import GhosttyVt
import QuartzCore

/// The mouse: selecting, links, and what the program is told of it.
extension MacTerminalView {
    /// Puts the strips where they are now. One that only moved stays as it is.
    func place(_ picture: [TerminalRenderer.Placed], on background: UInt32) {
        if background != backgroundShown {
            backgroundShown = background
            layer?.backgroundColor = CGColor(
                srgbRed: CGFloat(background >> 16 & 0xFF) / 255, green: CGFloat(background >> 8 & 0xFF) / 255, blue: CGFloat(background & 0xFF) / 255, alpha: 1)
        }
        var free = strips.filter { strip in !picture.contains { $0.id == strip.key } }
        for part in picture {
            let strip: CALayer
            if let known = strips[part.id] {
                strip = known
            } else if let (id, known) = free.popFirst() {
                strips[id] = nil
                strip = known
            } else {
                strip = CALayer()
                strip.anchorPoint = .zero
                strip.isOpaque = true
                strip.actions = Self.still
                textLayer.addSublayer(strip)
            }
            strips[part.id] = strip
            if strip.contents as AnyObject? !== part.surface {
                strip.contentsScale = scale
                strip.contents = part.surface
                strip.bounds = CGRect(x: 0, y: 0, width: CGFloat(part.surface.width) / scale, height: CGFloat(part.surface.height) / scale)
            }
            strip.position = CGPoint(x: 0, y: CGFloat(part.y) / scale)
        }
        for (id, strip) in free {
            strip.removeFromSuperlayer()
            strips[id] = nil
        }
    }

    /// In pixels from the top left of the grid.
    func place(of event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x * scale, y: point.y * scale - CGFloat(shift))
    }

    private func isForProgram(_ event: NSEvent) -> Bool { engine.tracksMouse && !event.modifierFlags.contains(.shift) }

    private func send(_ event: NSEvent, _ action: GhosttyMouseAction, _ button: TerminalEngine.Button?, isHeld: Bool) {
        let bytes = engine.encodeMouse(action, button, isHeld: isHeld, mods: modifiers(event.modifierFlags), at: place(of: event))
        if !bytes.isEmpty { onType?(bytes) }
    }

    enum Drag { case selecting, program, knob(from: Double) }

    var isDraggingKnob: Bool { if case .knob = dragging { true } else { false } }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = place(of: event)
        if event.modifierFlags.contains(.command), let url = engine.link(at: point) {
            onLink?(url)
            return
        }
        if let bar = knobFrame, CACurrentMediaTime() < barShownUntil, point.x > (bounds.width - 12) * scale {
            let y = point.y + CGFloat(shift)
            if y >= bar.top, y <= bar.top + bar.height {
                dragging = .knob(from: y - bar.top)
                return
            }
        }
        if isForProgram(event) {
            dragging = .program
            return send(event, GHOSTTY_MOUSE_ACTION_PRESS, .left, isHeld: true)
        }
        dragging = .selecting
        engine.beginSelecting(at: point, time: event.timestamp, repeatWithin: NSEvent.doubleClickInterval, distance: 4 * scale)
        redraw()
    }

    public override func mouseDragged(with event: NSEvent) {
        switch dragging {
        case .program: send(event, GHOSTTY_MOUSE_ACTION_MOTION, .left, isHeld: true)
        case .knob(let from):
            guard let bar = knobFrame else { return }
            let room = Double(bounds.height * scale) - bar.height
            guard room > 0 else { return }
            let lines = engine.scrollbar
            let share = min(max(0, (place(of: event).y + CGFloat(shift) - from) / room), 1)
            scroll(toRow: Int((share * Double(lines.total - lines.length)).rounded()))
        case .selecting:
            dragPlace = place(of: event)
            dragsBlock = event.modifierFlags.contains(.option)
            engine.dragSelection(to: dragPlace, isBlock: dragsBlock)
            updateAutoscroll()
            redraw()
        case nil: break
        }
    }

    public override func mouseUp(with event: NSEvent) {
        autoscroll?.invalidate()
        autoscroll = nil
        switch dragging {
        case .program: send(event, GHOSTTY_MOUSE_ACTION_RELEASE, .left, isHeld: false)
        case .selecting: engine.endSelecting(at: place(of: event))
        case .knob, nil: break
        }
        dragging = nil
        redraw()
    }

    /// Goes on while a drag is held past the top or the bottom.
    private func updateAutoscroll() {
        guard engine.isDraggedPastAnEdge else {
            autoscroll?.invalidate()
            autoscroll = nil
            return
        }
        guard autoscroll == nil else { return }
        let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.engine.scrollOn(at: self.dragPlace, isBlock: self.dragsBlock)
                self.updateAutoscroll()
                self.scrolled()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoscroll = timer
    }

    public override func rightMouseDown(with event: NSEvent) {
        if isForProgram(event) { send(event, GHOSTTY_MOUSE_ACTION_PRESS, .right, isHeld: true) } else { super.rightMouseDown(with: event) }
    }

    public override func rightMouseUp(with event: NSEvent) {
        if isForProgram(event) { send(event, GHOSTTY_MOUSE_ACTION_RELEASE, .right, isHeld: false) } else { super.rightMouseUp(with: event) }
    }

    public override func otherMouseDown(with event: NSEvent) {
        if isForProgram(event) { send(event, GHOSTTY_MOUSE_ACTION_PRESS, .middle, isHeld: true) }
    }

    public override func otherMouseUp(with event: NSEvent) {
        if isForProgram(event) { send(event, GHOSTTY_MOUSE_ACTION_RELEASE, .middle, isHeld: false) }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .cursorUpdate], owner: self))
    }

    public override func mouseMoved(with event: NSEvent) {
        updatePointer(event)
        // Only a program that follows every move (mode 1003).
        if engine.isOn(1003), isForProgram(event) { send(event, GHOSTTY_MOUSE_ACTION_MOTION, nil, isHeld: false) }
    }

    public override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        updatePointer(event)
    }

    public override func cursorUpdate(with event: NSEvent) { updatePointer(event) }

    /// A hand over what ⌘-click opens.
    private func updatePointer(_ event: NSEvent) {
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(point) else { return }
        let place = CGPoint(x: point.x * scale, y: point.y * scale - CGFloat(shift))
        if event.modifierFlags.contains(.command), engine.link(at: place) != nil {
            NSCursor.pointingHand.set()
        } else if engine.tracksMouse {
            NSCursor.arrow.set()
        } else {
            NSCursor.iBeam.set()
        }
    }
}
#endif

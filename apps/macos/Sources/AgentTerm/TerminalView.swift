import AppKit
import CAtFFI
import QuartzCore

/// Carries a session's events from its threads to the main thread, at most one hop per frame.
final class SessionEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var isPending = false
    private var titleChanged = false
    private var exited = false
    private var driverChanged = false
    /// When the first output of the pending batch was read, for the measurement hooks.
    private var firstOutputTime: CFTimeInterval = 0
    /// Read and written on the main thread only.
    weak var view: TerminalView?

    func post(_ event: UInt32) {
        lock.lock()
        let wasPending = isPending
        isPending = true
        if !wasPending, Perf.isEnabled { firstOutputTime = CACurrentMediaTime() }
        if event == AT_EVENT_TITLE_CHANGED { titleChanged = true }
        if event == AT_EVENT_EXITED { exited = true }
        if event == AT_EVENT_DRIVER_CHANGED { driverChanged = true }
        lock.unlock()
        if !wasPending {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.deliver() } }
        }
    }

    /// Gives the events to `view` from now on, with any that came before it existed.
    @MainActor func attach(_ view: TerminalView) {
        self.view = view
        post(UInt32(AT_EVENT_CHANGED))
    }

    @MainActor private func deliver() {
        lock.lock()
        isPending = false
        // Before a view exists (a prestarted session) a title or an exit waits for it.
        if view == nil {
            lock.unlock()
            return
        }
        let title = titleChanged
        let exit = exited
        let driver = driverChanged
        let outputTime = firstOutputTime
        titleChanged = false
        exited = false
        driverChanged = false
        lock.unlock()
        if Perf.isEnabled { Perf.shared.sessionOutput(at: outputTime) }
        view?.sessionChanged(titleChanged: title, exited: exit, driverChanged: driver)
    }
}

private let onSessionEvent: AtEventFn = { userdata, event in
    guard let userdata else { return }
    Unmanaged<SessionEvents>.fromOpaque(userdata).takeUnretainedValue().post(event)
}

/// A session started on a thread of its own, handed to the first view that asks.
final class PrestartedSession: @unchecked Sendable {
    let events = SessionEvents()
    private var session: OpaquePointer?
    private let done = DispatchSemaphore(value: 0)

    init(scrollbackBytes: Int) {
        let thread = Thread { [self] in
            let userdata = Unmanaged.passRetained(events).toOpaque()
            session = at_session_new(80, 24, nil, scrollbackBytes, onSessionEvent, userdata)
            if session == nil { Unmanaged<SessionEvents>.fromOpaque(userdata).release() }
            done.signal()
        }
        thread.stackSize = 256 * 1024
        // The shell and the session's threads take this thread's priority: a lower one than the
        // main thread's made every echo slower (key to screen, median 3 ms became 6 to 7 ms).
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Waits for the session, which by the time a window exists is long started.
    func take() -> (session: OpaquePointer, events: SessionEvents)? {
        done.wait()
        guard let session else { return nil }
        return (session, events)
    }
}

/// Colours used when a program asks for none.
struct TerminalColors {
    var foreground: UInt32
    var background: UInt32
    var cursor: UInt32

    @MainActor static func current(for view: NSView) -> TerminalColors {
        matching(Settings.shared.nsAppearance ?? view.effectiveAppearance)
    }

    static func matching(_ appearance: NSAppearance) -> TerminalColors {
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return TerminalColors(foreground: 0xE5E5E5, background: 0x1E1E1E, cursor: 0xA6A6A6)
        }
        return TerminalColors(foreground: 0x000000, background: 0xFFFFFF, cursor: 0x7F7F7F)
    }
}

/// One terminal: its session, its Metal layer, keyboard and input-method handling.
@MainActor
final class TerminalView: NSView, @preconcurrency NSTextInputClient, CALayerDelegate {
    var onTitleChange: ((String) -> Void)?
    /// The cell size changed (font or screen): the window updates its resize increments.
    var onCellSizeChange: (() -> Void)?
    var onExit: (() -> Void)?

    private var session: OpaquePointer?
    /// The view of the session through its connection: the service on this Mac, or another
    /// computer. Selection, find, links and the mouse are still the in-process session's and do
    /// nothing here until they go through the protocol too.
    private var remoteView: OpaquePointer?
    private(set) var remoteConnection: RemoteConnection?
    var isRemote: Bool { remoteView != nil }
    private let events: SessionEvents
    private var renderer: TerminalRenderer
    private var displayLinkHandle: CADisplayLink?
    private var needsRedraw = true
    /// When the last frame was committed, to draw output at once unless frames are already coming
    /// at the display's rate.
    private var lastDrawTime: CFTimeInterval = 0
    /// The session's content changed since the last frame drawn (the window may have been hidden).
    private var hasUndrawnContent = false
    /// Whether a frame was ever drawn: the first is drawn as soon as the window is ordered in,
    /// before the window server reports it visible (about 25 ms later), so it shows with content.
    private var hasDrawn = false
    private var font = Settings.shared.font
    private var settingsObserver: NSObjectProtocol?
    private var grid = (cols: 0, rows: 0)
    private var scrollRemainder: CGFloat = 0
    private var findBar: FindBar?
    /// Repeats while a selection drag is held past the top or bottom edge.
    private var autoscrollTimer: Timer?
    private var lastDragPoint = CGPoint.zero
    private var dragIsRectangle = false

    private var markedText = ""
    /// Text the input method committed during the current `keyDown`, or nil outside one.
    private var keyText: [String]?
    /// The input method passed the current key on as a command (Return, an arrow...): it did not
    /// use the key itself, so the terminal still gets it.
    private var keyPassedOn = false

    /// Exists only while the window is visible: dropping it gives its drawables back, which is
    /// most of what a hidden tab would otherwise keep (DESIGN section 12: 0.5 MiB a hidden tab).
    private var metalLayer: CAMetalLayer?
    private var occlusionObserver: NSObjectProtocol?

    /// The first window's session, started before AppKit is (see `prestartSession`).
    private static var prestarted: PrestartedSession?

    /// Starts the first window's shell at once, on another thread, so starting it and the shell's
    /// own startup run while AppKit starts (tens of milliseconds each) instead of after it: the
    /// prompt is ready when the window first draws.
    static func prestartSession() {
        prestarted = PrestartedSession(scrollbackBytes: Settings.shared.scrollbackMegabytes * 1_000_000)
    }

    /// A terminal of a session here, or, with `remote`, of a session on another computer.
    init(cwd: String?, remote: (connection: RemoteConnection, session: UInt64)? = nil) {
        Perf.mark("renderer-start")
        renderer = TerminalRenderer(font: font, scale: NSScreen.main?.backingScaleFactor ?? 2)
        Perf.mark("renderer-done")
        if remote != nil {
            events = SessionEvents()
        } else if cwd == nil, let prestarted = TerminalView.prestarted?.take() {
            TerminalView.prestarted = nil
            events = prestarted.events
            session = prestarted.session
        } else {
            events = SessionEvents()
        }
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        if let remote {
            remoteConnection = remote.connection
            let userdata = Unmanaged.passRetained(events).toOpaque()
            remoteView = remote.connection.makeView(
                session: remote.session, cols: 80, rows: 24, onEvent: onSessionEvent, userdata: userdata)
            if remoteView == nil { Unmanaged.passUnretained(events).release() }
        } else if session == nil {
            let userdata = Unmanaged.passRetained(events).toOpaque()
            let scrollback = Settings.shared.scrollbackMegabytes * 1_000_000
            session = cwd.withOptionalCString { at_session_new(80, 24, $0, scrollback, onSessionEvent, userdata) }
            if session == nil {
                Unmanaged<SessionEvents>.fromOpaque(userdata).release()
            }
        }
        events.attach(self)

        applyColors()
        settingsObserver = NotificationCenter.default.addObserver(
            forName: Settings.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.settingsChanged() } }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Ends the session: the shell is hung up and the memory given back.
    func close() {
        displayLinkHandle?.invalidate()
        displayLinkHandle = nil
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        settingsObserver = nil
        dropMetalLayer()
        if let remoteView {
            at_remote_view_free(remoteView)
            self.remoteView = nil
            Unmanaged.passUnretained(events).release()
        }
        if let session {
            at_session_free(session)
            self.session = nil
            Unmanaged.passUnretained(events).release()
        }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    private func makeMetalLayer() -> CAMetalLayer {
        let metal = CAMetalLayer()
        metal.device = MetalContext.shared.device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.isOpaque = true
        metal.framebufferOnly = true
        // Two drawables instead of three: a terminal rarely draws two frames in a row.
        metal.maximumDrawableCount = 2
        metal.delegate = self
        metal.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        metal.anchorPoint = .zero
        return metal
    }

    private func ensureMetalLayer() -> CAMetalLayer? {
        if let metalLayer { return metalLayer }
        guard let layer else { return nil }
        let metal = makeMetalLayer()
        // Below the find bar's layer.
        layer.insertSublayer(metal, at: 0)
        metalLayer = metal
        layoutMetalLayer()
        return metal
    }

    private func dropMetalLayer() {
        metalLayer?.removeFromSuperlayer()
        metalLayer = nil
        renderer.releaseDrawingMemory()
    }

    private func layoutMetalLayer() {
        guard let metalLayer else { return }
        let scale = renderer.atlas.scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.contentsScale = scale
        metalLayer.frame = bounds
        metalLayer.drawableSize = CGSize(width: Int(bounds.width * scale), height: Int(bounds.height * scale))
        CATransaction.commit()
    }

    @objc private func occlusionChanged() {
        guard let window else { return }
        if window.occlusionState.contains(.visible) { Perf.shared.windowBecameVisible() }
        if window.occlusionState.contains(.visible) {
            _ = ensureMetalLayer()
            requestFrame()
        } else {
            dropMetalLayer()
        }
    }

    /// The size of `cols` x `rows` cells with padding, in points.
    func contentSize(cols: Int, rows: Int) -> NSSize {
        let scale = renderer.atlas.scale
        let metrics = renderer.metrics
        return NSSize(
            width: CGFloat(cols * metrics.width + 2 * renderer.padding) / scale,
            height: CGFloat(rows * metrics.height + 2 * renderer.padding) / scale)
    }

    var cellSizeInPoints: NSSize {
        let scale = renderer.atlas.scale
        return NSSize(width: CGFloat(renderer.metrics.width) / scale, height: CGFloat(renderer.metrics.height) / scale)
    }

    // MARK: - Drawing

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        Perf.mark("in-window")
        guard let window else { return }
        if occlusionObserver == nil {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.occlusionChanged() } }
        }
        if displayLinkHandle == nil {
            let link = displayLink(target: self, selector: #selector(displayTick(_:)))
            link.add(to: .main, forMode: .common)
            link.isPaused = true
            displayLinkHandle = link
        }
        updateScale()
        requestFrame()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func settingsChanged() {
        let newFont = Settings.shared.font
        if newFont != font {
            font = newFont
            renderer.setFont(font, scale: renderer.atlas.scale)
            onCellSizeChange?()
            updateGrid()
        }
        applyColors()
        requestFrame()
    }

    var atlas: GlyphAtlas { renderer.atlas }

    private func applyColors() {
        let colors = TerminalColors.current(for: self)
        if let remoteView {
            at_remote_view_set_colors(remoteView, colors.foreground, colors.background, colors.cursor)
            requestFrame()
        }
        guard let session else { return }
        at_session_set_colors(session, colors.foreground, colors.background, colors.cursor)
    }

    private func updateScale() {
        let scale = window?.backingScaleFactor ?? 2
        if scale != renderer.atlas.scale {
            renderer.setFont(font, scale: scale)
            onCellSizeChange?()
            if driverBadge != nil { updateDriverBadge() }
        }
        updateGrid()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateGrid()
    }

    private func updateGrid() {
        let scale = renderer.atlas.scale
        let width = Int(bounds.width * scale)
        let height = Int(bounds.height * scale)
        guard width > 0, height > 0 else { return }
        layoutMetalLayer()
        let metrics = renderer.metrics
        let cols = max(1, (width - 2 * renderer.padding) / metrics.width)
        let rows = max(1, (height - 2 * renderer.padding) / metrics.height)
        if let session {
            at_session_set_geometry(
                session,
                AtGeometry(
                    cell_width: UInt32(metrics.width), cell_height: UInt32(metrics.height),
                    padding_x: UInt32(renderer.padding), padding_y: UInt32(renderer.padding),
                    width: UInt32(width), height: UInt32(height)))
        }
        renderer.viewGrid = (cols, rows)
        if (cols, rows) != grid {
            grid = (cols, rows)
            if let session {
                at_session_resize(session, UInt16(clamping: cols), UInt16(clamping: rows))
            } else if let remoteView {
                at_remote_view_resize(remoteView, UInt16(clamping: cols), UInt16(clamping: rows))
            }
        }
        requestFrame()
    }

    /// Asks for a frame at the next display refresh. The display link runs only while there is
    /// something to draw: at rest it is paused and the app does not wake.
    func requestFrame() {
        needsRedraw = true
        displayLinkHandle?.isPaused = false
    }

    func sessionChanged(titleChanged: Bool, exited: Bool, driverChanged: Bool = false) {
        guard session != nil || remoteView != nil else { return }
        Perf.mark("session-output")
        if driverChanged { updateDriverBadge() }
        if titleChanged {
            var buffer = [UInt8](repeating: 0, count: 256)
            let length =
                if let session { at_session_title(session, &buffer, buffer.count) } else {
                    at_remote_view_title(remoteView, &buffer, buffer.count)
                }
            let title = String(decoding: buffer.prefix(min(length, buffer.count)), as: UTF8.self)
            onTitleChange?(title)
        }
        if exited {
            onExit?()
            return
        }
        // Waiting for the display link costs a refresh before the frame is even drawn, and the
        // frame is shown a refresh after that: an echo drawn now is on screen a refresh sooner.
        // Output that keeps coming is left to the display link, so no more frames are drawn than
        // the screen shows.
        let refresh = 1.0 / Double(max(window?.screen?.maximumFramesPerSecond ?? 60, 1))
        if displayLinkHandle?.isPaused == true, CACurrentMediaTime() - lastDrawTime >= refresh {
            drawFrame(isEcho: true)
        } else {
            displayLinkHandle?.isPaused = false
        }
    }

    /// Draws at once after the window is ordered in, so its first appearance has content.
    func drawFirstFrame() {
        if !hasDrawn { drawFrame() }
    }

    @objc private func displayTick(_ link: CADisplayLink) {
        if !drawFrame() { link.isPaused = true }
    }

    /// Takes the session's new frame, if any, and draws when something changed. Returns whether
    /// a frame was drawn, so the display link stops once there is nothing left to draw.
    ///
    /// An echo (output after a quiet spell, as typing gives) is presented without waiting for the
    /// display's refresh: key to screen took a median of 2.2 ms instead of 5 to 7. Frames the
    /// display link draws while output keeps coming wait for it, or `cat` of 100,000 lines took
    /// 0.17 s instead of 0.12.
    @discardableResult
    private func drawFrame(isEcho: Bool = false) -> Bool {
        guard session != nil || remoteView != nil, let window else { return false }
        let isShown = window.occlusionState.contains(.visible) || (window.isVisible && !hasDrawn)
        var frame = AtFrame()
        if let session, at_session_frame(session, &frame) {
            renderer.update(from: frame)
            at_session_frame_taken(session)
            needsRedraw = true
            hasUndrawnContent = true
        } else if let remoteView, isShown, at_remote_view_frame(remoteView, &frame) {
            // Taken only when shown: taking acknowledges it, and a hidden tab is sent nothing more
            // until it shows (DESIGN section 3, principle 2).
            renderer.update(from: frame)
            at_remote_view_frame_taken(remoteView)
            needsRedraw = true
            hasUndrawnContent = true
        }
        if needsRedraw, isShown, let metal = ensureMetalLayer() {
            metal.displaySyncEnabled = !isEcho
            Perf.mark("draw")
            needsRedraw = false
            renderer.draw(
                into: metal, focused: window.isKeyWindow && window.firstResponder === self,
                markedText: markedText,
                onPresented: hasUndrawnContent && Perf.isEnabled ? Perf.shared.framePresentedHandler() : nil)
            hasUndrawnContent = false
            hasDrawn = true
            lastDrawTime = CACurrentMediaTime()
            return true
        }
        return false
    }

    override func becomeFirstResponder() -> Bool {
        requestFrame()
        return true
    }

    override func resignFirstResponder() -> Bool {
        requestFrame()
        return true
    }

    // MARK: - Keyboard

    private func modifiers(_ flags: NSEvent.ModifierFlags) -> UInt16 {
        var mods: UInt16 = 0
        if flags.contains(.shift) { mods |= UInt16(AT_MODS_SHIFT) }
        if flags.contains(.control) { mods |= UInt16(AT_MODS_CTRL) }
        if flags.contains(.option) { mods |= UInt16(AT_MODS_ALT) }
        if flags.contains(.command) { mods |= UInt16(AT_MODS_SUPER) }
        if flags.contains(.capsLock) { mods |= UInt16(AT_MODS_CAPS_LOCK) }
        return mods
    }

    /// Text a key types, without control characters and the private-use code points AppKit uses
    /// for function keys: those the encoder derives from the key itself.
    private func typedText(_ characters: String?) -> String {
        guard let characters, let scalar = characters.unicodeScalars.first else { return "" }
        if scalar.value < 0x20 || scalar.value == 0x7F || (0xF700...0xF8FF).contains(scalar.value) { return "" }
        return characters
    }

    private func sendKey(_ event: NSEvent, action: UInt8, text: String?) {
        if let remoteView {
            let typed = Array((text ?? typedText(event.characters)).utf8)
            typed.withUnsafeBufferPointer { bytes in
                bytes.withMemoryRebound(to: CChar.self) {
                    at_remote_view_key(
                        remoteView, event.keyCode, modifiers(event.modifierFlags), action, $0.baseAddress, $0.count)
                }
            }
            return
        }
        guard let session else { return }
        let mods = modifiers(event.modifierFlags)
        let typed = text ?? typedText(event.characters)
        let unshifted = event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        var consumed: UInt16 = 0
        if !typed.isEmpty {
            // Shift and Option, when they changed what the key types, are part of the text.
            if event.modifierFlags.contains(.shift) { consumed |= UInt16(AT_MODS_SHIFT) }
            if event.modifierFlags.contains(.option), typed.unicodeScalars.first?.value != unshifted {
                consumed |= UInt16(AT_MODS_ALT)
            }
        }
        var utf8 = Array(typed.utf8)
        utf8.withUnsafeMutableBufferPointer { bytes in
            bytes.baseAddress!.withMemoryRebound(to: CChar.self, capacity: max(bytes.count, 1)) { pointer in
                at_session_key(session, event.keyCode, mods, consumed, action, pointer, bytes.count, unshifted)
            }
        }
    }

    override func keyDown(with event: NSEvent) {
        guard session != nil || remoteView != nil else { return }
        let action = UInt8(event.isARepeat ? AT_KEY_REPEAT : AT_KEY_PRESS)
        let flags = event.modifierFlags
        if flags.contains(.command) { return }
        if flags.contains(.control), !hasMarkedText() {
            sendKey(event, action: action, text: "")
            return
        }
        let hadMarkedText = hasMarkedText()
        keyText = []
        keyPassedOn = false
        interpretKeyEvents([event])
        let committed = keyText ?? []
        let passedOn = keyPassedOn
        keyText = nil
        if committed.count == 1, !hadMarkedText, !hasMarkedText(), !passedOn {
            // Plain typing: one key, its text. Sent as a key so programs that ask for key events get one.
            sendKey(event, action: action, text: committed[0])
            return
        }
        // Text an input method finished composing (Telex "ệ"), then the key itself when the
        // method passed it on: Return after a composed word both commits it and runs the line.
        for text in committed { sendText(text) }
        if hasMarkedText() { return }
        if passedOn || (committed.isEmpty && !hadMarkedText) {
            sendKey(event, action: action, text: nil)
        }
    }

    override func keyUp(with event: NSEvent) {
        guard !event.modifierFlags.contains(.command), !hasMarkedText() else { return }
        sendKey(event, action: UInt8(AT_KEY_RELEASE), text: "")
    }

    private func sendText(_ text: String) {
        guard !text.isEmpty else { return }
        if let remoteView {
            sendRemoteText(remoteView, text, paste: false)
            return
        }
        guard let session else { return }
        var utf8 = Array(text.utf8)
        utf8.withUnsafeMutableBufferPointer { bytes in
            bytes.baseAddress!.withMemoryRebound(to: CChar.self, capacity: bytes.count) {
                at_session_text(session, $0, bytes.count)
            }
        }
    }

    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        if let remoteView {
            sendRemoteText(remoteView, text, paste: true)
            return
        }
        guard let session else { return }
        var utf8 = Array(text.utf8)
        utf8.withUnsafeMutableBufferPointer { bytes in
            bytes.baseAddress!.withMemoryRebound(to: CChar.self, capacity: bytes.count) {
                at_session_paste(session, $0, bytes.count)
            }
        }
    }

    private func sendRemoteText(_ view: OpaquePointer, _ text: String, paste: Bool) {
        let bytes = Array(text.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            buffer.withMemoryRebound(to: CChar.self) { at_remote_view_text(view, $0.baseAddress, $0.count, paste) }
        }
    }

    // MARK: - NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        let wasComposing = hasMarkedText()
        markedText = ""
        if wasComposing { requestFrame() }
        if keyText != nil {
            keyText?.append(text)
        } else {
            sendText(text)
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        markedText = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        requestFrame()
    }

    func unmarkText() {
        if !markedText.isEmpty {
            markedText = ""
            requestFrame()
        }
    }

    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }

    func markedRange() -> NSRange {
        markedText.isEmpty
            ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: markedText.utf16.count)
    }

    func hasMarkedText() -> Bool { !markedText.isEmpty }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let scale = renderer.atlas.scale
        let pixels = renderer.cursorRect()
        let rect = NSRect(
            x: pixels.minX / scale, y: pixels.minY / scale, width: pixels.width / scale, height: pixels.height / scale)
        guard let window else { return rect }
        return window.convertToScreen(convert(rect, to: nil))
    }

    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    override func doCommand(by selector: Selector) {
        // Keys behind commands (Return, Backspace, arrows) are encoded by the terminal in keyDown.
        if keyText != nil { keyPassedOn = true }
    }

    // MARK: - Mouse

    /// A point in drawable pixels from the top-left corner.
    private func pixelPoint(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        let scale = renderer.atlas.scale
        return CGPoint(x: point.x * scale, y: point.y * scale)
    }

    @discardableResult
    private func sendPointer(_ event: NSEvent, action: UInt8, button: UInt8, leftHeld: Bool = false) -> UInt32 {
        guard let session else { return 0 }
        let point = pixelPoint(event)
        var pointer = AtPointer(
            action: action, button: button, left_held: leftHeld,
            rectangle: event.modifierFlags.contains(.option), mods: modifiers(event.modifierFlags),
            x: point.x, y: point.y,
            time_ns: UInt64(event.timestamp * 1_000_000_000),
            repeat_interval_ns: UInt64(NSEvent.doubleClickInterval * 1_000_000_000),
            repeat_distance: 4 * renderer.atlas.scale)
        return at_session_pointer(session, &pointer)
    }

    private func link(at event: NSEvent) -> URL? {
        guard let session else { return nil }
        let point = pixelPoint(event)
        var text = AtString()
        guard at_session_link_at(session, point.x, point.y, &text) else { return nil }
        defer { at_string_free(text) }
        let link = String(decoding: UnsafeBufferPointer(start: text.ptr, count: text.len), as: UTF8.self)
        return URL(string: link)
    }

    /// Whether the view accepted the left press, so a drag or release belongs to it.
    private var isLeftPressed = false

    /// A press can reach the view from outside its bounds (events posted to the window by
    /// assistive tools); acting on one would clear the selection the user just made.
    private func isInside(_ event: NSEvent) -> Bool {
        bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        guard isInside(event) else { return }
        window?.makeFirstResponder(self)
        // A click means this window is the one in use: its grid becomes every viewer's.
        if let remoteView { at_remote_view_take_control(remoteView) }
        if event.modifierFlags.contains(.command), let url = link(at: event) {
            NSWorkspace.shared.open(url)
            return
        }
        isLeftPressed = true
        sendPointer(event, action: UInt8(AT_POINTER_PRESS), button: UInt8(AT_BUTTON_LEFT))
    }

    override func mouseDragged(with event: NSEvent) {
        guard isLeftPressed else { return }
        let bits = sendPointer(event, action: UInt8(AT_POINTER_MOTION), button: UInt8(AT_BUTTON_NONE), leftHeld: true)
        lastDragPoint = pixelPoint(event)
        dragIsRectangle = event.modifierFlags.contains(.option)
        updateAutoscroll(bits)
    }

    override func mouseUp(with event: NSEvent) {
        stopAutoscroll()
        guard isLeftPressed else { return }
        isLeftPressed = false
        sendPointer(event, action: UInt8(AT_POINTER_RELEASE), button: UInt8(AT_BUTTON_LEFT))
    }

    override func rightMouseDown(with event: NSEvent) {
        guard isInside(event) else { return }
        sendPointer(event, action: UInt8(AT_POINTER_PRESS), button: UInt8(AT_BUTTON_RIGHT))
    }

    override func rightMouseUp(with event: NSEvent) {
        sendPointer(event, action: UInt8(AT_POINTER_RELEASE), button: UInt8(AT_BUTTON_RIGHT))
    }

    override func otherMouseDown(with event: NSEvent) {
        guard isInside(event) else { return }
        sendPointer(event, action: UInt8(AT_POINTER_PRESS), button: UInt8(AT_BUTTON_MIDDLE))
    }

    override func otherMouseUp(with event: NSEvent) {
        sendPointer(event, action: UInt8(AT_POINTER_RELEASE), button: UInt8(AT_BUTTON_MIDDLE))
    }

    /// Autoscroll needs a timer: the library scrolls one row a tick. It runs only while a drag is
    /// held past an edge, never at rest.
    private func updateAutoscroll(_ bits: UInt32) {
        let wanted = bits & UInt32(AT_POINTER_AUTOSCROLL_UP | AT_POINTER_AUTOSCROLL_DOWN) != 0
        if !wanted {
            stopAutoscroll()
            return
        }
        guard autoscrollTimer == nil else { return }
        autoscrollTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let session = self.session else { return }
                let bits = at_session_autoscroll(
                    session, self.lastDragPoint.x, self.lastDragPoint.y, self.dragIsRectangle)
                if bits & UInt32(AT_POINTER_AUTOSCROLL_UP | AT_POINTER_AUTOSCROLL_DOWN) == 0 { self.stopAutoscroll() }
            }
        }
    }

    private func stopAutoscroll() {
        autoscrollTimer?.invalidate()
        autoscrollTimer = nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard let session else { return }
        var delta = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas {
            delta /= cellSizeInPoints.height
        }
        scrollRemainder += delta
        let rows = Int(scrollRemainder)
        guard rows != 0 else { return }
        scrollRemainder -= CGFloat(rows)
        let point = pixelPoint(event)
        // Content moving down means looking further back.
        at_session_wheel(session, Int32(-rows), point.x, point.y, modifiers(event.modifierFlags))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
    }

    // MARK: - Copy, select all, find

    @objc func copy(_ sender: Any?) {
        guard let session else { return }
        var text = AtString()
        guard at_session_selection_text(session, &text) else { return }
        defer { at_string_free(text) }
        let string = String(decoding: UnsafeBufferPointer(start: text.ptr, count: text.len), as: UTF8.self)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    @objc override func selectAll(_ sender: Any?) {
        guard let session else { return }
        at_session_select_all(session)
    }

    @objc func showFind(_ sender: Any?) {
        let bar = findBar ?? makeFindBar()
        window?.makeFirstResponder(bar.field)
        bar.field.selectText(nil)
    }

    // MARK: - Who uses the tab

    private var driverBadge: DriverBadge?

    /// Shows which device uses the tab while another one does; a click here takes it back.
    private static let badgeTop: CGFloat = 8
    private static let badgeGap: CGFloat = 6

    private func updateDriverBadge() {
        let driver = remoteView.flatMap(TabDriver.of)
        renderer.showsOtherDevice = driver != nil
        requestFrame()
        guard let driver else {
            renderer.topInset = 0
            driverBadge?.removeFromSuperview()
            driverBadge = nil
            return
        }
        let badge = driverBadge ?? DriverBadge()
        if driverBadge == nil {
            badge.autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
            addSubview(badge)
            driverBadge = badge
        }
        badge.show(driver)
        badge.setFrameOrigin(NSPoint(x: ((bounds.width - badge.frame.width) / 2).rounded(), y: Self.badgeTop))
        // The other device's grid is drawn below the badge, so the badge covers none of it.
        renderer.topInset = Int(((Self.badgeTop + badge.frame.height + Self.badgeGap) * renderer.atlas.scale).rounded())
    }

    @objc func findNext(_ sender: Any?) { stepFind(older: true) }
    @objc func findPrevious(_ sender: Any?) { stepFind(older: false) }

    private func makeFindBar() -> FindBar {
        let bar = FindBar()
        bar.frame.origin = NSPoint(x: bounds.width - bar.frame.width - 10, y: 8)
        bar.autoresizingMask = [.minXMargin, .maxYMargin]
        bar.onSearch = { [weak self] needle in self?.search(needle) }
        bar.onStep = { [weak self] older in self?.stepFind(older: older) }
        bar.onClose = { [weak self] in self?.closeFind() }
        addSubview(bar)
        findBar = bar
        return bar
    }

    private func search(_ needle: String) {
        guard let session, let findBar else { return }
        var utf8 = Array(needle.utf8)
        let result = utf8.withUnsafeMutableBufferPointer { bytes in
            bytes.withMemoryRebound(to: CChar.self) { at_session_search(session, $0.baseAddress, $0.count) }
        }
        findBar.show(total: result.total, index: Int(result.index))
    }

    private func stepFind(older: Bool) {
        guard let session else { return }
        if findBar == nil {
            showFind(nil)
            return
        }
        let result = at_session_search_step(session, older)
        findBar?.show(total: result.total, index: Int(result.index))
    }

    private func closeFind() {
        guard let findBar else { return }
        findBar.removeFromSuperview()
        self.findBar = nil
        if let session { at_session_search_end(session) }
        window?.makeFirstResponder(self)
    }
}

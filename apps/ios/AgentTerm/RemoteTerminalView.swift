import CAtFFI
import UIKit

/// A host's session on this device's screen: the frames its client keeps in step, drawn by the
/// Mac's Metal renderer, and what is typed sent back (DESIGN section 3: no emulator here).
///
/// Typed straight into, it takes the keyboard's keys and text; prose is better written in the
/// compose field under it, which sends finished text (DESIGN section 11).
@MainActor
final class RemoteTerminalView: UIView, UIKeyInput {
    var onTitleChange: ((String) -> Void)?
    /// The session ended on the host, with its exit code (-1 when not said).
    var onEnded: ((Int32) -> Void)?

    private let connection: RemoteConnection
    let session: UInt64
    private var renderer: TerminalRenderer
    private var remoteView: OpaquePointer?
    private let events = ViewEvents()
    private var displayLink: CADisplayLink?
    private var needsRedraw = true
    private var grid = (cols: 0, rows: 0)
    private var lastTitle = ""

    static let fontSizes: ClosedRange<CGFloat> = 8...24
    private static let fontSizeKey = "terminalFontSize"
    private static let defaultFontSize: CGFloat = 12

    static var fontSize: CGFloat {
        get {
            let stored = UserDefaults.standard.double(forKey: fontSizeKey)
            return stored > 0 ? CGFloat(stored) : defaultFontSize
        }
        set {
            UserDefaults.standard.set(
                Double(min(max(newValue, fontSizes.lowerBound), fontSizes.upperBound)), forKey: fontSizeKey)
        }
    }

    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    init(connection: RemoteConnection, session: UInt64) {
        self.connection = connection
        self.session = session
        let scale = UITraitCollection.current.displayScale > 0 ? UITraitCollection.current.displayScale : 3
        renderer = TerminalRenderer(font: Self.font(), scale: scale)
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        backgroundColor = Palette.canvas
        isOpaque = true
        contentScaleFactor = scale
        let metal = metalLayer
        metal.device = MetalContext.shared.device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.isOpaque = true
        metal.framebufferOnly = true
        // Two drawables instead of three: a terminal rarely draws two frames in a row.
        metal.maximumDrawableCount = 2
        let userdata = Unmanaged.passRetained(events).toOpaque()
        remoteView = connection.makeView(
            session: session, cols: 80, rows: 24, onEvent: onRemoteViewEvent, userdata: userdata)
        if let remoteView {
            at_remote_view_set_colors(
                remoteView, Palette.terminalForeground, Palette.terminalBackground, Palette.terminalCursor)
        } else {
            Unmanaged<ViewEvents>.fromOpaque(userdata).release()
        }
        events.view = self
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: RemoteTerminalView, _: UITraitCollection) in
            view.applyFont()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    isolated deinit {
        close()
    }

    /// Stops viewing: the host sends nothing more. The session keeps running there.
    func close() {
        displayLink?.invalidate()
        displayLink = nil
        if let remoteView {
            at_remote_view_free(remoteView)
            self.remoteView = nil
            Unmanaged.passUnretained(events).release()
        }
    }

    private static func font() -> UIFont {
        .monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }

    /// The text size or the screen changed: new glyphs, a new grid.
    func applyFont() {
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : renderer.atlas.scale
        renderer.setFont(Self.font(), scale: scale)
        contentScaleFactor = scale
        setNeedsLayout()
        requestFrame()
    }

    // MARK: - Layout and drawing

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = renderer.atlas.scale
        metalLayer.drawableSize = CGSize(width: Int(bounds.width * scale), height: Int(bounds.height * scale))
        let metrics = renderer.metrics
        let width = Int(bounds.width * scale) - 2 * renderer.padding
        let height = Int(bounds.height * scale) - 2 * renderer.padding
        guard metrics.width > 0, metrics.height > 0, width > 0, height > 0 else { return }
        let cols = max(1, width / metrics.width)
        let rows = max(1, height / metrics.height)
        renderer.viewGrid = (cols, rows)
        if (cols, rows) != grid, let remoteView {
            let isFirst = grid == (0, 0)
            grid = (cols, rows)
            at_remote_view_resize(remoteView, UInt16(clamping: cols), UInt16(clamping: rows))
            // Opening a tab here means using it: the phone's grid becomes every viewer's (v1 did
            // the same), and the Mac gets its own back when the phone leaves the tab.
            if isFirst { at_remote_view_take_control(remoteView) }
        }
        needsRedraw = true
        requestFrame()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            displayLink?.invalidate()
            displayLink = nil
            return
        }
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: DisplayTarget(self), selector: #selector(DisplayTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        requestFrame()
    }

    func requestFrame() {
        displayLink?.isPaused = false
    }

    fileprivate func tick() {
        if !drawFrame() { displayLink?.isPaused = true }
    }

    /// Takes the newest frame, if any, and draws when something changed. Returns whether it drew,
    /// so the display link stops once there is nothing to draw: at rest nothing wakes.
    private func drawFrame() -> Bool {
        guard let remoteView, window != nil, bounds.width > 0 else { return false }
        var frame = AtFrame()
        if at_remote_view_frame(remoteView, &frame) {
            renderer.update(from: frame)
            at_remote_view_frame_taken(remoteView)
            needsRedraw = true
        }
        guard needsRedraw else { return false }
        needsRedraw = false
        renderer.draw(into: metalLayer, focused: isFirstResponder, markedText: "")
        return true
    }

    fileprivate func handle(titleChanged: Bool, ended: Bool, driverChanged: Bool) {
        requestFrame()
        guard let remoteView else { return }
        if driverChanged { updateDriverBadge(TabDriver.of(remoteView)) }
        if titleChanged {
            var buffer = [UInt8](repeating: 0, count: 512)
            let length = at_remote_view_title(remoteView, &buffer, buffer.count)
            let title = String(decoding: buffer.prefix(min(length, buffer.count)), as: UTF8.self)
            if title != lastTitle {
                lastTitle = title
                onTitleChange?(title)
            }
        }
        if ended || at_remote_view_has_ended(remoteView) {
            onEnded?(at_remote_view_exit_code(remoteView))
        }
    }

    // MARK: - Who uses the tab

    private lazy var driverBadge: UILabel = {
        let badge = PaddedLabel()
        badge.font = .systemFont(ofSize: 12, weight: .medium)
        badge.textColor = .white
        badge.backgroundColor = UIColor.systemOrange.withAlphaComponent(0.92)
        badge.layer.cornerRadius = 13
        badge.layer.masksToBounds = true
        badge.lineBreakMode = .byTruncatingTail
        badge.isHidden = true
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        NSLayoutConstraint.activate([
            badge.topAnchor.constraint(equalTo: topAnchor, constant: Self.badgeTop),
            badge.centerXAnchor.constraint(equalTo: centerXAnchor),
            badge.heightAnchor.constraint(equalToConstant: Self.badgeHeight),
            badge.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -16),
        ])
        return badge
    }()

    /// Says which device uses the tab while another one does; a tap here takes it back.
    private static let badgeTop: CGFloat = 6
    private static let badgeHeight: CGFloat = 26
    private static let badgeGap: CGFloat = 6

    private func updateDriverBadge(_ driver: TabDriver?) {
        renderer.showsOtherDevice = driver != nil
        // The other device's grid is drawn below the badge, so the badge covers none of it.
        renderer.topInset =
            driver == nil
            ? 0 : Int(((Self.badgeTop + Self.badgeHeight + Self.badgeGap) * renderer.atlas.scale).rounded())
        needsRedraw = true
        requestFrame()
        guard let driver else {
            driverBadge.isHidden = true
            return
        }
        let text = NSMutableAttributedString()
        if let image = UIImage(systemName: driver.symbol)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
            text.append(NSAttributedString(attachment: NSTextAttachment(image: image)))
            text.append(NSAttributedString(string: " "))
        }
        text.append(NSAttributedString(string: String(localized: "\(driver.name) is using this tab · tap to use it")))
        driverBadge.attributedText = text
        driverBadge.isHidden = false
    }

    // MARK: - Typing

    @objc private func tapped() {
        if let remoteView { at_remote_view_take_control(remoteView) }
        if !isFirstResponder { _ = becomeFirstResponder() }
    }

    override var canBecomeFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        needsRedraw = true
        requestFrame()
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        needsRedraw = true
        requestFrame()
        return resigned
    }

    var hasText: Bool { true }

    func insertText(_ text: String) {
        guard let remoteView else { return }
        if text == "\n" {
            send(key: "Enter")
            return
        }
        var bytes = Array(text.utf8)
        bytes.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress.map { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                    at_remote_view_text(remoteView, $0, buffer.count, false)
                }
            }
        }
    }

    func deleteBackward() {
        send(key: "Backspace")
    }

    /// A key by its W3C name, as the key bar and a hardware keyboard send them.
    func send(key: String, mods: UInt16 = 0) {
        guard let remoteView else { return }
        at_remote_view_named_key(remoteView, key, mods)
    }

    /// Text written in the compose field, sent whole and followed by Return.
    func submit(_ text: String) {
        guard let remoteView else { return }
        var bytes = Array(text.utf8)
        bytes.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress.map { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                    at_remote_view_submit(remoteView, $0, buffer.count)
                }
            }
        }
    }

    // Prose goes through the compose field; here, keys go to the program unchanged.
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardAppearance: UIKeyboardAppearance = .dark

    /// A hardware keyboard's keys that are not text, and Control with a letter.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key else { continue }
            var mods: UInt16 = 0
            if key.modifierFlags.contains(.shift) { mods |= UInt16(AT_MODS_SHIFT) }
            if key.modifierFlags.contains(.control) { mods |= UInt16(AT_MODS_CTRL) }
            if key.modifierFlags.contains(.alternate) { mods |= UInt16(AT_MODS_ALT) }
            if let name = Self.namedKeys[key.keyCode] {
                send(key: name, mods: mods)
                handled = true
            } else if key.modifierFlags.contains(.control),
                let letter = key.charactersIgnoringModifiers.uppercased().first, letter.isLetter, letter.isASCII
            {
                send(key: "Key\(letter)", mods: mods)
                handled = true
            }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    private static let namedKeys: [UIKeyboardHIDUsage: String] = [
        .keyboardEscape: "Escape", .keyboardTab: "Tab", .keyboardUpArrow: "ArrowUp",
        .keyboardDownArrow: "ArrowDown", .keyboardLeftArrow: "ArrowLeft", .keyboardRightArrow: "ArrowRight",
        .keyboardHome: "Home", .keyboardEnd: "End", .keyboardPageUp: "PageUp", .keyboardPageDown: "PageDown",
        .keyboardDeleteForward: "Delete",
    ]
}

/// Events from the client's thread, brought to the main thread one batch at a time.
private final class ViewEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var isPending = false
    private var titleChanged = false
    private var ended = false
    private var driverChanged = false
    /// Read and written on the main thread only.
    weak var view: RemoteTerminalView?

    func post(_ event: UInt32) {
        lock.lock()
        let wasPending = isPending
        isPending = true
        if event == AT_EVENT_TITLE_CHANGED { titleChanged = true }
        if event == AT_EVENT_EXITED { ended = true }
        if event == AT_EVENT_DRIVER_CHANGED { driverChanged = true }
        lock.unlock()
        if !wasPending {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.deliver() } }
        }
    }

    @MainActor private func deliver() {
        lock.lock()
        let title = titleChanged
        let end = ended
        let driver = driverChanged
        isPending = false
        titleChanged = false
        ended = false
        driverChanged = false
        lock.unlock()
        view?.handle(titleChanged: title, ended: end, driverChanged: driver)
    }
}

private let onRemoteViewEvent: AtEventFn = { userdata, event in
    guard let userdata else { return }
    Unmanaged<ViewEvents>.fromOpaque(userdata).takeUnretainedValue().post(event)
}

/// The display link's target, holding the view weakly: a display link keeps its target alive.
@MainActor
private final class DisplayTarget: NSObject {
    weak var view: RemoteTerminalView?

    init(_ view: RemoteTerminalView) {
        self.view = view
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let view else {
            link.invalidate()
            return
        }
        view.tick()
    }
}

/// A label with room around its text, for the badge over the terminal.
private final class PaddedLabel: UILabel {
    private static let inset = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)

    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: Self.inset)) }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + Self.inset.left + Self.inset.right, height: size.height)
    }
}

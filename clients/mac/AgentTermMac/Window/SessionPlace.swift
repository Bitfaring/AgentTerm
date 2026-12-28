import AgentTermProtocol
import AgentTermTerminal
import AppKit
import SwiftUI

/// Room around the terminal, so its text does not sit on the pane's edges.
enum TerminalInsets {
    static let horizontal: CGFloat = 14
    static let top: CGFloat = 10
    static let bottom: CGFloat = 8
}

/// A session's terminal, with what goes with it: the banner while another
/// device sizes it, and what an agent has used under it.
final class SessionPlace: Ground {
    private let model: AppModel
    /// Told by its identifier which session's terminal is in it (PANE-16).
    private let room = NSView()
    private let terminal = TerminalContainerView()
    private var banner: ForeignSizeBanner?
    private var band: UsageBand?
    private var loading: LoadingPlace?
    private var loadingSession: SessionID?
    private var listening: ListeningCard?
    /// The room a terminal has here; told while the keyboard is here, where
    /// a new session goes (#69).
    private var isFocused = false
    private var isForeign = false

    init(model: AppModel) {
        self.model = model
        super.init(.canvas)
        room.setAccessibilityElement(true)
        room.setAccessibilityRole(.group)
        room.addSubview(terminal)
        addSubview(room)
    }

    func show(_ session: SessionInfo, focused: Bool) {
        isFocused = focused
        room.setAccessibilityIdentifier("terminal-\(session.id)")
        let controller = model.controller(for: session.id)
        let foreign = controller == nil ? nil : model.foreignSizes[session.id]
        isForeign = foreign != nil
        room.isHidden = controller == nil
        showBanner(foreign, session.id)
        if let controller {
            terminal.show(controller, foreignSize: foreign, focused: focused && model.selectedSession == session.id)
        }
        showLoading(controller == nil ? .canvas : model.replaying.contains(session.id) ? NSColor.canvas.withAlphaComponent(0.92) : nil, session.id)
        showBand(controller == nil ? nil : session)
        showListening(controller != nil && model.dictation.session == session.id)
        needsLayout = true
    }

    private func showBanner(_ size: TermSize?, _ session: SessionID) {
        guard let size else {
            banner?.removeFromSuperview()
            banner = nil
            return
        }
        let banner = banner ?? ForeignSizeBanner()
        if self.banner == nil {
            self.banner = banner
            addSubview(banner)
        }
        banner.show(size, driver: model.sizeDrivers[session]) { [model] in model.controller(for: session)?.claimSize() }
    }

    /// The session's earlier output is on its way, megabytes of it: a
    /// terminal racing through that says less than a word that it is loading.
    private func showLoading(_ cover: NSColor?, _ session: SessionID) {
        guard let cover else {
            loading?.removeFromSuperview()
            loading = nil
            return
        }
        // Each session is waited for from its own start.
        if loadingSession != session {
            loading?.removeFromSuperview()
            loading = nil
        }
        loadingSession = session
        if loading == nil {
            let place = LoadingPlace("Loading the session…")
            loading = place
            addSubview(place)
        }
        loading?.color = cover
    }

    private func showListening(_ isOn: Bool) {
        guard isOn != (listening != nil) else { return }
        listening?.removeFromSuperview()
        listening = nil
        guard isOn else { return }
        let card = ListeningCard(model: model)
        listening = card
        addSubview(card)
    }

    /// An agent typed by hand in a shell has one too, while it runs (#129).
    private func showBand(_ session: SessionInfo?) {
        guard let session, let agent = session.agent ?? session.typedAgent else {
            band?.removeFromSuperview()
            band = nil
            return
        }
        let band = band ?? UsageBand(model: model)
        if self.band == nil {
            self.band = band
            addSubview(band)
        }
        band.show(session, agent: agent)
    }

    override func layout() {
        super.layout()
        let above = banner == nil ? 0 : ForeignSizeBanner.height, below = band == nil ? 0 : UsageBand.height
        banner?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: above)
        band?.frame = NSRect(x: 0, y: bounds.height - below, width: bounds.width, height: below)
        var place = NSRect(x: 0, y: above, width: bounds.width, height: max(0, bounds.height - above - below))
        let whole = place.size
        // The framed preview of another device's screen is centred, so it
        // gets no one-sided room. Room under the last row: the rows fill the
        // pane from the top, so what is left over is anything from nothing to
        // almost a row, and the last line could sit on the edge.
        if !isForeign {
            place.origin.x += TerminalInsets.horizontal
            place.origin.y += TerminalInsets.top
            place.size.width = max(0, place.width - 2 * TerminalInsets.horizontal)
            place.size.height = max(0, place.height - TerminalInsets.top - TerminalInsets.bottom)
        }
        room.frame = place
        terminal.frame = room.bounds
        loading?.frame = place
        listening?.place(in: place)
        if isFocused { model.terminalArea = isForeign ? CGSize(width: whole.width - 10, height: whole.height - 12) : place.size }
    }
}

/// What is shown while something is waited for: a spinner and what is waited
/// for. As `LoadingView` does, it stays out of sight for a moment, and says
/// so when the wait gets long.
final class LoadingPlace: Ground {
    private let words: String
    private var column: NSStackView?
    private var later: [DispatchWorkItem] = []

    init(_ words: String) {
        self.words = words
        super.init()
        alphaValue = 0
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("loading")
        after(0.3) { $0.appear() }
        after(10.3) { $0.sayItIsLong() }
    }

    isolated deinit { for work in later { work.cancel() } }

    private func after(_ seconds: TimeInterval, _ run: @escaping (LoadingPlace) -> Void) {
        let work = DispatchWorkItem { [weak self] in if let self { run(self) } }
        later.append(work)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func appear() {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.startAnimation(nil)
        let column = NSStackView(views: [spinner, Self.label(words, .secondaryLabelColor)])
        column.orientation = .vertical
        column.spacing = 10
        self.column = column
        addSubview(column)
        needsLayout = true
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.15
            animator().alphaValue = 1
        }
    }

    private func sayItIsLong() {
        column?.addArrangedSubview(Self.label("This is taking longer than usual.", .tertiaryLabelColor))
        needsLayout = true
    }

    private static func label(_ words: String, _ color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: words)
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = color
        return label
    }

    override func layout() {
        super.layout()
        guard let column else { return }
        let size = column.fittingSize
        column.frame = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }
}

/// Shown while another device decides the terminal's size.
private final class ForeignSizeBanner: Ground {
    static let height: CGFloat = 30
    private let icon = NSImageView()
    private let words = NSTextField(labelWithString: "")
    private let use = PushButton(title: StateWords.useThisSize, target: nil, action: nil)
    private let line = Ground(.hairline)
    private var take: (() -> Void)?

    init() {
        super.init(.panel)
        words.font = .systemFont(ofSize: 12)
        words.lineBreakMode = .byTruncatingTail
        use.controlSize = .small
        use.target = self
        use.action = #selector(pressed)
        for view in [icon, words, use, line] { addSubview(view) }
    }

    func show(_ size: TermSize, driver: SizeDriver?, take: @escaping () -> Void) {
        self.take = take
        // The device's own icon; none for a Mac (#157).
        icon.image = SizeDriver.symbol(for: driver).flatMap { Symbols.image($0, 13, .regular, .secondaryLabelColor) }
        words.stringValue = SizeDriver.inUse(by: driver, size: size)
        needsLayout = true
    }

    @objc private func pressed() { take?() }

    override func layout() {
        super.layout()
        let button = use.shownSize, image = icon.image?.size ?? .zero, text = words.fittingSize
        use.frame = use.frame(forAlignmentRect: NSRect(x: bounds.width - 12 - button.width, y: (bounds.height - button.height) / 2, width: button.width, height: button.height))
        icon.frame = backingAlignedRect(NSRect(x: 12, y: (bounds.height - image.height) / 2, width: image.width, height: image.height), options: .alignAllEdgesNearest)
        let x = 12 + (image.width > 0 ? image.width + 8 : 0) - labelInset
        words.frame = backingAlignedRect(
            NSRect(x: x, y: (bounds.height - text.height) / 2, width: max(0, min(text.width, use.frame.minX - 8 - x)), height: text.height), options: .alignAllEdgesNearest)
        line.frame = NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
    }
}

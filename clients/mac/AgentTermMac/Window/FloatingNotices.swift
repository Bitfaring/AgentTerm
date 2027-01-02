import AgentTermProtocol
import AppKit

/// The agents' notices, floating over the middle of the window at its top,
/// in the centre (#225, decided by the owner on 2026-11-22): drawn over the
/// content, they take no room from it, so the terminal under them keeps its
/// size when one shows and when it goes. The newest is on top. Only the
/// cards take the pointer: what is around them is the terminal's.
final class FloatingNoticeStack: NSView {
    private let model: AppModel
    private var cards: [UInt64: NoticeCard] = [:]
    private var order: [NoticeCard] = []
    private let scroll = NSScrollView()
    private let content = Ground()
    /// Where each card is once it is still.
    private var wanted: [ObjectIdentifier: NSRect] = [:]

    /// As wide as a notice gets, so that a long answer does not span the
    /// window; less in a narrow middle.
    private static let widest: CGFloat = 560

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.zPosition = 40
        scroll.documentView = content
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.isHidden = true
        // The cards' shadows are around them.
        scroll.contentView.clipsToBounds = false
        content.clipsToBounds = false
        addSubview(scroll)
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let found = super.hitTest(point) else { return nil }
        return found.enclosingCard == nil ? nil : found
    }

    func update() {
        var arriving: [NoticeCard] = []
        let before = order
        let floating = model.notices.floating
        order = floating.shown.map { one in
            let isNew = cards[one.id] == nil
            let card = cards[one.id] ?? NoticeCard(id: one.id, model: model)
            card.resized = { [weak self] in self?.needsLayout = true }
            cards[one.id] = card
            card.show(one.notice, goes: one.goes, stays: floating.stays)
            if isNew {
                card.alphaValue = 0
                arriving.append(card)
                content.addSubview(card)
            }
            return card
        }
        let kept = Set(floating.shown.map(\.id))
        for (id, card) in cards where !kept.contains(id) {
            cards[id] = nil
            card.leave { [weak self] in
                guard let self else { return }
                self.scroll.isHidden = self.order.isEmpty
            }
        }
        if !order.isEmpty { scroll.isHidden = false }
        content.setAccessibilityChildrenInNavigationOrder(order)
        needsLayout = true
        guard before != order else { return }
        // The ones there make room, and one that comes slides in from the
        // top, as one that goes leaves by it.
        let places = before.map { ($0, $0.frame) }
        layoutSubtreeIfNeeded()
        for (card, place) in places where order.contains(card) { card.frame = place }
        let ends = order.map { ($0, wanted[ObjectIdentifier($0)] ?? $0.frame) }
        for card in arriving { card.setFrameOrigin(NSPoint(x: card.frame.minX, y: -card.frame.height)) }
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.2
            $0.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for (card, end) in ends {
                card.animator().frame = end
                card.animator().alphaValue = 1
            }
        }
    }

    override func layout() {
        super.layout()
        wanted = [:]
        let width = min(Self.widest, max(0, bounds.width - 24))
        var y: CGFloat = 10
        for card in order {
            let height = card.height(in: width)
            let place = NSRect(x: 0, y: y, width: width, height: height)
            wanted[ObjectIdentifier(card)] = place
            card.frame = place
            y += height + 8
        }
        let height = y + 6
        content.frame = NSRect(x: 0, y: 0, width: width, height: height)
        // Scrolled only when the stack is taller than the middle.
        scroll.verticalScrollElasticity = height > bounds.height ? .automatic : .none
        scroll.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: 0, width: width, height: min(height, bounds.height))
    }
}

extension NSView {
    fileprivate var enclosingCard: NoticeCard? { self as? NoticeCard ?? superview?.enclosingCard }
}

/// An agent finished its task or waits for the user (#22): which session,
/// and why. Touching it opens it.
///
/// What the agent said shows on up to six lines, the end of it, where an
/// agent comes to the point; when that leaves something out, Show All opens
/// the notice out to the whole of it, to be scrolled when it is long (#62).
/// The session's name gives way in the middle, so that why it is told is
/// never the part cut off.
private final class NoticeCard: Ground {
    /// The host's number for the notice.
    private let id: UInt64
    private let model: AppModel
    private var notice: AgentNotice?
    /// When it goes by itself: nil while it stays, its agent waiting or the
    /// pointer over it.
    private var goes: Date?
    private var stays: TimeInterval = 1
    private var isOpenedOut = false
    var resized: (() -> Void)?

    private let icon = NSImageView()
    private let title = label("", .systemFont(ofSize: 12, weight: .medium))
    private let detail = label("", .systemFont(ofSize: 11), .secondaryLabelColor, lines: 6)
    private var whole: NSScrollView?
    private let more = PushButton(title: "Show All", target: nil, action: nil)
    private let countdown = label("", .monospacedDigitSystemFont(ofSize: 11, weight: .regular), .secondaryLabelColor)
    private let open = PushButton(title: "Open", target: nil, action: nil)
    private let dismiss = PushButton(title: "Dismiss", target: nil, action: nil)
    private let timeLeft = CALayer()
    private var clock: Timer?

    init(id: UInt64, model: AppModel) {
        self.id = id
        self.model = model
        super.init()
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.45
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: 4)
        layer?.masksToBounds = false
        timeLeft.anchorPoint = .zero
        timeLeft.cornerRadius = 1
        layer?.addSublayer(timeLeft)
        title.lineBreakMode = .byTruncatingMiddle
        more.action = #selector(openOut)
        open.action = #selector(openSession)
        dismiss.action = #selector(dismissNotice)
        more.setAccessibilityIdentifier("agent-notice-more")
        for button in [more, open, dismiss] {
            button.controlSize = .small
            button.target = self
        }
        for view in [icon, title, detail, more, countdown, open, dismiss] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    isolated deinit { clock?.invalidate() }

    func show(_ notice: AgentNotice, goes: Date?, stays: TimeInterval) {
        if notice != self.notice {
            self.notice = notice
            // Another notice of the session starts as short as the first did.
            isOpenedOut = false
            showWords(notice)
        }
        if goes != self.goes || stays != self.stays {
            self.goes = goes
            self.stays = stays
            showTimeLeft()
        }
    }

    /// The state's colour, thin over the panel's, which is a little darker
    /// for it. Mixed by hand: AppKit's `blended` mixes in another space and
    /// comes out lighter.
    private static func fill(tint: NSColor) -> NSColor? {
        guard let panel = NSColor.panel.usingColorSpace(.sRGB), let tint = tint.usingColorSpace(.sRGB) else { return nil }
        let share: CGFloat = 0.14, kept = (1 - share) * 0.937
        return NSColor(
            srgbRed: panel.redComponent * kept + tint.redComponent * share, green: panel.greenComponent * kept + tint.greenComponent * share,
            blue: panel.blueComponent * kept + tint.blueComponent * share, alpha: 1)
    }

    private func showWords(_ notice: AgentNotice) {
        let color = SessionMarks.color(for: AgentCard.Kind(notice.state))
        icon.image = Symbols.image(notice.state.symbol, 13, .regular, color)
        // Not see-through: it is read over a terminal's text.
        self.color = Self.fill(tint: color)
        layer?.borderColor = color.withAlphaComponent(0.45).cgColor
        timeLeft.backgroundColor = color.withAlphaComponent(0.7).cgColor
        title.stringValue = "\(notice.name) \(notice.why)"
        title.toolTip = title.stringValue
        setAccessibilityIdentifier("floating-notice-\(notice.session)")
        countdown.setAccessibilityIdentifier("floating-notice-countdown-\(notice.session)")
        open.setAccessibilityIdentifier("floating-notice-open-\(notice.session)")
        dismiss.setAccessibilityIdentifier("floating-notice-dismiss-\(notice.session)")
        more.isHidden = !notice.detailIsCut
        showWhole()
    }

    private func showWhole() {
        more.title = isOpenedOut ? "Show Less" : "Show All"
        more.toolTip = isOpenedOut ? "Show the end of what the agent said" : "Show all of what the agent said"
        whole?.removeFromSuperview()
        whole = nil
        if isOpenedOut, let full = notice?.full {
            // Not an `NSTextView`: with one made within a press, macOS
            // answers VoiceOver that the button could not be pressed.
            let text = label(full, .systemFont(ofSize: 11), .secondaryLabelColor, lines: 0)
            text.isSelectable = true
            text.setAccessibilityIdentifier("agent-notice-all")
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.documentView = text
            whole = scroll
            addSubview(scroll)
        }
        detail.isHidden = whole != nil || (notice?.detail ?? "").isEmpty
        fittedTo = nil
        needsLayout = true
        resized?()
    }

    // MARK: How long it has left

    /// Counted down (the owner's ask, 2026-11-22), and as a line that runs
    /// out along its foot.
    private func showTimeLeft() {
        clock?.invalidate()
        clock = nil
        countdown.isHidden = goes == nil
        timeLeft.isHidden = goes == nil
        timeLeft.removeAllAnimations()
        needsLayout = true
        guard goes != nil else { return }
        tick()
        let clock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock
    }

    private func tick() {
        guard let goes else { return }
        let left = FloatingNotices.secondsLeft(until: goes, at: Date())
        countdown.stringValue = FloatingNotices.countdown(left)
        countdown.toolTip = FloatingNotices.goesIn(left)
        countdown.setAccessibilityLabel(FloatingNotices.goesIn(left))
    }

    /// Core Animation runs the line out: nothing of the app runs for it.
    private func runLineOut() {
        guard let goes, bounds.width > 20 else { return }
        let left = max(0, goes.timeIntervalSinceNow), full = bounds.width - 20
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        timeLeft.frame = CGRect(x: 10, y: bounds.height - 3, width: 0, height: 2)
        CATransaction.commit()
        let shrink = CABasicAnimation(keyPath: "bounds.size.width")
        shrink.fromValue = full * min(1, left / max(stays, 1))
        shrink.toValue = 0
        shrink.duration = left
        timeLeft.add(shrink, forKey: "left")
    }

    // MARK: What it does

    @objc private func openOut() {
        isOpenedOut.toggle()
        showWhole()
    }

    @objc private func dismissNotice() { model.dismissFloatingNotice(id) }
    @objc private func openSession() { if let notice { model.open(notice) } }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { openSession() } }

    // It does not go while the pointer is over it (#225).
    override func mouseEntered(with event: NSEvent) { model.notices.hover(notice: id, true) }
    override func mouseExited(with event: NSEvent) { model.notices.hover(notice: id, false) }

    func leave(_ left: @escaping () -> Void) {
        clock?.invalidate()
        clock = nil
        setAccessibilityElement(false)
        NSAnimationContext.runAnimationGroup(
            { context in
                context.duration = 0.2
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = 0
                animator().setFrameOrigin(NSPoint(x: frame.minX, y: -frame.height))
            },
            completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    self?.removeFromSuperview()
                    left()
                }
            })
    }

    // MARK: Where it all goes

    private func buttons() -> [(view: NSView, width: CGFloat)] {
        [more, countdown, open, dismiss].filter { !$0.isHidden }.map { ($0, $0.shownSize.width) }
    }

    /// After the icon.
    private var textX: CGFloat { 12 + (icon.image?.size.width ?? 0) + 10 - labelInset }
    private static let titleHeight: CGFloat = 15

    /// Of a label: at least 18 points of nothing after its words.
    private func textWidth(in width: CGFloat) -> CGFloat { max(40, width - textX - 12 - 18 + labelInset - buttons().reduce(0) { $0 + $1.width + 10 }) }

    private func detailHeight(_ width: CGFloat) -> CGFloat {
        if whole != nil { return min(220, wholeSize(width).height) }
        guard !detail.isHidden else { return 0 }
        fitDetail(width)
        return detailHeight
    }

    /// All that was said, as wide as leaves room for a scroll bar.
    private func wholeSize(_ width: CGFloat) -> NSSize {
        guard let text = whole?.documentView as? NSTextField, let cell = text.cell else { return .zero }
        let room = width - NSScroller.scrollerWidth(for: .regular, scrollerStyle: NSScroller.preferredScrollerStyle)
        return NSSize(width: room, height: cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: room, height: 100_000)).height.rounded(.up))
    }

    private var fittedTo: CGFloat?
    private var detailHeight: CGFloat = 0

    /// The last six lines of it: macOS would cut the end, where an agent
    /// comes to the point.
    private func fitDetail(_ width: CGFloat) {
        guard let notice, let said = notice.detail, fittedTo != width else { return }
        fittedTo = width
        func height(_ words: String) -> CGFloat {
            (words as NSString).boundingRect(
                with: NSSize(width: width - 4, height: 10_000), options: [.usesLineFragmentOrigin], attributes: [.font: NSFont.systemFont(ofSize: 11)]
            ).height.rounded(.up)
        }
        let most = height(String(repeating: "\n", count: 5) + "x")
        var words = (notice.detailIsCut ? "…" : "") + said
        while height(words) > most, let space = words.dropFirst(2).firstIndex(where: \.isWhitespace) {
            words = "…" + words[words.index(after: space)...]
        }
        detail.stringValue = words
        detailHeight = min(height(words), most)
    }

    func height(in width: CGFloat) -> CGFloat {
        let below = detailHeight(textWidth(in: width))
        return max(18 + Self.titleHeight + (below > 0 ? 2 + below : 0), 20 + (icon.image?.size.height ?? 0))
    }

    override func layout() {
        super.layout()
        let width = textWidth(in: bounds.width)
        let image = icon.image?.size ?? .zero
        icon.frame = NSRect(x: 12, y: 11, width: image.width, height: image.height)
        title.frame = NSRect(x: textX, y: 9, width: width, height: Self.titleHeight)
        let below = NSRect(x: textX, y: 11 + Self.titleHeight, width: width, height: detailHeight(width))
        detail.frame = below
        whole?.frame = below
        if let text = whole?.documentView, text.frame.size != wholeSize(width) {
            text.frame = NSRect(origin: .zero, size: wholeSize(width))
            text.scroll(.zero)
            text.scrollToVisible(NSRect(x: 0, y: text.isFlipped ? 0 : text.frame.height - 1, width: 1, height: 1))
        }
        var x = bounds.width - 12
        for (view, wide) in buttons().reversed() {
            view.frame = view.frame(forAlignmentRect: NSRect(x: x - wide, y: view === countdown ? 12 : 9, width: wide, height: view.shownSize.height))
            x -= wide + 10
        }
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 10, cornerHeight: 10, transform: nil)
        runLineOut()
    }
}

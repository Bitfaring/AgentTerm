import AgentTermProtocol
import AgentTermTerminal
import AppKit

/// The tabs of a project (#69): each agent and each shell, at one level, to
/// switch between them with one click, or Command and a number. At its end,
/// what splits the window to show several of them; no button of its own to
/// start a session: they start from the header.
final class TabStrip: Ground {
    /// A tab's 28 points, and the room above and below.
    static let height: CGFloat = 37
    private let model: AppModel
    private let scroll = SidewaysScroll()
    private let content = Ground()
    private let line = Ground(.hairline)
    /// Room after the last tab to drop one at the end.
    private let end = TabEnd()
    private let right = SplitToggle(symbol: "rectangle.righthalf.inset.filled")
    private let below = SplitToggle(symbol: "rectangle.bottomhalf.inset.filled")
    private let dictate = SpeechButton()
    private let read = SpeechButton()
    private var tabs: [String: TabView] = [:]
    private var order: [TabView] = []
    private var front: String?
    /// A tab was dropped: they slide to their new places.
    private var slides = false

    init(model: AppModel) {
        self.model = model
        super.init(.panel)
        scroll.documentView = content
        for view in [scroll, read, right, below, line] { addSubview(view) }
        if Dictation.isThere { addSubview(dictate) }
        content.addSubview(end)
        end.takes = { _ in model.draggedTab != nil ? .move : [] }
        end.take = { [weak self] _ in
            guard let id = model.draggedTab else { return false }
            self?.slides = true
            model.moveTab(id, before: nil)
            return true
        }
        end.acceptDrops()
        right.press = { model.togglePart(.right) }
        below.press = { model.togglePart(.below) }
        dictate.press = { model.toggleDictation() }
        read.press = { model.toggleReading() }
        // For the room a first session will have when it is started while
        // the strip is not there yet.
        model.tabStripHeight = Self.height
    }

    func show(_ pane: PaneLayout.Pane) {
        let model = model
        let here = Set(pane.tabs), live = Set(model.liveTabIDs)
        // The shortcuts are the pane the keyboard is in's: with several
        // panes, only its strip shows them.
        let numbered = model.paneLayout.focused == pane.id || !model.paneLayout.isSplit
        let visible = model.tabLayout.visibleTabs(front: pane.front).filter { here.contains($0) && live.contains($0) }
        let members = model.tabs(in: model.shownProject), split = model.tabSplit
        let onShow = split.onShow(members: members), several = split.parts(in: members).count > 1
        order = []
        for id in model.tabLayout.strip(among: here) where live.contains(id) {
            guard let session = model.session(forTab: id) else { continue }
            let tab = tabs[id] ?? TabView()
            if tabs[id] == nil {
                tab.acceptDrops()
                tabs[id] = tab
                content.addSubview(tab)
            }
            let number = numbered ? (visible.firstIndex(of: id) ?? 99) + 1 : 99
            show(session, id, pane.id, in: tab, number: number, selected: onShow.contains(id), keyboard: several && split.focusedTab(members: members) == id)
            order.append(tab)
        }
        let kept = Set(order.map(ObjectIdentifier.init))
        for (id, tab) in tabs where !kept.contains(ObjectIdentifier(tab)) {
            tab.removeFromSuperview()
            tabs[id] = nil
        }
        content.setAccessibilityChildrenInNavigationOrder(order)
        let parts = model.shownParts
        right.show(parts.contains(.right), .right, on: "Hide the tab on the right", off: "Show a tab on the right")
        below.show(parts.contains(.below), .below, on: "Hide the tab below", off: "Show a tab below")
        let listens = model.dictation.session != nil, reads = model.reader.isReading
        dictate.show(listens ? "stop.circle.fill" : "mic", listens ? .systemRed : .secondaryLabelColor)
        dictate.name(listens ? DictationWords.stop : DictationWords.start, id: "dictate", help: listens ? DictationWords.stop : DictationWords.start + " into the terminal (⇧⌘D)")
        read.show(reads ? "stop.circle.fill" : "speaker.wave.2", reads ? .controlAccentColor : .secondaryLabelColor)
        read.isOn = reads || model.answerInFront != nil
        read.name(reads ? SpokenWords.stop : SpokenWords.start, id: "read-answer", help: reads ? SpokenWords.stop : read.isOn ? SpokenWords.start + " (⇧⌘R)" : SpokenWords.nothing)
        slide(slides) { place() }
        slides = false
        if front != pane.front {
            // Nothing to scroll from when the strip is new.
            let wasShown = front != nil
            front = pane.front
            if let tab = front.flatMap({ tabs[$0] }) { slide(wasShown) { bring(tab) } }
        }
    }

    private func show(_ session: SessionInfo, _ id: String, _ pane: String, in tab: TabView, number: Int, selected: Bool, keyboard: Bool) {
        let model = model
        let agent = session.agent ?? session.typedAgent ?? "shell", isPinned = model.tabLayout.isPinned(id)
        let marks = SessionMarks(session, model: model, driverSize: 9.5)
        tab.look = .init(
            title: session.displayName, symbol: Theme.symbol(for: agent), symbolColor: NSColor(Theme.accent(for: agent)), number: number <= 9 ? number : nil,
            isPinned: isPinned, isSelected: selected, hasKeyboard: keyboard)
        tab.marks = marks.shown
        tab.name(
            AgentStateMark.label(session.displayName, session), id: "tab-\(session.id)",
            help: nil)
        tab.help = (session.summary.map { "\(session.title): \($0)" } ?? session.title) + "\n" + (session.cwd as NSString).abbreviatingWithTildeInPath
        tab.setAccessibilityHelp(tab.help)
        tab.press = { model.selectTab(id: id) }
        tab.close.press = { model.requestEnd(session.id) }
        tab.contextMenu = { [weak self] in self?.menu(for: id, session: session.id, pane: pane) ?? [] }
        // The tab's menu opens under the pointer only: what it holds is
        // offered as the tab's own actions too, for VoiceOver and the tests.
        tab.setAccessibilityCustomActions(
            [
                action(TabSplitWords.left) { model.showTab(id, in: .main) }, action(TabSplitWords.right) { model.showTab(id, in: .right) },
                action(TabSplitWords.below) { model.showTab(id, in: .below) }, action("End Session") { model.requestEnd(session.id) },
                action("Close Other Tabs") { model.closeTabs(.init(keepTab: id, pane: pane)) }, action("Close All Tabs") { model.closeTabs(.init(pane: pane)) },
            ])
        tab.pickUp = { model.pickUpTab(id) }
        tab.letGo = { model.draggedTab = nil }
        tab.takes = { _ in model.draggedTab != nil && model.draggedTab != id ? .move : [] }
        tab.take = { [weak self] _ in
            guard let dragged = model.draggedTab else { return false }
            self?.slides = true
            model.moveTab(dragged, before: id)
            return true
        }
    }

    private func action(_ name: String, _ run: @escaping () -> Void) -> NSAccessibilityCustomAction {
        NSAccessibilityCustomAction(name: name) {
            run()
            return true
        }
    }

    /// Arranging it, where it is shown, and closing: this one, the others,
    /// or all, each with a different reach.
    private func menu(for id: String, session: SessionID, pane: String) -> [MenuEntry] {
        let model = model
        let isPinned = model.tabLayout.isPinned(id)
        let strip = model.stripTabs(of: model.paneLayout.pane(containing: id))
        let index = strip.firstIndex(of: id)
        let others = AppModel.CloseRequest(keepTab: id, pane: pane), all = AppModel.CloseRequest(pane: pane)
        let count = model.paneLayout.pane(pane)?.tabs.count ?? model.tabCount
        return [
            MenuEntry(title: isPinned ? "Unpin Tab" : "Pin Tab") { model.setTabPinned(id, !isPinned) },
            .separator,
            MenuEntry(title: "Move Left", isOn: index != nil && index != 0) { model.moveTab(id, by: -1) },
            MenuEntry(title: "Move Right", isOn: index != nil && index != strip.count - 1) { model.moveTab(id, by: 1) },
            .separator,
            MenuEntry(title: TabSplitWords.left) { model.showTab(id, in: .main) },
            MenuEntry(title: TabSplitWords.right) { model.showTab(id, in: .right) },
            MenuEntry(title: TabSplitWords.below) { model.showTab(id, in: .below) },
            .separator,
            MenuEntry(title: "End Session") { model.requestEnd(session) },
            // The dots say a question follows, which it does when a session
            // at work would end.
            MenuEntry(
                title: model.asksToClose(others) ? "Close Other Tabs…" : "Close Other Tabs", isOn: count > 1,
                help: "Close every other tab of this pane, ending the other sessions. Pinned tabs stay."
            ) { model.closeTabs(others) },
            MenuEntry(
                title: model.asksToClose(all) ? "Close All Tabs…" : "Close All Tabs", isOn: count > 0,
                help: "Close every tab of this pane, ending its sessions. Pinned tabs stay."
            ) { model.closeTabs(all) },
        ]
    }

    override func layout() {
        super.layout()
        let toggles: CGFloat = Dictation.isThere ? 126 : 98
        scroll.frame = NSRect(x: 0, y: 0, width: max(0, bounds.width - toggles), height: Self.height)
        right.frame = NSRect(x: bounds.width - 58, y: 7.5, width: 24, height: 22)
        below.frame = NSRect(x: bounds.width - 32, y: 7.5, width: 24, height: 22)
        read.frame = NSRect(x: bounds.width - 90, y: 7.5, width: 24, height: 22)
        dictate.frame = NSRect(x: bounds.width - 118, y: 7.5, width: 24, height: 22)
        line.frame = NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
        place()
    }

    private func slide(_ slides: Bool, _ change: () -> Void) {
        guard slides, window != nil else { return change() }
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.15
            $0.timingFunction = CAMediaTimingFunction(name: .easeOut)
            $0.allowsImplicitAnimation = true
            change()
        }
    }

    /// Scrolls no further than it takes to see all of a tab.
    private func bring(_ tab: TabView) {
        let clip = scroll.contentView, seen = clip.bounds
        let x = min(max(seen.minX, tab.frame.maxX + 8 - seen.width), max(0, tab.frame.minX - 8))
        guard x != seen.minX else { return }
        if NSAnimationContext.current.allowsImplicitAnimation { clip.animator().setBoundsOrigin(NSPoint(x: x, y: 0)) } else { clip.scroll(to: NSPoint(x: x, y: 0)) }
        scroll.reflectScrolledClipView(clip)
    }

    private func place() {
        var x: CGFloat = 8
        for tab in order {
            tab.frame = backingAlignedRect(NSRect(x: x, y: (Self.height - tab.height) / 2, width: tab.width, height: tab.height), options: .alignAllEdgesNearest)
            x += tab.width + 4
        }
        end.frame = NSRect(x: x, y: 6.5, width: 28, height: 24)
        content.frame = NSRect(x: 0, y: 0, width: max(x + 36, scroll.contentSize.width), height: Self.height)
    }
}

/// Scrolls sideways only. A wheel turns up and down: over the strip it moves
/// it sideways, as in a browser, or with a mouse there was no way to reach
/// the tabs past the edge. A trackpad's own sideways swipe is as it is.
private final class SidewaysScroll: NSScrollView {
    init() {
        super.init(frame: .zero)
        drawsBackground = false
        hasHorizontalScroller = false
        hasVerticalScroller = false
        horizontalScrollElasticity = .automatic
        verticalScrollElasticity = .none
        automaticallyAdjustsContentInsets = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func scrollWheel(with event: NSEvent) {
        let vertical = event.scrollingDeltaY
        guard abs(vertical) > abs(event.scrollingDeltaX), let document = documentView else { return super.scrollWheel(with: event) }
        let step = event.hasPreciseScrollingDeltas ? vertical : vertical * 12
        let furthest = max(0, document.frame.width - contentView.bounds.width)
        contentView.scroll(to: NSPoint(x: min(max(0, contentView.bounds.minX - step), furthest), y: 0))
        reflectScrolledClipView(contentView)
    }
}

private final class TabEnd: DragView {
    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    override var landingPlace: NSRect { NSRect(x: -3.25, y: bounds.midY - 10, width: 2.5, height: 20) }
}

private final class TabView: DragView {
    struct Look: Equatable {
        var title = ""
        var symbol = ""
        var symbolColor = NSColor.labelColor
        /// Its shortcut, Command and this; the first nine have one.
        var number: Int?
        var isPinned = false
        /// On show: the one tab shown, or one of several.
        var isSelected = false
        /// The one the keyboard is in, of several on show: a line under it.
        var hasKeyboard = false
    }

    let close = CloseMark(help: "End this session")
    var look = Look() { didSet { if look != oldValue { measure() } } }
    var marks: [SessionMarks.Shown] = [] { didSet { if marks != oldValue { measure() } } }
    private(set) var width: CGFloat = 0
    /// Its words and the room around them, or the × it has.
    var height: CGFloat { look.isPinned ? 25 : 28 }
    /// What the pointer reads where no mark or pin has words of its own.
    var help = "" { didSet { if help != oldValue { placeHelp() } } }
    private var symbol: NSImage?
    private var title: Words?
    private var trailing: Words?

    private static let gap: CGFloat = 6
    private static let widest: CGFloat = 190
    private static let pin = Symbols.image("pin.fill", 8.5, .regular, .tertiaryLabelColor)

    init() {
        super.init(frame: .zero)
        close.setAccessibilityElement(false)
        close.isHidden = true
        addSubview(close)
    }

    private func measure() {
        symbol = Symbols.image(look.symbol, 10.5, .semibold, look.symbolColor)
        title = Words(look.title, .systemFont(ofSize: 12, weight: look.isSelected ? .medium : .regular), look.isSelected ? .labelColor : .secondaryLabelColor)
        trailing = look.isPinned ? nil : look.number.map { Words("⌘\($0)", .monospacedSystemFont(ofSize: 10.5, weight: .regular), .tertiaryLabelColor) }
        let marked = marks.reduce(0) { $0 + $1.image.size.width + Self.gap }
        width = (10 + (symbol?.size.width ?? 0) + Self.gap + titleWidth + marked + Self.gap + trailingWidth + 6)
        setAccessibilitySelected(look.isSelected)
        setAccessibilityValue(look.hasKeyboard ? "has the keyboard" : "")
        needsLayout = true
        hoverChanged()
    }

    private var titleWidth: CGFloat { min(title?.size.width ?? 0, Self.widest) }
    private var trailingWidth: CGFloat { look.isPinned ? 14 : 22 }

    private func placeHelp() {
        var parts: [(from: CGFloat, to: CGFloat, words: String)] = []
        var x = 10 + (symbol?.size.width ?? 0) + Self.gap + titleWidth
        for mark in marks {
            if let words = mark.words { parts.append((x + Self.gap, x + Self.gap + mark.image.size.width, words)) }
            x += Self.gap + mark.image.size.width
        }
        if look.isPinned { parts.append((bounds.width - 6 - trailingWidth, bounds.width - 6, "Pinned. Closing many tabs at once leaves it open.")) }
        help(help, parts)
    }

    /// The close button takes the shortcut's place under the pointer, so the
    /// tab does not change width. A pinned tab shows a pin instead and is
    /// closed from its menu.
    override func hoverChanged() {
        close.isHidden = !isHovered || look.isPinned
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        placeHelp()
        close.setFrameOrigin(NSPoint(x: bounds.width - 6 - 11 - CloseMark.side / 2, y: (bounds.height - CloseMark.side) / 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        if look.isSelected || isHovered {
            NSColor(white: 1, alpha: look.isSelected ? 0.12 : 0.05).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
        var x: CGFloat = 10
        symbol?.draw(atX: x, middle: bounds.midY)
        x += (symbol?.size.width ?? 0) + Self.gap
        title?.draw(atX: x, middle: bounds.midY, width: titleWidth)
        x += titleWidth
        for mark in marks {
            mark.image.draw(atX: x + Self.gap, middle: bounds.midY)
            x += Self.gap + mark.image.size.width
        }
        let middle = bounds.width - 6 - trailingWidth / 2
        if look.isPinned {
            drawPin(at: middle)
        } else if !isHovered, let trailing {
            trailing.draw(atX: middle - trailing.size.width / 2, middle: bounds.midY)
        }
        if look.hasKeyboard {
            NSColor.controlAccentColor.withAlphaComponent(0.7).setFill()
            NSRect(x: 6, y: bounds.height - 1.5, width: bounds.width - 12, height: 1.5).fill()
        }
    }

    /// In the gap before it.
    override var landingPlace: NSRect { NSRect(x: -3.25, y: bounds.midY - 10, width: 2.5, height: 20) }

    private func drawPin(at x: CGFloat) {
        guard let pin = Self.pin else { return }
        NSGraphicsContext.saveGraphicsState()
        let turn = NSAffineTransform()
        turn.translateX(by: x, yBy: bounds.midY)
        turn.rotate(byDegrees: 45)
        turn.concat()
        pin.draw(atX: -pin.size.width / 2, middle: 0)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Turns the right or the lower part on and off.
private final class SplitToggle: PressView {
    private let symbol: String
    private var isShown = false { didSet { if isShown != oldValue { needsDisplay = true } } }

    init(symbol: String) {
        self.symbol = symbol
        super.init(frame: .zero)
        isButton = true
    }

    func show(_ isShown: Bool, _ part: SplitPart, on: String, off: String) {
        self.isShown = isShown
        name(isShown ? on : off, id: "split-\(part.rawValue)", help: isShown ? on + ". It keeps running, in the strip." : off)
        setAccessibilityValue(isShown ? "shown" : "hidden")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image = Symbols.image(symbol, 12, .regular, isShown ? .controlAccentColor : .secondaryLabelColor) else { return }
        image.draw(atX: (bounds.width - image.size.width) / 2, middle: bounds.midY)
    }
}

/// Starts and stops dictation, or reading aloud.
private final class SpeechButton: PressView {
    private var symbol = ""
    private var color = NSColor.secondaryLabelColor

    init() {
        super.init(frame: .zero)
        isButton = true
    }

    func show(_ symbol: String, _ color: NSColor) {
        guard symbol != self.symbol || color != self.color else { return }
        self.symbol = symbol
        self.color = color
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image = Symbols.image(symbol, 12.5, .regular, color) else { return }
        image.draw(atX: (bounds.width - image.size.width) / 2, middle: bounds.midY)
    }
}

import AgentTermProtocol
import AppKit

/// The list at the window's left in Sessions: the folders, each with its
/// sessions, agents and shells at one level.
final class FolderList: DragView {
    private let model: AppModel
    private let title = NSTextField(labelWithString: "FOLDERS")
    private let plus = AddFolderButton()
    private let scroll = NSScrollView()
    private let content = Ground()
    private let other = NSTextField(labelWithString: "OTHER")
    private let empty = NSTextField(wrappingLabelWithString: "No folders yet.\nAdd one to keep its agents together.")
    /// Room under the last folder to drop one at the end.
    private let end = ListRow()
    private var rows: [String: ListRow] = [:]
    /// The rows from the top, and the room each has above it.
    private var order: [(view: NSView, height: CGFloat, above: CGFloat)] = []

    /// A session was dropped: the rows slide to their new places.
    private var slides = false

    private static let headerHeight: CGFloat = 34

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        layer?.backgroundColor = NSColor.panel.cgColor
        setAccessibilityElement(false)
        for label in [title, other] {
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
        }
        empty.font = .preferredFont(forTextStyle: .callout)
        empty.textColor = .secondaryLabelColor
        plus.press = { model.addFolder() }
        scroll.documentView = content
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 10, right: 0)
        for view in [title, plus, scroll] { addSubview(view) }
        end.setAccessibilityElement(false)
        end.takes = { [weak self] in self?.folderOperation($0, before: nil) ?? [] }
        end.take = { [weak self] in self?.takeFolder($0, before: nil) ?? false }
        end.acceptDrops()
        // A folder dragged in from the Finder is added to the list.
        takes = { DragView.files($0).isEmpty ? [] : .copy }
        take = { [weak self] in self?.addFiles($0) ?? false }
        registerForDraggedTypes([.fileURL])
        update()
    }

    override func targetChanged() {}
    override func hoverChanged() {}

    // MARK: What it shows

    func update() {
        var used: Set<String> = []
        order = []
        for folder in model.folders {
            let row = row("folder " + folder.path, &used)
            show(folder, in: row)
            order.append((row, 28, order.isEmpty ? 4 : 6))
            addSessions(model.sessions(in: folder), loose: false, &used)
        }
        if !model.folders.isEmpty { order.append((end, 18, 2)) }
        let loose = model.looseSessions
        if !loose.isEmpty {
            order.append((other, 14, 16))
            addSessions(model.inTabOrder(loose), loose: true, &used, first: 6)
        }
        if model.folders.isEmpty, loose.isEmpty { order.append((empty, 0, 6)) }
        for (key, row) in rows where !used.contains(key) {
            row.removeFromSuperview()
            rows[key] = nil
        }
        let shown = order.map(\.view)
        for view in [end, other, empty] as [NSView] where !shown.contains(view) { view.removeFromSuperview() }
        for view in shown where view.superview !== content { content.addSubview(view) }
        // VoiceOver goes through them as they are seen.
        content.setAccessibilityChildrenInNavigationOrder(shown)
        guard slides, window != nil else { return place() }
        slides = false
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.15
            $0.timingFunction = CAMediaTimingFunction(name: .easeOut)
            $0.allowsImplicitAnimation = true
            place()
        }
    }

    private func row(_ key: String, _ used: inout Set<String>) -> ListRow {
        used.insert(key)
        if let row = rows[key] { return row }
        let row = ListRow()
        row.acceptDrops()
        rows[key] = row
        return row
    }

    private func addSessions(_ sessions: [SessionInfo], loose: Bool, _ used: inout Set<String>, first: CGFloat = 2) {
        for (index, session) in sessions.enumerated() {
            let row = row("session \(session.id)", &used)
            show(session, loose: loose, in: row)
            order.append((row, loose ? 39 : 25, index == 0 ? first : 2))
        }
    }

    private func show(_ folder: Folder, in row: ListRow) {
        let model = model
        // Sessions of this folder whose agent waits for the user.
        let waiting = model.sessions.filter { $0.cwd == folder.path && $0.state?.isWaiting == true }.count
        // Picked itself (#152): not an item of it, which its panes still show.
        let selected = model.listPicked == folder.path
        row.look = .init(
            title: folder.name, titleFont: .systemFont(ofSize: 13, weight: .medium), titleCut: .byTruncatingMiddle, symbol: "folder.fill", symbolSize: 12,
            symbolWeight: .regular, symbolColor: model.selectedFolder == folder.path ? .controlAccentColor : .secondaryLabelColor, symbolWidth: nil, gap: 7, leading: 6,
            trailing: 6, markLeading: 2, selected: selected)
        let waits = waiting == 1 ? "A session waits for you" : "\(waiting) sessions wait for you"
        let mark = waiting > 0 ? Symbols.image(AgentCard.Kind.waitingSymbol, 10, .regular, .systemOrange) : nil
        row.marks = mark.map { [.init(image: $0, words: waits)] } ?? []
        row.help = folder.path
        row.name(
            "\(folder.name), folder" + (waiting == 0 ? "" : waiting == 1 ? ", a session waits" : ", \(waiting) sessions wait"), id: "folder-" + folder.path,
            help: nil)
        row.setAccessibilityHelp(folder.path)
        row.landsAbove = 4
        row.press = {
            model.selectedFolder = folder.path
            // Its panes, as they were left (#69), or its launch screen; the
            // list's mark is the folder's own (#152).
            model.showProject(folder.path)
            model.listPicked = folder.path
        }
        row.closes("Remove from List") { model.remove(folder) }
        row.contextMenu = {
            // A folder of another Mac is not in this Mac's Finder.
            let finder: [MenuEntry] =
                model.isRemote ? [] : [MenuEntry(title: "Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path) }, .separator]
            return finder + [
                MenuEntry(title: "Move Up", isOn: model.folders.first != folder) { model.moveFolder(folder, by: -1) },
                MenuEntry(title: "Move Down", isOn: model.folders.last != folder) { model.moveFolder(folder, by: 1) },
                .separator,
                MenuEntry(title: "Remove from List") { model.remove(folder) },
            ]
        }
        row.pickUp = {
            model.draggedTab = nil
            model.draggedFolder = folder.path
        }
        row.letGo = { model.draggedFolder = nil }
        row.takes = { [weak self] in self?.folderOperation($0, before: folder.path) ?? [] }
        row.take = { [weak self] in self?.takeFolder($0, before: folder.path) ?? false }
    }

    private func show(_ session: SessionInfo, loose: Bool, in row: ListRow) {
        let model = model
        let id = TabID.session(session), agent = session.agent ?? session.typedAgent ?? "shell"
        let selected = model.listPicked == nil && model.selectedSession == session.id
        let marks = SessionMarks(session, model: model, driverSize: 10)
        row.look = .init(
            title: session.displayName, titleFont: .systemFont(ofSize: 12.5), titleCut: .byTruncatingTail,
            detail: loose ? (session.cwd as NSString).abbreviatingWithTildeInPath : nil, symbol: Theme.symbol(for: agent), symbolSize: 10.5, symbolWeight: .semibold,
            symbolColor: NSColor(Theme.accent(for: agent)), symbolWidth: 14, gap: 8, leading: loose ? 8 : 24, trailing: 8, markLeading: 22, selected: selected)
        row.marks = marks.shown
        row.help = session.summary.map { "\(session.title): \($0)" } ?? session.title
        row.name(
            AgentStateMark.label("\(session.displayName), session", session), id: "session-\(session.id)",
            help: nil)
        row.setAccessibilityHelp(row.help)
        row.press = { model.select(session: session) }
        // Asks first, as everything that ends a session does.
        row.closes("End this session", action: nil) { model.requestEnd(session.id) }
        row.contextMenu = {
            // Among the tabs of its strip.
            let shown = model.tabs(in: model.project(ofTab: id))
            let index = shown.firstIndex(of: id)
            return [
                MenuEntry(title: "Move Up", isOn: index != nil && index != 0) { if let index { model.moveTab(id, before: shown[index - 1]) } },
                MenuEntry(title: "Move Down", isOn: index != nil && index != shown.count - 1) { if let index { model.tabLayout.move(id, after: shown[index + 1]) } },
                .separator,
                MenuEntry(title: model.tabLayout.isPinned(id) ? "Unpin" : "Pin") { model.setTabPinned(id, !model.tabLayout.isPinned(id)) },
                .separator,
                MenuEntry(title: "End Session") { model.requestEnd(session.id) },
            ]
        }
        // Dragged onto another it goes before it: the same move as dragging
        // its tab in the strip. It takes on the place it lands in, pinned or
        // not, and the phones see the new order.
        row.pickUp = { model.pickUpTab(id) }
        row.letGo = { model.draggedTab = nil }
        row.takes = { info in
            guard model.draggedFolder == nil else { return [] }
            // A folder dragged in from the Finder is taken anywhere.
            guard let dragged = model.draggedTab else { return DragView.files(info).isEmpty ? [] : .copy }
            return dragged != id ? .move : []
        }
        row.take = { [weak self] info in
            guard let dragged = model.draggedTab else { return self?.addFiles(info) ?? false }
            self?.slides = true
            model.moveTab(dragged, before: id)
            return true
        }
    }

    // MARK: Folders dropped on it

    /// A folder of the list dropped on another goes before it, nil being the
    /// end of the list. One dragged in from the Finder is added.
    private func folderOperation(_ info: NSDraggingInfo, before: String?) -> NSDragOperation {
        if let dragged = model.draggedFolder { return dragged == before ? [] : .move }
        return model.draggedTab == nil && !Self.files(info).isEmpty ? .copy : []
    }

    private func takeFolder(_ info: NSDraggingInfo, before: String?) -> Bool {
        guard let path = model.draggedFolder else { return addFiles(info) }
        model.moveFolder(path, before: before)
        return true
    }

    private func addFiles(_ info: NSDraggingInfo) -> Bool {
        let files = Self.files(info)
        model.addFolders(files)
        return !files.isEmpty
    }

    // MARK: Where it all goes

    override func layout() {
        super.layout()
        title.sizeToFit()
        title.setFrameOrigin(NSPoint(x: 12, y: 12))
        plus.frame = NSRect(x: bounds.width - 29.5, y: 10, width: 18, height: 18)
        scroll.frame = NSRect(x: 0, y: Self.headerHeight, width: bounds.width, height: max(0, bounds.height - Self.headerHeight))
        place()
    }

    private func place() {
        let width = scroll.contentSize.width
        var y: CGFloat = 0
        for (view, height, above) in order {
            y += above
            let inset: CGFloat = view is ListRow ? 8 : 12
            var height = height
            if view === empty {
                let fits = empty.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(0, width - 2 * inset), height: 10_000))
                height = (fits?.height ?? 0).rounded(.up)
            }
            view.frame = NSRect(x: inset, y: y, width: max(0, width - 2 * inset), height: height)
            y += height
        }
        content.frame = NSRect(x: 0, y: 0, width: width, height: y)
    }
}

private final class AddFolderButton: PressView {
    init() {
        super.init(frame: .zero)
        name("Add", id: "plus", help: "Add a folder")
        isButton = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image = Symbols.image("plus", 12, .semibold, .secondaryLabelColor) else { return }
        image.draw(atX: (bounds.width - image.size.width) / 2, middle: bounds.midY)
    }
}

/// A folder or a session in the list.
final class ListRow: DragView {
    struct Look: Equatable {
        var title = ""
        var titleFont = NSFont.systemFont(ofSize: 13)
        var titleCut = NSLineBreakMode.byTruncatingTail
        /// A second line under the title, cut at its start.
        var detail: String?
        var symbol = ""
        var symbolSize: CGFloat = 12
        var symbolWeight = NSFont.Weight.regular
        var symbolColor = NSColor.labelColor
        /// The width the symbol is centred in; its own when nil.
        var symbolWidth: CGFloat?
        var gap: CGFloat = 7
        var leading: CGFloat = 6
        var trailing: CGFloat = 6
        /// Where the line that says something would land here begins.
        var markLeading: CGFloat = 2
        var selected = false
    }

    var look = Look() {
        didSet {
            guard look != oldValue else { return }
            title = Words(look.title, look.titleFont, .labelColor, cut: look.titleCut)
            detail = look.detail.map { Words($0, .systemFont(ofSize: 10.5), .secondaryLabelColor, cut: .byTruncatingHead) }
            setAccessibilitySelected(look.selected)
            needsDisplay = true
        }
    }
    var marks: [SessionMarks.Shown] = [] {
        didSet {
            guard marks != oldValue else { return }
            needsDisplay = true
            needsLayout = true
        }
    }
    /// What the pointer reads where no mark has words of its own.
    var help = "" { didSet { if help != oldValue { needsLayout = true } } }
    /// How far above it the line is that says something will land before it.
    var landsAbove: CGFloat = 0

    override var landingPlace: NSRect { NSRect(x: look.markLeading, y: -landsAbove, width: bounds.width - look.markLeading - 2, height: 2.5) }

    private var title: Words?
    private var detail: Words?
    private var close: CloseMark?
    private var closeHelp = ""
    private var closing: (() -> Void)?

    /// The × it has under the pointer; the same is an action of VoiceOver's
    /// menu, by the name it has there, when it has one.
    func closes(_ help: String, _ closing: @escaping () -> Void) { closes(help, action: help, closing) }

    func closes(_ help: String, action: String?, _ closing: @escaping () -> Void) {
        closeHelp = help
        self.closing = closing
        setAccessibilityCustomActions(
            action.map { name in
                [
                    NSAccessibilityCustomAction(name: name) {
                        closing()
                        return true
                    }
                ]
            })
    }

    override func hoverChanged() {
        needsDisplay = true
        if isHovered, let closing {
            let mark = CloseMark(help: closeHelp)
            mark.press = closing
            mark.setAccessibilityElement(false)
            close = mark
            addSubview(mark)
            needsLayout = true
        } else {
            close?.removeFromSuperview()
            close = nil
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        if press != nil { help(help, markPlaces.compactMap { place in place.mark.words.map { (place.x, place.x + place.mark.image.size.width, $0) } }) }
        close?.setFrameOrigin(NSPoint(x: bounds.width - look.trailing - CloseMark.side, y: (bounds.height - CloseMark.side) / 2))
    }

    /// The marks from the right, each with its left edge.
    private var markPlaces: [(mark: SessionMarks.Shown, x: CGFloat)] {
        var right = bounds.width - look.trailing
        if close != nil { right -= CloseMark.side + look.gap }
        return marks.reversed().map { mark in
            let x = right - mark.image.size.width
            right = x - look.gap
            return (mark, x)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if look.selected || isHovered && press != nil {
            NSColor(white: 1, alpha: look.selected ? 0.11 : 0.05).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        var right = bounds.width - look.trailing
        if close != nil { right -= CloseMark.side + look.gap }
        for (mark, x) in markPlaces {
            mark.image.draw(atX: x, middle: bounds.midY)
            right = x - look.gap
        }
        var x = look.leading
        if let symbol = Symbols.image(look.symbol, look.symbolSize, look.symbolWeight, look.symbolColor) {
            let width = look.symbolWidth ?? symbol.size.width
            symbol.draw(atX: x + (width - symbol.size.width) / 2, middle: bounds.midY)
            x += width + look.gap
        }
        let room = max(0, right - x)
        if let detail {
            title?.draw(atX: x, middle: bounds.midY - 7, width: room)
            detail.draw(atX: x, middle: bounds.midY + 8, width: room)
        } else {
            title?.draw(atX: x, middle: bounds.midY, width: room)
        }
    }
}

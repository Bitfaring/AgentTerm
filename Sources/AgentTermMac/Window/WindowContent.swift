import AgentTermProtocol
import AppKit
import SwiftUI

/// All that is in the window: the bar of places, the place's list, and the
/// middle, with the list's width dragged between the two.
final class WindowContent: Ground, NSSplitViewDelegate {
    private let model: AppModel
    private let places: PlacesBar
    private let line = Ground(.hairline)
    private let split = NSSplitView()
    private let list: ListPlace
    private let middle: MiddlePlace

    private static let listWidth: ClosedRange<CGFloat> = 210...380
    private static let middleWidth: CGFloat = 420

    init(model: AppModel, questions: WindowQuestions) {
        self.model = model
        places = PlacesBar(model: model)
        list = ListPlace(model: model)
        middle = MiddlePlace(model: model, questions: questions)
        super.init(.canvas)
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.addSubview(list)
        split.addSubview(middle)
        for view in [places, line, split] { addSubview(view) }
        update()
    }

    func update() {
        places.update()
        if model.showSidebar, list.superview == nil {
            split.addSubview(list, positioned: .below, relativeTo: middle)
            split.adjustSubviews()
            placeList(list.lastWidth)
        } else if !model.showSidebar, list.superview != nil {
            list.lastWidth = list.frame.width
            list.removeFromSuperview()
            split.adjustSubviews()
        }
        if model.showSidebar { list.update() }
        middle.update()
    }

    /// What of it shows what is in front, and nothing else (#178).
    func updateFront() {
        if model.showSidebar { list.update() }
        middle.updateFront()
    }

    private func placeList(_ width: CGFloat) {
        guard list.superview != nil, split.bounds.width > 0 else { return }
        split.setPosition(min(max(width, Self.listWidth.lowerBound), Self.listWidth.upperBound), ofDividerAt: 0)
    }

    override func layout() {
        super.layout()
        // Under the header.
        let top = window.map { bounds.height - $0.contentLayoutRect.maxY } ?? 0, height = max(0, bounds.height - top)
        places.frame = NSRect(x: 0, y: top, width: PlacesBar.width, height: height)
        line.frame = NSRect(x: PlacesBar.width, y: top, width: 1, height: height)
        let isFirst = split.bounds.width == 0
        split.frame = NSRect(x: PlacesBar.width + 1, y: top, width: max(0, bounds.width - PlacesBar.width - 1), height: height)
        if isFirst { placeList(list.lastWidth) }
    }

    // MARK: The list's width

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { Self.listWidth.lowerBound }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        min(Self.listWidth.upperBound, splitView.bounds.width - Self.middleWidth)
    }

    /// A wider window gives its room to the middle.
    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool { view !== list }
}

/// The list at the window's left: the place's own.
private final class ListPlace: Ground {
    private let model: AppModel
    private var folders: FolderList?
    private var settings: NSView?
    var lastWidth: CGFloat = 210

    init(model: AppModel) {
        self.model = model
        super.init(.panel)
        update()
    }

    func update() {
        if model.place == .sessions {
            settings?.removeFromSuperview()
            settings = nil
            if folders == nil {
                let list = FolderList(model: model)
                folders = list
                addSubview(list)
            }
            folders?.update()
        } else {
            folders?.removeFromSuperview()
            folders = nil
            if settings == nil {
                let list = settingsView(SettingsSections(), model)
                settings = list
                addSubview(list)
            }
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        folders?.frame = bounds
        settings?.frame = bounds
    }
}

/// Settings are still made with SwiftUI: when they are opened, and let go
/// of when they are left.
@MainActor
private func settingsView(_ view: some View, _ model: AppModel) -> NSView {
    let host = NSHostingView(rootView: view.environmentObject(model).environmentObject(model.front).preferredColorScheme(.dark))
    host.sizingOptions = []
    return host
}

/// The middle of the window: what stopped, and the terminals with the place
/// over them and the agents' notices floating over both.
private final class MiddlePlace: Ground {
    private let model: AppModel
    private let banners: BannerStack
    private var project: ProjectPlace?
    private var reaching: ReachingPlace?
    private var settings: NSView?
    private let notices: FloatingNoticeStack
    // periphery:ignore - held for as long as the notices are to follow the model
    private var noticesObserver: ModelObserver?

    init(model: AppModel, questions: WindowQuestions) {
        self.model = model
        banners = BannerStack(model: model, questions: questions)
        notices = FloatingNoticeStack(model: model)
        super.init(.canvas)
        addSubview(banners)
        addSubview(notices)
        // A notice that comes or goes draws the stack again and nothing else.
        noticesObserver = ModelObserver([model.notices.objectWillChange]) { [weak self] in self?.notices.update() }
        update()
    }

    func update() {
        banners.update()
        showTheHosts()
        showSettings()
        notices.update()
        needsLayout = true
    }

    func updateFront() {
        project?.update()
        needsLayout = true
    }

    private func showTheHosts() {
        if model.status == .connected {
            reaching?.removeFromSuperview()
            reaching = nil
            if project == nil {
                let place = ProjectPlace(model: model)
                project = place
                addSubview(place, positioned: .above, relativeTo: banners)
            } else {
                project?.update()
            }
        } else {
            project?.removeFromSuperview()
            project = nil
            if reaching == nil {
                let place = ReachingPlace(model: model)
                reaching = place
                addSubview(place, positioned: .above, relativeTo: banners)
            }
            reaching?.update()
        }
    }

    /// Settings over the terminals rather than in their place, which would
    /// start them again when left.
    private func showSettings() {
        let isShown = model.place == .settings
        project?.isHidden = isShown
        reaching?.isHidden = isShown
        if isShown, settings == nil {
            let pane = settingsView(SettingsPane(), model)
            settings = pane
            addSubview(pane, positioned: .below, relativeTo: notices)
        } else if !isShown {
            settings?.removeFromSuperview()
            settings = nil
        }
    }

    override func layout() {
        super.layout()
        banners.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 0)
        let above = banners.height
        banners.frame.size.height = above
        let room = NSRect(x: 0, y: above, width: bounds.width, height: max(0, bounds.height - above))
        project?.frame = room
        reaching?.frame = room
        settings?.frame = room
        // Under the strip of tabs, not on it: what is clicked there stays
        // reachable (#225).
        let strip = model.place == .sessions && model.selectedSession != nil ? TabStrip.height : 0
        notices.frame = NSRect(x: 0, y: above + strip, width: bounds.width, height: max(0, room.height - strip))
    }
}

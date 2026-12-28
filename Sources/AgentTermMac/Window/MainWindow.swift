import AgentTermProtocol
import AgentTermTerminal
import AppKit

/// The app's window. Made when it is opened and let go of when it is
/// closed: while the app is in the menu bar only, nothing of it is kept.
@MainActor
final class MainWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let model: AppModel
    private let sheets: WindowSheets
    private let questions: WindowQuestions
    private let toolbar: WindowToolbar
    private let content: WindowContent
    private var header: NSKeyValueObservation?
    // periphery:ignore - held for as long as the window is to follow the model
    private var observer: ModelObserver?
    // periphery:ignore - the same, for what is in front
    private var frontObserver: ModelObserver?
    private var handoff: NSUserActivity?
    /// Called once it is closed.
    private let closed: () -> Void

    static let defaultSize = NSSize(width: 1440, height: 860)
    /// With the header, 52 points high.
    static let minimumSize = NSSize(width: 940, height: 592)

    init(model: AppModel, closed: @escaping () -> Void) {
        self.model = model
        self.closed = closed
        window = NSWindow(
            // The content goes under the header, which it leaves room for:
            // otherwise macOS takes the header off a window's height when it
            // saves its place, and the windows earlier versions saved would
            // open higher than they were left.
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true)
        sheets = WindowSheets(model: model, window: window)
        questions = WindowQuestions(model: model, window: window)
        toolbar = WindowToolbar(model: model)
        content = WindowContent(model: model, questions: questions)
        super.init()
        window.title = AppChannel.current.appName
        window.titleVisibility = .hidden
        window.identifier = NSUserInterfaceItemIdentifier("main")
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = NSApp.isFullKeyboardAccessEnabled
        window.tabbingMode = .disallowed
        window.isExcludedFromWindowsMenu = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = TerminalStyle.background
        window.toolbar = toolbar.toolbar
        window.toolbarStyle = .unified
        window.contentView = content
        window.delegate = self
        // Not `minSize`, to which macOS adds the header.
        window.contentMinSize = Self.minimumSize
        window.setFrame(NSRect(origin: .zero, size: Self.defaultSize), display: false)
        window.center()
        // Where it was left, on the display it was left on; the name is the
        // one earlier versions saved it under. Placed again after macOS did,
        // which keeps to the display the window is on already.
        let left = UserDefaults.standard.string(forKey: "NSWindow Frame main")
        window.setFrameAutosaveName("main")
        let place = (left ?? "").split(separator: " ").prefix(4).compactMap { Double($0) }
        if place.count == 4 {
            let frame = NSRect(x: place[0], y: place[1], width: place[2], height: place[3])
            if NSScreen.screens.contains(where: { $0.visibleFrame.contains(frame) }) { window.setFrame(frame, display: false) }
        }
        // The header's height, which is another one in full screen.
        header = window.observe(\.contentLayoutRect) { [content] _, _ in MainActor.assumeIsolated { content.needsLayout = true } }
        observer = ModelObserver([model.objectWillChange]) { [weak self] in self?.update() }
        // What is in front is told of apart: only what shows it is brought
        // up to date (#178).
        frontObserver = ModelObserver([model.front.objectWillChange]) { [weak self] in
            self?.content.updateFront()
            self?.offerHandoff()
        }
        update()
    }

    func show(behind: Bool) {
        if behind { window.orderFrontRegardless() } else { window.makeKeyAndOrderFront(nil) }
        model.terminalScale = window.backingScaleFactor
        // A sheet asked for before the window was there.
        sheets.update()
    }

    private func update() {
        toolbar.update()
        content.update()
        sheets.update()
        questions.update()
        offerHandoff()
    }

    /// Offers the session in front to the iPhone.
    private func offerHandoff() {
        guard let session = model.handoff else {
            handoff?.invalidate()
            handoff = nil
            return
        }
        if let handoff, SessionHandoff(handoff.userInfo) == session { return }
        handoff?.invalidate()
        let activity = NSUserActivity(activityType: SessionHandoff.activityType)
        activity.title = AppChannel.current.appName
        activity.userInfo = session.userInfo
        activity.isEligibleForHandoff = true
        activity.becomeCurrent()
        handoff = activity
    }

    func windowDidChangeBackingProperties(_ notification: Notification) { model.terminalScale = window.backingScaleFactor }
    func windowDidDeminiaturize(_ notification: Notification) { sheets.update() }

    func windowWillClose(_ notification: Notification) {
        header = nil
        observer = nil
        frontObserver = nil
        handoff?.invalidate()
        window.toolbar = nil
        window.contentView = nil
        closed()
    }
}

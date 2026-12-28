import AppKit
import SwiftUI

/// The sheets of the window, the parts of it still made with SwiftUI: each
/// is made when it is opened and let go of when it is closed.
@MainActor
final class WindowSheets {
    private let model: AppModel
    private unowned let window: NSWindow
    private var shown: (id: String, sheet: NSWindow)?

    init(model: AppModel, window: NSWindow) {
        self.model = model
        self.window = window
    }

    /// The one the model asks for: the first, when it asks for several.
    private var wanted: (id: String, view: AnyView)? {
        if model.showPairing { return ("pairing", AnyView(PairingView(port: model.hostPort))) }
        if model.showPairMac { return ("pair-mac", AnyView(PairMacSheet())) }
        if model.showOnboarding { return ("onboarding", AnyView(OnboardingView())) }
        if model.showBrowseFolders { return ("browse-folders", AnyView(BrowseFoldersSheet())) }
        if let guide = model.installGuide { return ("install-\(guide.agent)", AnyView(AgentInstallSheet(guide: guide))) }
        return nil
    }

    func update() {
        let wanted = wanted
        guard wanted?.id != shown?.id else { return }
        if let sheet = shown?.sheet {
            shown = nil
            window.endSheet(sheet)
            sheet.contentViewController = nil
        }
        // On a window that is not shown yet a sheet begins and is never seen.
        guard let wanted, window.isVisible else { return }
        let content = NSHostingController(rootView: wanted.view.environmentObject(model).environmentObject(model.front).preferredColorScheme(.dark))
        content.sizingOptions = [.preferredContentSize]
        let sheet = NSWindow(contentViewController: content)
        sheet.styleMask = [.titled, .fullSizeContentView]
        sheet.titleVisibility = .hidden
        sheet.titlebarAppearsTransparent = true
        sheet.isReleasedWhenClosed = false
        sheet.appearance = NSAppearance(named: .darkAqua)
        shown = (wanted.id, sheet)
        window.beginSheet(sheet)
    }
}

import AgentTermCore
import AgentTermKit
import Observation
import UIKit

/// A screen over the list of computers.
enum Spot: Hashable {
    case computer
    case terminal
    /// What a plugin shows.
    case page(String)
}

enum Sheet: Identifiable {
    case options, folders, scanner
    var id: Self { self }
}

/// What the user chose on this device: how the terminal looks, and the folders of each computer.
struct Preferences: Codable, Equatable {
    static let usualFontSize = 12.0
    static let fontSizes = 6.0...32.0
    private static let mostRecent = 8

    var fontSize = usualFontSize { didSet { fontSize = fontSize.clamped(to: Self.fontSizes) } }
    var cursor = CursorShape.block
    var blinks = true
    /// On until the user turns it off; iOS asks them too.
    var wantsNotices = true
    /// The folder to work in on each computer: chosen once, and kept.
    var folders: [String: String] = [:]
    /// The last one first.
    var recent: [String: [String]] = [:]

    mutating func work(in folder: String, on computer: String) {
        folders[computer] = folder
        let others = recent[computer, default: []].filter { !Folders.isSame($0, folder) }
        recent[computer] = Array(([folder] + others).prefix(Self.mostRecent))
    }

    mutating func forget(folder: String, on computer: String) {
        recent[computer]?.removeAll { $0 == folder }
        if folders[computer] == folder { folders[computer] = nil }
    }

    mutating func forget(computer: String) {
        folders[computer] = nil
        recent[computer] = nil
    }
}

/// What the app does with what the core says and the user asks for: the same as the Android app.
@MainActor
@Observable
final class PhoneModel {
    static let shared = PhoneModel()

    struct Asked {
        let link: String
        let name: String
    }

    private(set) var state = CoreState()
    private(set) var path: [Spot] = []
    var preferences: Preferences { didSet { keep(oldValue) } }
    var sheet: Sheet? { didSet { if oldValue == .folders, sheet != .folders { stoppedChoosing() } } }
    /// A link that was opened, and waits for the user to agree.
    var linkToPair: Asked?
    /// Control and Alt of the row of keys: they count for the next key only.
    var held: Modifiers = []
    private(set) var written = Written()
    private(set) var hidden: Set<String> = []

    @ObservationIgnored private(set) var core: Core?
    @ObservationIgnored weak var terminal: PhoneTerminalView?
    /// The plugins' pages that lie over the screen, the one seen last. The others keep what they show.
    @ObservationIgnored private var pages: [String] = []
    /// What was to start, and waits for a folder.
    @ObservationIgnored private var wanted: Start?
    /// For what covers the screens to be gone.
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private let file: URL?

    /// Without a command it is a shell.
    struct Start {
        var command: String?
        var title: String?

        init(_ launcher: Launcher?) { (command, title) = (launcher?.command, launcher?.title) }
    }

    private init() {
        file = Core.folder?.appendingPathComponent("phone.json")
        let kept = file.flatMap { try? Data(contentsOf: $0) }
        preferences = kept.flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) } ?? Preferences()
    }

    func start() {
        guard core == nil, var folder = Core.folder else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // The tokens of the paired computers are this device's own.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        } catch {
            NSLog("AgentTerm: its folder could not be made ready: \(error)")
        }
        let device = UIDevice.current
        let kind = device.userInterfaceIdiom == .pad ? ATDeviceIpad : ATDeviceIphone
        core = Core(folder: folder, device: device.name, kind: kind, hasHost: false) { [weak self] state, screen in
            if state { self?.changed() }
            if screen { self?.terminal?.read() }
        }
        act("setCursor", String(preferences.cursor.style))
        changed()
        if state.status == .idle, let last = state.computers.last { act("connect", last.id) }
    }

    private func keep(_ before: Preferences) {
        guard preferences != before else { return }
        if preferences.cursor != before.cursor { act("setCursor", String(preferences.cursor.style)) }
        guard let file else { return }
        do {
            try JSONEncoder().encode(preferences).write(to: file, options: .atomic)
        } catch {
            NSLog("AgentTerm: what was chosen could not be kept: \(error)")
        }
    }

    // The core

    private func changed() {
        guard let core else { return }
        let before = state
        do {
            state = try core.state()
        } catch {
            // A mistake of ours: what the core shows and what is read here are not the same.
            NSLog("AgentTerm: the core's state could not be read: \(error)")
            return
        }
        if state.contents != before.contents { written.follow(state.contents) }
        if state.current != before.current { closePages() }
        if state.isConnected {
            let there = pages.filter { page in state.views.contains { $0.id == page } }
            if there != pages { turn(to: there) }
        }
        // Something the user did in one page leads to another. They may have left the pages since.
        if state.revealed != before.revealed, let view = state.revealed?.view, !pages.isEmpty { push(view) }
        if sheet == .folders, !state.isConnected { sheet = nil }
        hidden = hidden.filter { id in state.notices.contains { $0.id == id } }
        follow()
        if state.shown != before.shown { held = [] }
        terminal?.sessionChanged()
        Notices.shared.follow(state)
    }

    /// The screens there are, by what the core and the pages say.
    private func follow() {
        var path: [Spot] = []
        if state.current != nil {
            path.append(.computer)
            if state.shown != nil { path.append(.terminal) }
            path += pages.map(Spot.page)
        }
        guard path != self.path else { return }
        // SwiftUI loses a screen that is opened while an alert or a sheet is still on its way out.
        if path.count > self.path.count, Self.isCovered {
            guard waiting == nil else { return }
            waiting = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                self?.waiting = nil
                self?.follow()
            }
            return
        }
        self.path = path
    }

    private static var isCovered: Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.contains { $0.keyWindow?.rootViewController?.presentedViewController != nil }
    }

    /// The user went back, by however many screens.
    func go(to path: [Spot]) {
        guard path.count < self.path.count else { return }
        let left = self.path.dropFirst(path.count)
        self.path = path
        let pages = path.compactMap { if case .page(let view) = $0 { view } else { nil } }
        if pages != self.pages { turn(to: pages) }
        if left.contains(.computer) {
            act("disconnect")
        } else if left.contains(.terminal) {
            act("close")
        }
        changed()
    }

    func act(_ name: String, _ value: String? = nil) { core?.act(name, value) }

    /// While it is connecting, why it cannot is said on the screen itself.
    var said: String? {
        if let problem = state.adding?.problem { return problem }
        return state.status == .connecting && state.computer != nil ? nil : state.message
    }

    func wasRead() { act(state.adding?.problem == nil ? "dismiss" : "cancelPair") }

    // Computers

    var isPairing: Bool { state.adding.map { $0.problem == nil } ?? false }

    func pair(_ link: String) {
        sheet = nil
        linkToPair = nil
        act("pair", link.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The link may be anybody's: the user still says to pair.
    func asked(toPair link: String) {
        let items = URLComponents(string: link)?.queryItems
        sheet = nil
        linkToPair = Asked(link: link, name: Words.pairQuestion(items?.first { $0.name == "name" }?.value ?? "?"))
    }

    func forget(_ computer: Computer) {
        act("forget", computer.id)
        preferences.forget(computer: computer.id)
    }

    // Sessions and folders

    var folder: String? { state.current.flatMap { preferences.folders[$0] } }
    var recent: [String] { state.current.flatMap { preferences.recent[$0] } ?? [] }

    func open(_ session: SessionID) {
        closePages()
        if state.shown != session { core?.open(session) }
        changed()
    }

    /// Nothing starts before a folder is chosen.
    func start(_ launcher: Launcher?) {
        let start = Start(launcher)
        guard let folder else { return chooseFolder(for: start) }
        core?.create(command: start.command, title: start.title, folder: folder)
    }

    /// In the folder of the session on screen.
    func startBeside(_ launcher: Launcher?) {
        let start = Start(launcher)
        core?.create(command: start.command, title: start.title, folder: nil)
    }

    func chooseFolder(for start: Start? = nil) {
        wanted = start
        sheet = .folders
        act("listFolders")
    }

    func work(in folder: String) {
        guard let computer = state.current else { return }
        let start = wanted
        sheet = nil
        preferences.work(in: folder, on: computer)
        if let start { core?.create(command: start.command, title: start.title, folder: folder) }
    }

    private func stoppedChoosing() {
        wanted = nil
        act("endListing")
    }

    // Pages

    /// Those that no other view leads to.
    var views: [PluginView] { state.views.filter { $0.area != .center } }

    func show(_ view: String) {
        pages = []
        push(view)
        follow()
    }

    private func push(_ view: String) { turn(to: pages.filter { $0 != view } + [view]) }

    private func closePages() { if !pages.isEmpty { turn(to: []) } }

    private func turn(to pages: [String]) {
        self.pages = pages
        core?.act("showViews", json: pages)
    }

    func write(_ text: String, in field: String, of view: String) { written.write(text, in: field, of: view) }

    func act(in view: String, _ action: String, isOn: Bool? = nil) {
        core?.act("inView", json: InView(view: view, action: action, isOn: isOn, inputs: written.all(of: view)))
    }

    // Notices

    /// Questions of sessions that are not on screen.
    var questions: [Notice] {
        state.notices.filter { $0.isQuestion && ($0.session == nil || $0.session != state.open) && !hidden.contains($0.id) }
    }

    func hide(_ notice: Notice) { hidden.insert(notice.id) }

    func answer(_ notice: String, action: String? = nil, text: String? = nil) {
        struct Answer: Encodable {
            let notice: String
            let action: String?
            let text: String?
        }
        core?.act("answer", json: Answer(notice: notice, action: action, text: text))
    }

    // Coming and going

    func came() {
        endBackground()
        act("inFront", "true")
        Notices.shared.came()
    }

    /// iOS lets the app go on for about half a minute, and then pauses it.
    func left() {
        act("inFront", "false")
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.endBackground() }
        }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    /// `link` is of the web: the core finds no other.
    func browse(_ link: String) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()) else { return }
        UIApplication.shared.open(url) { [weak self] isOpen in
            if !isOpen { self?.act("say", Words.noBrowser(link)) }
        }
    }
}

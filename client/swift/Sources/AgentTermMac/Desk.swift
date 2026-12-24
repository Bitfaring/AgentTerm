import AgentTermCore
import AgentTermKit
import Foundation

/// How the window is laid out and looks, which it remembers. What it remembers beside that is the
/// core's to change.
struct Settings: Codable, Equatable {
    /// The family. The usual one when empty.
    var font = ""
    var fontSize = 13.0
    var cursor = CursorShape.block
    var blinks = true
    var optionIsAlt = true
    /// Whether the Dock icon says that a session needs the user.
    var notifies = true
    var isListOpen = false
    var listWidth = 232.0
    var isPanelOpen = false
    var rightWidth = 340.0
    var bottomHeight = 260.0
    /// The window's left, lower, right and upper edge, as AppKit counts.
    var place: [Int]?
}

/// What the window shows of itself, beside the core's state: `Shown` of core/desktop.
struct Shown: Decodable, Equatable {
    struct Loose: Decodable, Equatable {
        let view: PluginView
        let isShown: Bool
    }

    enum Axis: String, Decodable { case sideBySide, stacked }

    struct Split: Decodable, Equatable {
        let axis: Axis
        /// Of the room, for the half that is at the left or above.
        let share: Double
        let first: Side
    }

    /// Each has tabs of its own.
    struct Half: Decodable, Equatable, Identifiable {
        let side: Side
        let onScreen: OnScreen
        /// The sessions that have a tab. The others are in the list only.
        let tabs: [SessionID]
        /// The views that have a tab, and the one in the place of the terminal.
        let opened: [PluginView]
        let center: String?
        let isTerminalSeen: Bool
        /// It has the buttons that split the window.
        let isAtTheCorner: Bool

        var id: Side { side }
    }

    var settings = Settings()
    var title = Words.app
    /// Where all that is started here starts. None until one is chosen, or a session is shown.
    var folder: String?
    /// Where choosing one begins.
    var firstFolder: String?
    var recent: [String] = []
    /// The half in use, and those there are from the left or the top: one while it is not split.
    var side = Side.first
    var halves: [Half] = []
    var split: Split?
    var canSplit = false
    /// What the usual terminal is called, and the other shells there are.
    var terminal = Words.terminal
    var shells: [String] = []
    /// The views of each area, and the one that it shows.
    var views: [Area: [PluginView]] = [:]
    var shown: [Area: String] = [:]
    /// The views without a place of their own in the window's bars.
    var loose: [Loose] = []
    /// What waits for the user in sessions that are not on screen.
    var cards: [Notice] = []
    var isTerminalSeen = false

    /// That in use.
    var half: Half? { half(side) }
    var center: String? { half?.center }

    func half(_ side: Side) -> Half? { halves.first { $0.side == side } }

    func view(in area: Area) -> PluginView? {
        views[area]?.first { $0.id == shown[area] }
    }

    func area(of view: PluginView) -> Area {
        views.first { $0.value.contains { $0.id == view.id } }?.key ?? view.area
    }
}

/// What can be started.
enum Program: Equatable {
    /// With the shell that is chosen in the settings.
    case terminal
    case shell(String)
    case launcher(Launcher)
}

/// Where a window begins.
struct Beginning: Equatable {
    let computer: String
    let folder: String
}

/// What the window works on, over the core: `Desk` of core/desktop, which is the same in the Windows
/// and the Linux app. Each window has one, which is there until the program ends.
@MainActor
final class Desk {
    struct News: OptionSet {
        let rawValue: Int32
        init(rawValue: Int32) { self.rawValue = rawValue }

        static let elsewhere = Self(rawValue: ATNewsElsewhere.rawValue)
        static let offered = Self(rawValue: ATNewsOffered.rawValue)
    }

    enum Next {
        case chooseFolder
        /// For the folder that was to be opened: this window has another.
        case openWindow
    }

    private let desk: OpaquePointer

    /// It remembers itself in `file`.
    init?(file: URL) {
        guard let made = at_desk_new(file.path) else { return nil }
        desk = made
    }

    /// Takes the core's state as it is now, and has the core do what follows from it.
    func follow(_ core: Core) -> News { News(rawValue: at_desk_follow(desk, core.app)) }

    func state() throws -> CoreState { try read(at_desk_state(desk)) }
    func shown() throws -> Shown { try read(at_desk_shown(desk)) }

    private func read<T: Decodable>(_ text: UnsafeMutablePointer<CChar>?) throws -> T {
        try JSONDecoder().decode(T.self, from: Data((taken(text) ?? "{}").utf8))
    }

    /// For a window that is made for a folder, before anything is connected to.
    func begin(in beginning: Beginning) { at_desk_begin(desk, beginning.computer, beginning.folder) }

    /// The names are in core/desktop/src/acts.rs. Returns what only the app can do.
    func act(_ name: String, _ value: String? = nil, on core: Core?) -> Next? {
        let outcome = at_desk_act(desk, core?.app, name, value)
        assert(outcome != ATOutcomeUnknown, "the desk does not know \(name)")
        if outcome == ATOutcomeChooseFolder { return .chooseFolder }
        return outcome == ATOutcomeOpenWindow ? .openWindow : nil
    }

    /// Why it could not be.
    func save() -> String? { taken(at_desk_save(desk)) }
}

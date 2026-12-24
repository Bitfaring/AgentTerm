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

    var settings = Settings()
    var title = Words.app
    /// Where all that is started here starts. None until one is chosen, or a session is shown.
    var folder: String?
    /// Where choosing one begins.
    var firstFolder: String?
    var recent: [String] = []
    /// The views of each area, and the one that it shows.
    var views: [Area: [PluginView]] = [:]
    var shown: [Area: String] = [:]
    /// The views that have a tab, and the one in the place of the terminal.
    var opened: [PluginView] = []
    var center: String?
    /// The views without a place of their own in the window's bars.
    var loose: [Loose] = []
    /// What waits for the user in sessions that are not on screen.
    var cards: [Notice] = []
    var isTerminalSeen = false

    func view(in area: Area) -> PluginView? {
        views[area]?.first { $0.id == shown[area] }
    }

    func area(of view: PluginView) -> Area {
        views.first { $0.value.contains { $0.id == view.id } }?.key ?? view.area
    }
}

/// What the window works on, over the core: `Desk` of core/desktop, which is the same in the Windows
/// and the Linux app. There is one, until the program ends.
@MainActor
final class Desk {
    struct News: OptionSet {
        let rawValue: Int32
        init(rawValue: Int32) { self.rawValue = rawValue }

        static let elsewhere = Self(rawValue: ATNewsElsewhere.rawValue)
        static let offered = Self(rawValue: ATNewsOffered.rawValue)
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

    /// The names are in core/desktop/src/acts.rs. False when the user has to choose a folder first.
    func act(_ name: String, _ value: String? = nil, on core: Core?) -> Bool {
        let outcome = at_desk_act(desk, core?.app, name, value)
        assert(outcome != ATOutcomeUnknown, "the desk does not know \(name)")
        return outcome != ATOutcomeChooseFolder
    }

    /// Why it could not be.
    func save() -> String? { taken(at_desk_save(desk)) }
}

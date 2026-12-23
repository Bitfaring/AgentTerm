import AgentTermKit
import Foundation

enum CursorShape: String, Codable, CaseIterable {
    case block, underline, bar

    /// The core's number for it.
    var style: Int {
        switch self {
        case .bar: 0
        case .block: 1
        case .underline: 2
        }
    }
}

/// What the window remembers of itself, in `window.json` of the build's folder.
struct Settings: Codable, Equatable {
    static let usualFontSize = 13.0
    private static let fontSizes = 8.0...40.0
    private static let listWidths = 180.0...420.0
    private static let rightWidths = 220.0...900.0
    private static let bottomHeights = 120.0...700.0
    private static let mostRecent = 8

    /// The family. The usual one when empty.
    var font = ""
    var fontSize = usualFontSize { didSet { fontSize = fontSize.clamped(to: Self.fontSizes) } }
    var cursor = CursorShape.block
    var blinks = true
    var optionIsAlt = true
    /// Whether the Dock icon says that a session needs the user.
    var bounces = true
    /// Shut at first, as the panel is: a window begins as a terminal.
    var isListOpen = false
    var listWidth = 232.0 { didSet { listWidth = listWidth.clamped(to: Self.listWidths) } }
    var isPanelOpen = false
    var rightWidth = 340.0 { didSet { rightWidth = rightWidth.clamped(to: Self.rightWidths) } }
    var bottomHeight = 260.0 { didSet { bottomHeight = bottomHeight.clamped(to: Self.bottomHeights) } }
    /// The window's frame, as AppKit writes one.
    var frame: String?
    /// The views the user has moved to another area than their plugin's.
    var places: [String: Area] = [:]
    /// The view each area shows, or did last, by the area's name.
    var shown: [String: String] = [:]
    /// The folders opened on each computer, by its id, the last one first.
    var recent: [String: [String]] = [:]

    init() {}

    /// What is not there, or not readable, is as usual.
    init(from decoder: any Decoder) throws {
        let kept = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ usual: T) -> T {
            (try? kept.decodeIfPresent(T.self, forKey: key)) ?? usual
        }
        font = read(.font, font)
        fontSize = read(.fontSize, fontSize).clamped(to: Self.fontSizes)
        cursor = read(.cursor, cursor)
        blinks = read(.blinks, blinks)
        optionIsAlt = read(.optionIsAlt, optionIsAlt)
        bounces = read(.bounces, bounces)
        isListOpen = read(.isListOpen, isListOpen)
        listWidth = read(.listWidth, listWidth).clamped(to: Self.listWidths)
        isPanelOpen = read(.isPanelOpen, isPanelOpen)
        rightWidth = read(.rightWidth, rightWidth).clamped(to: Self.rightWidths)
        bottomHeight = read(.bottomHeight, bottomHeight).clamped(to: Self.bottomHeights)
        frame = try? kept.decodeIfPresent(String.self, forKey: .frame)
        places = read(.places, places)
        shown = read(.shown, shown)
        recent = read(.recent, recent)
    }

    /// As they were, or the usual ones: a file that cannot be read loses nothing of worth.
    static func load(from file: URL) -> Settings {
        guard let json = try? Data(contentsOf: file) else { return Settings() }
        return (try? JSONDecoder().decode(Settings.self, from: json)) ?? Settings()
    }

    func save(to file: URL) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: file, options: .atomic)
    }

    mutating func forget(folder: String, on computer: String) {
        recent[computer]?.removeAll { Folders.isSame($0, folder) }
    }

    mutating func opened(folder: String, on computer: String) {
        forget(folder: folder, on: computer)
        recent[computer, default: []].insert(folder, at: 0)
        recent[computer] = Array(recent[computer, default: []].prefix(Self.mostRecent))
    }

    // Views

    /// Where the user put the view, or else where its plugin does.
    func area(of view: PluginView) -> Area { places[view.id] ?? view.area }

    func views(in area: Area, of state: CoreState) -> [PluginView] {
        state.views.filter { self.area(of: $0) == area }
    }

    /// The view an area shows: the one chosen last, while it is there. The panel at the right has
    /// one whenever it is open.
    func view(in area: Area, of state: CoreState) -> PluginView? {
        let there = views(in: area, of: state)
        let found = there.first { $0.id == shown[area.rawValue] }
        return switch area {
        case .left: isListOpen ? found : nil
        case .right: isPanelOpen ? found ?? there.first : nil
        default: found
        }
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}

enum Folders {
    /// As it is said to a host, and written the same however it was chosen.
    static func written(_ folder: String) -> String {
        var short = folder.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
        while short.hasSuffix("/") { short.removeLast() }
        // `C:/` and `/` are whole as they are.
        return short.isEmpty || short.hasSuffix(":") ? short + "/" : short
    }

    static func isSame(_ one: String, _ other: String) -> Bool {
        written(one).lowercased() == written(other).lowercased()
    }

    /// The last part of a path, by which people know a folder.
    static func name(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// With `~` for the user's own.
    static func shortened(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
}

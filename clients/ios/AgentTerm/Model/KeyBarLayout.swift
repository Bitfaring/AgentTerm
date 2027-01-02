import Foundation

/// A key of the bar over the keyboard: one a phone's keyboard does not have.
struct BarKey: Equatable, Identifiable {
    enum Press: Equatable {
        case bytes([UInt8])
        /// What an arrow sends is the terminal's to say: a program may have
        /// asked for its other form.
        case up, down, left, right
    }

    /// What holds down a combination's letter.
    enum Modifier: String, CaseIterable, Identifiable {
        case control = "Control"
        case option = "Option"
        var id: String { rawValue }
    }

    let label: String
    /// Names it, for VoiceOver and in what is kept.
    let name: String
    let press: Press
    var id: String { name }

    static let letters = (UInt8(ascii: "A")...UInt8(ascii: "Z")).map { String(UnicodeScalar($0)) }

    /// A letter with Control or Option, as a terminal is sent it: Option is
    /// an Escape before the letter.
    static func combination(_ modifier: Modifier, _ letter: String) -> BarKey? {
        guard letters.contains(letter), let code = letter.utf8.first else { return nil }
        switch modifier {
        case .control: return BarKey(label: "^" + letter, name: "Control " + letter, press: .bytes([code - 0x40]))
        case .option: return BarKey(label: "⌥" + letter, name: "Option " + letter, press: .bytes([0x1b, code + 0x20]))
        }
    }

    private static let special = [
        BarKey(label: "esc", name: "Escape", press: .bytes([0x1b])),
        BarKey(label: "tab", name: "Tab", press: .bytes([0x09])),
        BarKey(label: "⇧tab", name: "Shift Tab", press: .bytes([0x1b, 0x5b, 0x5a])),
        BarKey(label: "↑", name: "Up", press: .up),
        BarKey(label: "↓", name: "Down", press: .down),
        BarKey(label: "←", name: "Left", press: .left),
        BarKey(label: "→", name: "Right", press: .right),
        BarKey(label: "⏎", name: "Return", press: .bytes([0x0d])),
    ]

    /// The key of that name; nil for a name that is none's.
    static func named(_ name: String) -> BarKey? {
        if let key = special.first(where: { $0.name == name }) { return key }
        let parts = name.split(separator: " ").map(String.init)
        guard parts.count == 2, let modifier = Modifier(rawValue: parts[0]) else { return nil }
        return combination(modifier, parts[1])
    }
}

/// Which keys the bar has, and in which order: this device's own.
@MainActor
final class KeyBarLayout: ObservableObject {
    @Published private(set) var keys: [BarKey]
    private let defaults: UserDefaults
    private static let kept = "keyBar"

    nonisolated static let standard = [
        "Escape", "Tab", "Shift Tab", "Control C", "Up", "Down", "Left", "Right", "Return", "Control D", "Control L", "Control R", "Control Z",
    ].compactMap(BarKey.named)
    /// Offered besides: Claude Code's for the whole transcript, and the end
    /// of a line.
    nonisolated private static let alsoOffered = ["Control O", "Control E"].compactMap(BarKey.named)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let names = defaults.stringArray(forKey: Self.kept)
        // A key of a later version is left out, not the whole bar.
        keys = names.map { $0.compactMap(BarKey.named) } ?? Self.standard
    }

    var isStandard: Bool { keys == Self.standard }

    /// What is not in the bar and can be put there with one touch.
    var more: [BarKey] { (Self.standard + Self.alsoOffered).filter { !keys.contains($0) } }

    /// At the end of the bar; one that is there stays where it is.
    func add(_ key: BarKey) {
        guard !keys.contains(key) else { return }
        keep(keys + [key])
    }

    func remove(at places: IndexSet) { keep(keys.enumerated().filter { !places.contains($0.offset) }.map(\.element)) }

    func move(from: IndexSet, to: Int) {
        let moved = from.map { keys[$0] }
        keep(keys[..<to].filter { !moved.contains($0) } + moved + keys[to...].filter { !moved.contains($0) })
    }

    func reset() { keep(Self.standard) }

    /// The standard bar is kept as none, so that it is a later version's too.
    private func keep(_ new: [BarKey]) {
        keys = new
        if isStandard { defaults.removeObject(forKey: Self.kept) } else { defaults.set(new.map(\.name), forKey: Self.kept) }
    }
}

/// The words of Settings > Key Bar.
enum KeyBarWords {
    static let title = "Key Bar"
    static let reset = "Reset"
    static let inTheBar = "In the bar"
    static let more = "More keys"
    static let add = "Add a Key Combination"
    static let none = "No keys: the bar is not shown."
    static let detail = "Drag a key to move it. The bar is over the keyboard in every terminal on this device."
    static let held = "Held down"
    static let letter = "Letter"
    static func count(_ keys: Int) -> String { keys == 1 ? "1 key" : "\(keys) keys" }
}

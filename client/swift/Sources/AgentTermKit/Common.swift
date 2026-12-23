import Foundation

public enum CursorShape: String, Codable, CaseIterable {
    case block, underline, bar

    /// The core's number for it.
    public var style: Int {
        switch self {
        case .bar: 0
        case .block: 1
        case .underline: 2
        }
    }
}

extension Comparable {
    public func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}

public enum Folders {
    /// As it is said to a host, and written the same however it was chosen.
    public static func written(_ folder: String) -> String {
        var short = folder.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
        while short.hasSuffix("/") { short.removeLast() }
        // `C:/` and `/` are whole as they are.
        return short.isEmpty || short.hasSuffix(":") ? short + "/" : short
    }

    public static func isSame(_ one: String, _ other: String) -> Bool {
        written(one).lowercased() == written(other).lowercased()
    }

    /// The last part of a path, by which people know a folder.
    public static func name(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// With `~` for the user's own.
    public static func shortened(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
}

/// A line as a keyboard knows it, of which the terminal only hears what was typed and rubbed out.
public struct Line: Equatable, Sendable {
    public private(set) var text = ""
    /// What is still being composed, in UTF-16.
    public var marked: NSRange?

    public init() {}

    /// How many characters are rubbed out, and what is then typed.
    public mutating func change(to text: String) -> (rubbedOut: Int, added: String) {
        // As shells count: a letter with its accents apart is several.
        let (before, after) = (Array(self.text.unicodeScalars), Array(text.unicodeScalars))
        let same = zip(before, after).prefix { $0 == $1 }.count
        self.text = text
        return (before.count - same, String(String.UnicodeScalarView(after[same...])))
    }
}

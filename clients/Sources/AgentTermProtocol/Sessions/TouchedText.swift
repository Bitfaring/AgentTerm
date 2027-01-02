import Foundation

/// What a finger on a terminal is on: a web address, or the path of a file
/// that can be read on the device. Anything else is no target, and the touch
/// is the terminal's own.
public enum TouchedText: Equatable, Sendable {
    case web(URL)
    /// As it is written, without the line it points to.
    case file(String)

    /// A row of the terminal: what each column shows, empty for the second
    /// column of a wide character.
    public struct Row: Sendable {
        public var cells: [String]
        /// The terminal went on here with the line above.
        public var isWrapped: Bool

        public init(cells: [String], isWrapped: Bool) {
            self.cells = cells
            self.isWrapped = isWrapped
        }
    }

    /// A finger is wider than a column.
    private static let slack = [0, -1, 1, -2, 2]
    /// Agents break a word longer than the screen themselves, a column or so
    /// before its edge, and indent what follows.
    private static let edge = 4
    private static let mostRowsJoined = 4

    public static func at(row: Int, column: Int, in rows: [Row]) -> TouchedText? {
        guard rows.indices.contains(row) else { return nil }
        for offset in slack {
            if let found = exactly(at: row, column + offset, in: rows) { return found }
        }
        return nil
    }

    // MARK: Words

    private struct Word {
        var text: String
        /// Nothing but blanks before it in its line, and after it.
        var isFirst: Bool
        var isLast: Bool
        /// Ends at the screen's edge.
        var reachesEdge: Bool
    }

    /// The rows the terminal shows a line in.
    private static func line(of row: Int, in rows: [Row]) -> ClosedRange<Int> {
        var first = row, last = row
        while first > 0, rows[first].isWrapped { first -= 1 }
        while last + 1 < rows.count, rows[last + 1].isWrapped { last += 1 }
        return first...last
    }

    private static func isEnd(_ cell: String) -> Bool {
        guard let scalar = cell.unicodeScalars.first else { return false }
        switch scalar {
        case " ", "\u{0}", "\t", "\u{A0}", "\"", "'", "<", ">", "`", "|", "{", "}", "[", "]", "(", ")": return true
        // The frames agents draw.
        default: return (0x2500...0x259F).contains(scalar.value)
        }
    }

    private static func word(at index: Int, of cells: [String], width: Int) -> Word? {
        guard cells.indices.contains(index), !isEnd(cells[index]) else { return nil }
        var start = index, end = index
        while start > 0, !isEnd(cells[start - 1]) { start -= 1 }
        while end + 1 < cells.count, !isEnd(cells[end + 1]) { end += 1 }
        let text = cells[start...end].joined()
        guard !text.isEmpty else { return nil }
        return Word(
            text: text, isFirst: cells[..<start].allSatisfy(isEnd), isLast: cells[(end + 1)...].allSatisfy(isEnd),
            reachesEdge: width > 0 && end % width >= width - edge)
    }

    private static func exactly(at row: Int, _ column: Int, in rows: [Row]) -> TouchedText? {
        guard rows[row].cells.indices.contains(column) else { return nil }
        let width = rows[row].cells.count
        var lines = line(of: row, in: rows)
        func cells(_ lines: ClosedRange<Int>) -> [String] { lines.flatMap { rows[$0].cells } }
        guard let touched = word(at: (row - lines.lowerBound) * width + column, of: cells(lines), width: width) else { return nil }
        let alone = meaning(of: touched.text)
        if let alone, !touched.isFirst { return alone }

        // A path an agent broke at the edge: with the lines around it, as
        // few of those under it as make a file.
        var before: [String] = [], after: [String] = []
        let own = lines
        var first = touched, last = touched
        while before.count < mostRowsJoined, first.isFirst, lines.lowerBound > 0 {
            // Above is a file of its own: nothing of it goes on here.
            lines = line(of: lines.lowerBound - 1, in: rows)
            let above = cells(lines)
            guard let end = above.lastIndex(where: { !isEnd($0) }), let word = word(at: end, of: above, width: width), word.isLast, word.reachesEdge, meaning(of: word.text) == nil
            else { break }
            before.insert(word.text, at: 0)
            first = word
        }
        // Words above that are no path go on in none.
        let path = before.firstIndex { $0.contains("/") || $0.contains("\\") }.map { before[$0...].joined() } ?? ""
        // "plan.md" under "/Users/me/project/do" is the end of that path.
        if let alone {
            guard !path.isEmpty, case .file(let whole)? = meaning(of: path + touched.text) else { return alone }
            return .file(whole)
        }
        lines = own
        while after.count < mostRowsJoined, last.isLast, last.reachesEdge, lines.upperBound + 1 < rows.count {
            lines = line(of: lines.upperBound + 1, in: rows)
            let below = cells(lines)
            guard let start = below.firstIndex(where: { !isEnd($0) }), let word = word(at: start, of: below, width: width) else { break }
            after.append(word.text)
            last = word
        }
        for start in Set([path, ""]).sorted(by: >) {
            for count in 0...after.count {
                if case .file(let whole)? = meaning(of: start + touched.text + after.prefix(count).joined()) { return .file(whole) }
            }
        }
        return nil
    }

    // MARK: What a word means

    /// What a program gave as a link of its own (OSC 8), or a word of the text.
    public static func meaning(of word: String) -> TouchedText? {
        var text = word
        while let last = text.last, ".,;:!?*_'\")]>".contains(last) { text.removeLast() }
        if let start = ["https://", "http://"].compactMap({ text.range(of: $0, options: .caseInsensitive)?.lowerBound }).min() {
            return URL(string: String(text[start...])).flatMap { $0.host?.isEmpty == false ? .web($0) : nil }
        }
        if text.hasPrefix("file://") { return URL(string: text).flatMap { readable($0.path) } }
        guard !text.contains("://") else { return nil }
        // As servers and people write it without a scheme.
        if text.range(of: #"^(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\]):[0-9]+(/|$)"#, options: .regularExpression) != nil {
            return URL(string: "http://" + text).map { .web($0) }
        }
        // "@docs/plan.md" is how agents are pointed to a file, and "**" bold.
        return readable(String(text.drop { "*_@".contains($0) }))
    }

    /// Without the line ("plan.md:12:3", "plan.md#L12") it points to.
    private static func readable(_ text: String) -> TouchedText? {
        let path = text.replacingOccurrences(of: #"(#.*|(:[0-9]+){1,2}(-[0-9]+)?)$"#, with: "", options: .regularExpression)
        guard ReadableFile(path: path) != nil, !(path as NSString).lastPathComponent.hasPrefix(".") else { return nil }
        return .file(path)
    }
}

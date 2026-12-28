import Foundation

/// What of an agent's answer is read aloud. Agents write Markdown, meant to
/// be looked at: its marks are not said, and code, which nobody can follow
/// by ear, is left out.
public enum SpokenAnswer {
    /// The answer's paragraphs, in order; none when it is all code.
    public static func paragraphs(of answer: String) -> [String] {
        var spoken: [String] = []
        /// What closes the code block being passed over.
        var fence: Substring?
        for line in answer.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = line.drop { $0 == " " || $0 == "\t" }
            if let open = fence {
                if line.hasPrefix(open) { fence = nil }
                continue
            }
            if let mark = line.first, mark == "`" || mark == "~", line.prefix(3) == String(repeating: mark, count: 3) {
                fence = line.prefix { $0 == mark }
                continue
            }
            let words = said(of: line)
            if words.contains(where: { $0.isLetter || $0.isNumber }) { spoken.append(words) }
        }
        return spoken
    }

    private static func said(of line: Substring) -> String {
        var line = String(line)
        if line.hasPrefix("|") {
            line = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
        for (pattern, kept) in marks { line = line.replacingOccurrences(of: pattern, with: kept, options: .regularExpression) }
        return line.trimmingCharacters(in: .whitespaces)
    }

    private static let marks: [(pattern: String, kept: String)] = [
        // A heading, a quote, a list's bullet with its box.
        ("^(?:#{1,6}\\s+|>\\s*|[-*+]\\s+)+(?:\\[[ xX]\\]\\s+)?", ""),
        // A picture, then a link: by its words, or by its site.
        ("!\\[[^\\]]*\\]\\([^)]*\\)", ""),
        ("\\[([^\\]]+)\\]\\([^)]*\\)", "$1"),
        ("<?https?://(?:www\\.)?([^/\\s>)]+)[^\\s>)]*>?", "$1"),
        // Emphasis; an underscore within a name is the name's.
        ("\\*\\*|__|~~|`", ""),
        ("(?<![\\w*])\\*(?=\\S)([^*]+)(?<=\\S)\\*(?![\\w*])", "$1"),
        ("(?<!\\w)_(?=\\S)([^_]+)(?<=\\S)_(?!\\w)", "$1"),
    ]
}

/// The words of reading aloud, the same on every device.
public enum SpokenWords {
    /// The part of Settings with dictation in it too.
    public static let settings = "Speech"
    public static let start = "Read Answer Aloud"
    public static let stop = "Stop Reading"
    public static let automatic = "Read Answers Aloud"
    public static let automaticDetail = "When the agent you are looking at is done, its answer is read to you. Code is left out."
    public static let nothing = "The agent's last answer is known once it is done"
    public static let onlyCode = "There is only code in this answer, which is not read aloud."
    public static func noVoice(_ language: String) -> String {
        #if os(macOS)
        "This Mac has no voice for \(language). Add one in System Settings > Accessibility > Read & Speak."
        #else
        "This device has no voice for \(language). Add one in Settings > Accessibility > Read & Speak > Voices."
        #endif
    }
}

import Foundation

/// What is said into the iPhone's message field, or to the Mac's terminal,
/// put after what was written there already. What is heard changes while it is said ("the log", "the
/// login"), until the recognizer settles it; the field shows both.
public struct DictatedText: Equatable, Sendable {
    private let written: String
    private var settled = ""
    private var heard = ""

    public init(after written: String) { self.written = written }

    /// What was heard since the last settled part, all of it each time.
    public mutating func hear(_ text: String, isFinal: Bool) {
        if isFinal {
            settled = Self.join(settled, text)
            heard = ""
        } else {
            heard = text
        }
    }

    /// The field's text: what was written, then what was said.
    public var text: String { Self.join(Self.join(written, settled), heard) }

    /// What is typed into a terminal: one line, whatever was heard. The
    /// recognizer writes "new line" as one, which a terminal takes for
    /// Return, and nothing is sent before the user presses it. A space after
    /// it, so that what is said next does not run into it.
    public static func forTerminal(_ text: String) -> String {
        let spaces = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        let line = text.components(separatedBy: spaces).filter { !$0.isEmpty }.joined(separator: " ")
        guard let last = line.last, !isWrittenWithoutSpaces(last) else { return line }
        return line + " "
    }

    /// With a space between two words, unless there is one, or the script
    /// has none between its words.
    private static func join(_ first: String, _ second: String) -> String {
        guard let last = first.last, let next = second.first else { return first + second }
        if last.isWhitespace || next.isWhitespace || next.isPunctuation || isWrittenWithoutSpaces(last) || isWrittenWithoutSpaces(next) { return first + second }
        return first + " " + second
    }

    private static func isWrittenWithoutSpaces(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first?.value else { return false }
        // Thai; Japanese and Chinese with their punctuation; full width forms.
        return (0x0E00...0x0E7F).contains(scalar) || (0x3000...0x9FFF).contains(scalar) || (0xF900...0xFAFF).contains(scalar) || (0xFF00...0xFFEF).contains(scalar)
            || (0x20000...0x3FFFF).contains(scalar)
    }
}

/// Which language is listened for.
public enum DictationLanguage {
    /// The one the user picked, while the device knows it; otherwise the
    /// first of the device's own languages it can listen for, in the
    /// region's form where there is one. Identifiers as BCP 47 has them.
    public static func pick(chosen: String?, preferred: [String], supported: [String]) -> String? {
        if let chosen, supported.contains(chosen) { return chosen }
        for wanted in preferred {
            if let same = supported.first(where: { $0.caseInsensitiveCompare(wanted) == .orderedSame }) { return same }
            let language = code(wanted)
            // "en-VN", an English iPhone in Vietnam: any English will do,
            // American before the others.
            let near = supported.filter { code($0) == language }
            if let one = near.first(where: { $0 == "en-US" }) ?? near.first { return one }
        }
        return supported.first { $0 == "en-US" }
    }

    private static func code(_ identifier: String) -> String {
        identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() } ?? ""
    }
}

/// The words of dictation.
public enum DictationWords {
    /// Its part of Settings.
    public static let settings = "Dictation"
    public static let start = "Dictate"
    public static let stop = "Stop Dictating"
    public static let language = "Dictation Language"
    /// The choice that follows the device, with the language that is now.
    public static func automatic(_ language: String?) -> String { "Automatic" + (language.map { " (\($0))" } ?? "") }
    public static let listening = "Listening… What you say is written in the field; press Send when it is right."
    public static let listeningInTerminal = "Listening… Return puts it in the terminal without sending it, Escape drops it."
    public static let detail = "What you say is turned into text on this device and never leaves it. A language is downloaded the first time it is used."
    public static func gettingReady(_ language: String) -> String { "Getting \(language) ready. It is downloaded once, then works on this device alone." }
    #if os(macOS)
    public static let noMicrophone = "AgentTerm may not use the microphone. Allow it in System Settings > Privacy & Security > Microphone, then try again."
    #else
    public static let noMicrophone = "AgentTerm may not use the microphone. Allow it in Settings > Apps > AgentTerm, then try again."
    #endif
    public static let noLanguage = "This device can dictate in none of its languages. Pick another in Settings > Dictation."
    public static func failed(_ why: String) -> String { "Dictation stopped: \(why) What was heard is kept." }
}

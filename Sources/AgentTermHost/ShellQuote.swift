#if os(macOS)
import Foundation

/// A word of a command line, quoted so that a shell takes it as one.
func shellQuote(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
#endif

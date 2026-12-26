import SwiftUI

#if os(macOS)
import AppKit
public typealias PlatformColor = NSColor
public typealias PlatformFont = NSFont
#else
import UIKit
public typealias PlatformColor = UIColor
public typealias PlatformFont = UIFont
#endif

/// How the terminal's cursor is drawn.
public enum TerminalCursor: String, CaseIterable, Sendable {
    case block, underline, bar
}

/// Colors and fonts of the terminal itself, shared by every platform.
public enum TerminalStyle {
    public static let background = PlatformColor(red: 0.075, green: 0.078, blue: 0.098, alpha: 1)
    public static let foreground = PlatformColor(red: 0.86, green: 0.87, blue: 0.90, alpha: 1)

    #if os(macOS)
    /// The sixteen colors programs name, as the iPhone's terminal has them.
    static let engineColors = TerminalEngine.Colors(
        foreground: 0xDBDEE6, background: 0x131419, cursor: 0xDBDEE6,
        palette: [
            0x000000, 0x990001, 0x00A603, 0x999900, 0x0300B2, 0xB200B2, 0x00A5B2, 0xBFBFBF, 0x8A898A, 0xE50001, 0x00D800, 0xE5E500, 0x0700FE, 0xE500E5,
            0x00E5E5, 0xE5E5E5,
        ])
    #endif

    /// The font the user picked (Settings > Shell on the Mac), by its
    /// PostScript name; nil, or one that is not there, for the system's
    /// monospaced font.
    nonisolated(unsafe) public static var fontName: String?

    public static func font(size: CGFloat) -> PlatformFont {
        if let fontName, let picked = PlatformFont(name: fontName, size: size) { return picked }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

/// How each agent is shown: one accent color and one symbol.
public enum AgentStyle {
    public static func accent(for agent: String) -> Color {
        switch agent {
        case "claude": return Color(red: 0.87, green: 0.53, blue: 0.36)
        case "codex": return Color(red: 0.40, green: 0.78, blue: 0.72)
        case "agy": return Color(red: 0.45, green: 0.62, blue: 0.98)
        case "copilot": return Color(red: 0.72, green: 0.56, blue: 0.96)
        default: return Color.white.opacity(0.55)
        }
    }

    public static func symbol(for agent: String) -> String {
        switch agent {
        case "claude": return "sparkle"
        case "codex": return "chevron.left.forwardslash.chevron.right"
        case "agy": return "arrow.up.forward.circle"
        case "copilot": return "airplane"
        default: return "terminal"
        }
    }
}

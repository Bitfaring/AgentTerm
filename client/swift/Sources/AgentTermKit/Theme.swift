import CoreGraphics
import SwiftUI

/// The window's colors, those of the app's icon.
public enum Theme {
    public static let terminal: UInt32 = 0xFF14_161D
    public static let terminalText: UInt32 = 0xFFDF_E2EA
    public static let selection: UInt32 = 0xFF34_466B
    public static let cursor: UInt32 = 0xFF85_AFFA

    /// The tool bar, the bar of places a shade under the panels, and the panels.
    public static let bar = color(0x262932)
    public static let places = color(0x13141A)
    public static let chrome = color(0x1A1C23)
    public static let canvas = color(0x14161D)
    public static let raised = Color.white.opacity(0.11)
    public static let main = color(0x4A74DA)
    /// The same while the window is on another computer.
    public static let away = color(0xD0701A)
    public static let panel = color(0x252834)
    public static let edge = color(0x2E3240)
    public static let hover = Color.white.opacity(0.08)
    public static let chosen = color(0x85AFFA).opacity(0.12)

    public static let text = color(0xE6E8F0)
    public static let dim = color(0x969BAD)
    public static let faint = color(0x6B7082)
    public static let blue = color(0x85AFFA)
    public static let orange = color(0xE59A70)
    public static let green = color(0x78D1C4)
    public static let red = color(0xF07178)
    public static let yellow = color(0xE8C547)
    public static let purple = color(0xC5A5F7)

    public static func color(_ rgb: UInt32) -> Color {
        let part = { (shift: UInt32) in Double(rgb >> shift & 0xFF) / 255 }
        return Color(.sRGB, red: part(16), green: part(8), blue: part(0))
    }

    /// Of a `0xAARRGGBB`.
    public static func cgColor(_ argb: UInt32) -> CGColor {
        let part = { (shift: UInt32) in CGFloat(argb >> shift & 0xFF) / 255 }
        return CGColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: part(24))
    }

    /// As faint text is drawn.
    static func faded(_ argb: UInt32) -> UInt32 {
        ((argb >> 24) * 3 / 5) << 24 | argb & 0xFF_FFFF
    }
}

extension Tint {
    public var color: Color {
        switch self {
        case .red: Theme.red
        case .orange: Theme.orange
        case .yellow: Theme.yellow
        case .green: Theme.green
        case .blue: Theme.blue
        case .purple: Theme.purple
        case .dim: Theme.dim
        }
    }
}

public enum Symbols {
    /// By the names plugins use, which docs/PLUGINS.md lists. Another is shown as a plugin's.
    public static func named(_ name: String) -> String {
        switch name {
        case "agent": "sparkle"
        case "terminal": "terminal"
        case "computer": "desktopcomputer"
        case "folder": "folder"
        case "phone": "iphone"
        case "add": "plus"
        case "remove": "trash"
        case "close": "xmark"
        case "check": "checkmark"
        case "up": "arrow.up"
        case "home": "house"
        case "file": "doc.text"
        case "refresh": "arrow.clockwise"
        case "undo": "arrow.uturn.backward"
        case "edit": "pencil"
        case "search": "magnifyingglass"
        case "settings": "gearshape"
        case "book": "book"
        case "server": "server.rack"
        case "link": "link"
        case "history": "clock.arrow.circlepath"
        case "star": "star"
        case "warning": "exclamationmark.triangle"
        case "bolt": "bolt"
        case "branch": "arrow.triangle.branch"
        case "download": "arrow.down.to.line"
        case "upload": "arrow.up.to.line"
        case "open": "arrow.up.forward.square"
        default: "puzzlepiece.extension"
        }
    }
}

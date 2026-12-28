import Combine
import Foundation

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// How the terminals look (Settings > Shell, each device's own): the font,
/// its size, the cursor, and how far back they scroll.
@MainActor
public final class TerminalLooks: ObservableObject {
    public init() {}

    /// Those there are, which change with it.
    public var terminals: () -> [TerminalController] = { [] }

    /// Point size of the terminal text, for every session.
    @Published public private(set) var fontSize: Double = {
        let saved = UserDefaults.standard.double(forKey: "terminalFontSize")
        return TerminalLooks.fontSizes.contains(saved) ? saved : TerminalLooks.defaultFontSize
    }()
    #if os(macOS)
    public static let fontSizes: ClosedRange<Double> = 9...24
    public static let defaultFontSize: Double = 13
    #else
    public static let fontSizes: ClosedRange<Double> = 9...18
    public static let defaultFontSize: Double = 12
    #endif

    /// The font picked, by its PostScript name; nil for the system's
    /// monospaced font.
    @Published public private(set) var fontName: String? = {
        let name = UserDefaults.standard.string(forKey: "terminalFontName")
        TerminalStyle.fontName = name
        return name
    }()
    @Published public private(set) var cursor = UserDefaults.standard.string(forKey: "terminalCursor").flatMap(TerminalCursor.init) ?? .block
    @Published public private(set) var cursorBlinks = UserDefaults.standard.object(forKey: "cursorBlinks") as? Bool ?? true
    /// How far back a terminal scrolls, in lines.
    @Published public private(set) var scrollbackLines = UserDefaults.standard.object(forKey: "scrollbackLines") as? Int ?? TerminalController.scrollbackLines
    public static let scrollbackChoices = [5_000, 10_000, 20_000, 50_000, 100_000]

    /// The monospaced fonts of the device, by PostScript name and the name
    /// shown, those of their families' regular weight.
    public static var monospacedFonts: [(name: String, shown: String)] {
        #if os(macOS)
        let manager = NSFontManager.shared
        return manager.availableFontFamilies.compactMap { family in
            guard let members = manager.availableMembers(ofFontFamily: family),
                let regular = members.first(where: { ($0[1] as? String) == "Regular" }) ?? members.first,
                let name = regular[0] as? String, let font = NSFont(name: name, size: 13), font.isFixedPitch
            else { return nil }
            return (name, family)
        }
        #else
        return UIFont.familyNames.sorted().compactMap { family in
            let fonts = UIFont.fontNames(forFamilyName: family).compactMap { UIFont(name: $0, size: 13) }
            let regular = fonts.first { $0.fontDescriptor.symbolicTraits.isDisjoint(with: [.traitBold, .traitItalic]) } ?? fonts.first
            guard let regular, regular.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) else { return nil }
            return (regular.fontName, family)
        }
        #endif
    }

    /// Makes the terminal text larger or smaller, or default when `delta` is nil.
    public func changeFontSize(by delta: Double?) {
        let wanted = delta.map { fontSize + $0 } ?? Self.defaultFontSize
        let size = min(max(wanted, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
        guard size != fontSize else { return }
        fontSize = size
        UserDefaults.standard.set(size, forKey: "terminalFontSize")
        terminals().forEach { $0.setFontSize(size) }
    }

    public func setFont(_ name: String?) {
        fontName = name
        UserDefaults.standard.set(name, forKey: "terminalFontName")
        TerminalStyle.fontName = name
        // The cells change size: each terminal gets the font again, and so
        // the grid that fits.
        terminals().forEach { $0.setFontSize(fontSize) }
    }

    public func set(cursor: TerminalCursor? = nil, blinks: Bool? = nil, scrollback: Int? = nil) {
        if let cursor { self.cursor = cursor }
        if let blinks { cursorBlinks = blinks }
        if let scrollback { scrollbackLines = scrollback }
        UserDefaults.standard.set(self.cursor.rawValue, forKey: "terminalCursor")
        UserDefaults.standard.set(cursorBlinks, forKey: "cursorBlinks")
        UserDefaults.standard.set(scrollbackLines, forKey: "scrollbackLines")
        terminals().forEach { $0.setLooks(cursor: self.cursor, blinks: cursorBlinks, scrollback: scrollbackLines) }
    }
}

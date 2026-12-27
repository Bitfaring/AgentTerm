#if os(macOS)
import AgentTermProtocol
import Foundation

/// A session's screen, kept on the host by a terminal emulator nobody looks
/// at. Everything the session writes is fed to it, so at any moment it holds
/// what a terminal that had been there from the start would show.
///
/// A client that attaches is sent that, written out again as terminal output
/// (`snapshot()`), rather than the session's raw output of before. The raw
/// output only shows a full screen program right once the program draws
/// again, and what was drawn for another width reads badly further up. The
/// screen written out again is right for the size the session has now.
final class ScreenMirror {
    private let emulator: ScreenEmulator
    private let scrollback: Int
    private var tracker = OutputTracker()
    /// The screen as last written out, until the session writes more or is
    /// resized: clients come in numbers, the Mac app and the phones, each
    /// after every reconnect.
    private var written: Data?
    /// The lines above the session's own screen while a full screen
    /// program's is in front of it, once counted, until something changes.
    private var linesAbovePrimary: Int?

    /// - Parameter scrollback: How many lines above the screen are kept.
    init(size: TermSize, scrollback: Int) {
        emulator = ScreenEmulator(size: size, scrollback: scrollback)
        self.scrollback = scrollback
    }

    func feed(_ data: Data) {
        changed()
        tracker.consume(data)
        emulator.feed(data)
    }

    func resize(_ size: TermSize) {
        guard size != emulator.size else { return }
        changed()
        emulator.resize(size)
    }

    private func changed() {
        written = nil
        linesAbovePrimary = nil
    }

    /// Packs the lines above the screen, which take a fraction of the memory
    /// then. Called once the session has been quiet, or now and then while it
    /// is not: each line is packed once.
    func compress() { emulator.compress() }

    /// The bytes of memory the lines take, for the measurements.
    var memory: Int { emulator.memory }

    /// Whether the program asked for bracketed paste (mode 2004), as it is
    /// now. Text sent to it as a whole goes as a paste then (`SentText`).
    var bracketedPasteMode: Bool { emulator.isOn(2004) }

    /// The screen as plain text, one line per row, without what is above it.
    var text: String { emulator.text }

    /// Terminal output that, fed to an empty emulator of the session's size,
    /// leaves it as this one is: the lines above the screen, the screen,
    /// where the cursor is and the modes the program set. The session's live
    /// output can follow it directly.
    ///
    /// It holds no question to the terminal, so nothing in it is answered.
    ///
    /// Not carried over: images, tab stops, character sets and origin mode.
    ///
    /// - Parameter linesAbove: At most this many of the lines above the
    ///   screen, the nearest ones; nil for all of them. A phone opens a long
    ///   session with a few hundred, and asks for more as it scrolls up.
    func snapshot(linesAbove: Int? = nil) -> Data {
        if linesAbove == nil, let written { return written }
        let data = write(linesAbove: min(max(0, linesAbove ?? scrollback), scrollback))
        if linesAbove == nil { written = data }
        return data
    }

    private func write(linesAbove: Int) -> Data {
        let escape = "\u{1b}["
        // An emulator that was used before starts empty too.
        var out = Data("\(escape)?1049l\(escape)r\(escape)H\(escape)2J\(escape)3J".utf8)
        if emulator.isAlternate {
            if let own = primaryScreen() {
                linesAbovePrimary = min(own.linesAbove, scrollback)
                out += own.output(linesAbove: linesAbove, margins: false)
            }
            // Entering the other screen saves the cursor just placed, as the
            // program's own entering did, for when it leaves.
            out += Data("\(escape)?1049h\(escape)H".utf8)
        }
        // Setting the margins moves the cursor, so they go before it.
        out += emulator.output(linesAbove: emulator.isAlternate ? 0 : linesAbove, margins: true)

        var state = ""
        if emulator.isOn(1) { state += "\(escape)?1h" }
        if emulator.isOn(66) { state += "\u{1b}=" }
        // Pastes and the focus reported, the mouse, and how it is reported.
        for mode in [2004, 1004, 9, 1000, 1002, 1003, 1005, 1006, 1015, 1016] as [UInt16] where emulator.isOn(mode) {
            state += "\(escape)?\(mode)h"
        }
        let keyboard = emulator.keyboardFlags
        // Pushed, as the program did: it pops them when it ends.
        if keyboard != 0 { state += "\(escape)>\(keyboard)u" }
        if !emulator.isOn(7) { state += "\(escape)?7l" }
        if !emulator.isOn(25) { state += "\(escape)?25l" }
        if let style = tracker.cursorStyle { state += "\(escape)\(style) q" }
        for parameters in tracker.pen { state += "\(escape)\(parameters)m" }
        out += Data(state.utf8)
        // The beginning of what the live output is in the middle of.
        out += tracker.pending
        return out
    }

    /// The session's own screen, behind the one a program put in front. It is
    /// left the way it was entered: 1049 puts the cursor back where it was.
    private func primaryScreen() -> ScreenEmulator? {
        let mode = [1049, 1047, 47].first { tracker.modes[$0] == true } ?? 1049
        return emulator.primaryScreen(leavingBy: mode)
    }

    /// How many lines are kept above the screen of the session's own
    /// buffer, the one a person scrolls back through.
    var linesAbove: Int {
        guard emulator.isAlternate else { return min(emulator.linesAbove, scrollback) }
        if let linesAbovePrimary { return linesAbovePrimary }
        let counted = min(primaryScreen()?.linesAbove ?? 0, scrollback)
        linesAbovePrimary = counted
        return counted
    }
}
#endif

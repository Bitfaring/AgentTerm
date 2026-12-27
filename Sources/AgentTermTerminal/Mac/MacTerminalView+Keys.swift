#if os(macOS)
import AgentTermProtocol
import AppKit
import Carbon.HIToolbox
import GhosttyVt
import QuartzCore

/// The keys, and the input methods that write with them.
extension MacTerminalView {
    func modifiers(_ flags: NSEvent.ModifierFlags) -> GhosttyMods {
        var mods = 0
        if flags.contains(.shift) { mods |= Int(GHOSTTY_MODS_SHIFT) }
        if flags.contains(.control) { mods |= Int(GHOSTTY_MODS_CTRL) }
        if flags.contains(.option) { mods |= Int(GHOSTTY_MODS_ALT) }
        if flags.contains(.command) { mods |= Int(GHOSTTY_MODS_SUPER) }
        if flags.contains(.capsLock) { mods |= Int(GHOSTTY_MODS_CAPS_LOCK) }
        return GhosttyMods(mods)
    }

    /// Sent on, with the terminal back at its last lines.
    final func sendTyped(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        scrollToBottom()
        if engine.hasSelection {
            engine.selectNothing()
            redraw()
        }
        startsBlinkingAnew = true
        onType?(bytes)
    }

    private func press(_ event: NSEvent, text: String) {
        var key = TerminalEngine.Key(code: MacKeys.key(for: event.keyCode))
        key.action = event.isARepeat ? GHOSTTY_KEY_ACTION_REPEAT : GHOSTTY_KEY_ACTION_PRESS
        key.mods = modifiers(event.modifierFlags)
        key.unshifted = event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        key.text = text
        if !text.isEmpty, event.modifierFlags.contains(.shift) { key.consumed = GhosttyMods(GHOSTTY_MODS_SHIFT) }
        sendTyped(engine.encode(key))
    }

    /// What a key types, but for control characters and the ones AppKit
    /// makes up for keys without any: those the emulator knows by the key.
    private static func typed(_ characters: String?) -> String {
        guard let characters, let first = characters.unicodeScalars.first, first.value >= 0x20, first.value != 0x7F,
            !(0xF700...0xF8FF).contains(first.value)
        else { return "" }
        return characters
    }

    public override func keyDown(with event: NSEvent) {
        TerminalTiming.pressed()
        let flags = event.modifierFlags
        if flags.contains(.command) {
            if NSApp.mainMenu?.performKeyEquivalent(with: event) != true { super.keyDown(with: event) }
            return
        }
        if !hasMarkedText() {
            // Page Up and Down look through the lines, unless a program has
            // the whole screen; so do Shift with them, Home and End.
            let plain = flags.intersection([.shift, .control, .option])
            if !engine.isAlternate, plain.isEmpty || plain == .shift {
                switch Int(event.keyCode) {
                case kVK_PageUp: return scrollPage(up: true)
                case kVK_PageDown: return scrollPage(up: false)
                case kVK_Home where plain == .shift: return scroll(toRow: 0)
                case kVK_End where plain == .shift: return scrollToBottom()
                default: break
                }
            }
            // Option and an arrow go by words, as in the Mac's own terminal.
            if plain == .option, engine.usesPlainKeys {
                if event.keyCode == UInt16(kVK_LeftArrow) { return sendTyped(Data("\u{1b}b".utf8)) }
                if event.keyCode == UInt16(kVK_RightArrow) { return sendTyped(Data("\u{1b}f".utf8)) }
            }
            // Control and Option (Meta) are the terminal's, not the input method's.
            if flags.contains(.control) { return press(event, text: "") }
            if flags.contains(.option) { return press(event, text: Self.typed(event.characters(byApplyingModifiers: flags.intersection(.shift)))) }
        }
        let wasComposing = hasMarkedText()
        made = []
        isLeft = false
        interpretKeyEvents([event])
        let texts = made ?? []
        made = nil
        if texts.count == 1, !wasComposing, !hasMarkedText(), !isLeft {
            // One key, its text: given as a key, for programs that ask for keys.
            return texts[0] == event.characters ? press(event, text: texts[0]) : sendTyped(Data(texts[0].utf8))
        }
        // A word an input method finished, and then the key if it did not
        // use it: Return after "việt" both ends the word and runs the line.
        for text in texts { sendTyped(Data(text.utf8)) }
        if hasMarkedText() { return }
        if isLeft || (texts.isEmpty && !wasComposing) { press(event, text: Self.typed(event.characters)) }
    }

    public override func keyUp(with event: NSEvent) {
        guard !engine.usesPlainKeys, !event.modifierFlags.contains(.command), !hasMarkedText() else { return }
        var key = TerminalEngine.Key(code: MacKeys.key(for: event.keyCode))
        key.action = GHOSTTY_KEY_ACTION_RELEASE
        key.mods = modifiers(event.modifierFlags)
        key.unshifted = event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        let bytes = engine.encode(key)
        if !bytes.isEmpty { onType?(bytes) }
    }

    public override func doCommand(by selector: Selector) {
        // Return, Delete, the arrows: the terminal makes its own of the key.
        isLeft = true
    }

    public func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        if !composing.isEmpty {
            composing = ""
            redraw()
        }
        guard !text.isEmpty else { return }
        if made != nil { made?.append(text) } else { sendTyped(Data(text.utf8)) }
    }

    /// Whether text composed in an input source of these languages, its own
    /// first, is underlined (`TerminalRenderer.underlinesComposing`).
    static func underlinesComposing(in languages: [String]) -> Bool { languages.first != "vi" }

    /// The languages of the input source in use, its own first.
    private static var inputLanguages: [String] {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
            let languages = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages)
        else { return [] }
        return Unmanaged<CFArray>.fromOpaque(languages).takeUnretainedValue() as? [String] ?? []
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        composing = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        if !composing.isEmpty {
            renderer?.underlinesComposing = Self.underlinesComposing(in: Self.inputLanguages)
            scrollToBottom()
        }
        redraw()
    }

    public func unmarkText() {
        guard !composing.isEmpty else { return }
        composing = ""
        redraw()
    }

    public func hasMarkedText() -> Bool { !composing.isEmpty }

    public func markedRange() -> NSRange { composing.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: composing.utf16.count) }

    public func selectedRange() -> NSRange { NSRange(location: composing.utf16.count, length: 0) }

    public func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }

    public func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    public func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// Where the input method's own window goes: at the cursor.
    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window, let place = renderer?.cursorFrame else { return .zero }
        let rect = NSRect(x: place.minX / scale, y: place.minY / scale, width: place.width / scale, height: place.height / scale)
        return window.convertToScreen(convert(rect, to: nil))
    }
}
#endif

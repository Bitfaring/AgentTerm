import AgentTermProtocol
import AgentTermTerminal
import AppKit

/// What dictation heard, over the terminal it goes to. Over it, not beside
/// it: a terminal made smaller for a moment has its agent draw all anew.
final class ListeningCard: Ground {
    private static let widest: CGFloat = 560
    /// The end of a long one: the user watches what was said last.
    private static let mostCharacters = 400
    private static let room = NSSize(width: 14, height: 10)
    private let model: AppModel
    private let sign = NSImageView()
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let words = NSTextField(wrappingLabelWithString: "")
    // periphery:ignore - held for as long as the card follows what is heard
    private var observer: ModelObserver?

    init(model: AppModel) {
        self.model = model
        super.init(NSColor(Theme.panel).withAlphaComponent(0.97))
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.16).cgColor
        layer?.zPosition = 20
        hint.font = .systemFont(ofSize: 11.5)
        hint.textColor = .secondaryLabelColor
        words.font = .systemFont(ofSize: 14)
        words.textColor = .labelColor
        for label in [hint, words] { label.isSelectable = false }
        words.setAccessibilityIdentifier("dictation-heard")
        hint.setAccessibilityIdentifier("dictation-says")
        for view in [sign, hint, words] { addSubview(view) }
        observer = ModelObserver([model.dictation.heardChanges, model.dictation.dictation.objectWillChange]) { [weak self] in self?.update() }
        update()
    }

    private func update() {
        let listens = model.dictation.dictation.phase == .listening
        sign.image = Symbols.image("mic.fill", 13, .regular, listens ? .systemRed : .secondaryLabelColor)
        if case .gettingReady(let language) = model.dictation.dictation.phase, !language.isEmpty {
            hint.stringValue = DictationWords.gettingReady(language)
        } else {
            hint.stringValue = DictationWords.listeningInTerminal
        }
        let heard = model.dictation.heard
        words.stringValue = heard.count > Self.mostCharacters ? "…" + heard.suffix(Self.mostCharacters) : heard
        words.isHidden = heard.isEmpty
        superview?.needsLayout = true
        needsLayout = true
    }

    /// Its place at the foot of the terminal, in the middle.
    func place(in area: NSRect) {
        let width = min(Self.widest, max(0, area.width - 24))
        let inner = width - 2 * Self.room.width - 22
        let hintHeight = height(of: hint, inner), wordsHeight = words.isHidden ? 0 : height(of: words, inner) + 5
        let height = 2 * Self.room.height + hintHeight + wordsHeight
        frame = backingAlignedRect(NSRect(x: area.midX - width / 2, y: area.maxY - height - 12, width: width, height: height), options: .alignAllEdgesNearest)
        sign.frame = NSRect(x: Self.room.width - 2, y: Self.room.height, width: 18, height: 16)
        hint.frame = NSRect(x: Self.room.width + 22, y: Self.room.height, width: inner, height: hintHeight)
        words.frame = NSRect(x: hint.frame.minX, y: hint.frame.maxY + 5, width: inner, height: max(0, wordsHeight - 5))
    }

    private func height(of label: NSTextField, _ width: CGFloat) -> CGFloat {
        label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height.rounded(.up) ?? 0
    }
}

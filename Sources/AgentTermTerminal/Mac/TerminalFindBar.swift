#if os(macOS)
import AppKit

/// Looks for a text in a terminal's lines: ⌘F. Return goes to the earlier
/// place, Shift Return to the later, Escape closes it.
@MainActor
final class TerminalFindBar: NSVisualEffectView, NSSearchFieldDelegate {
    var onFind: ((String) -> Void)?
    var onNext: ((Bool) -> Void)?
    var onClose: (() -> Void)?

    private let field = NSSearchField()
    private let count = NSTextField(labelWithString: "")

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 340, height: 36))
        material = .popover
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 8
        appearance = NSAppearance(named: .darkAqua)
        field.placeholderString = "Find"
        field.delegate = self
        field.sendsWholeSearchString = false
        field.setAccessibilityIdentifier("terminal-find")
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.alignment = .right
        count.setAccessibilityIdentifier("terminal-find-count")
        func button(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!, target: self, action: action)
            button.isBordered = false
            button.toolTip = label
            return button
        }
        let row = NSStackView(views: [
            field, count, button("chevron.up", "Earlier", #selector(earlier)), button("chevron.down", "Later", #selector(later)),
            button("xmark", "Close", #selector(close)),
        ])
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 10)
        row.frame = bounds
        row.autoresizingMask = [.width, .height]
        addSubview(row)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        count.widthAnchor.constraint(equalToConstant: 64).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func takeKeyboard() {
        window?.makeFirstResponder(field)
        field.selectText(nil)
    }

    func show(total: Int, index: Int?) {
        if field.stringValue.isEmpty {
            count.stringValue = ""
        } else if total == 0 {
            count.stringValue = "None"
        } else {
            count.stringValue = index.map { "\($0 + 1) of \(total)" } ?? "\(total)"
        }
    }

    func controlTextDidChange(_ notification: Notification) { onFind?(field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): onNext?(NSApp.currentEvent?.modifierFlags.contains(.shift) != true)
        case #selector(NSResponder.cancelOperation(_:)): onClose?()
        default: return false
        }
        return true
    }

    @objc private func earlier() { onNext?(true) }
    @objc private func later() { onNext?(false) }
    @objc private func close() { onClose?() }
}
#endif

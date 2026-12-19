import AppKit

/// The find bar over the top-right corner of a terminal: a field, "3 of 12", previous, next, done.
@MainActor
final class FindBar: NSView, NSSearchFieldDelegate {
    var onSearch: ((String) -> Void)?
    /// `true` toward older output (up), `false` toward newer.
    var onStep: ((Bool) -> Void)?
    var onClose: (() -> Void)?

    let field = NSSearchField()
    private let count = NSTextField(labelWithString: "")

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 330, height: 34))
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer?.cornerRadius = 7
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor

        field.placeholderString = String(localized: "Find")
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.target = self
        field.action = #selector(fieldChanged)
        count.textColor = .secondaryLabelColor
        count.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        count.alignment = .right

        let older = NSButton(
            image: NSImage(
                systemSymbolName: "chevron.up", accessibilityDescription: String(localized: "Previous match"))!,
            target: self, action: #selector(stepOlder))
        let newer = NSButton(
            image: NSImage(
                systemSymbolName: "chevron.down", accessibilityDescription: String(localized: "Next match"))!,
            target: self, action: #selector(stepNewer))
        let done = NSButton(title: String(localized: "Done"), target: self, action: #selector(close))
        for button in [older, newer, done] {
            button.bezelStyle = .accessoryBarAction
            button.controlSize = .small
        }
        let stack = NSStackView(views: [field, count, older, newer, done])
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            field.widthAnchor.constraint(equalToConstant: 150),
            count.widthAnchor.constraint(greaterThanOrEqualToConstant: 54),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func show(total: Int, index: Int) {
        if field.stringValue.isEmpty {
            count.stringValue = ""
        } else if total == 0 {
            count.stringValue = String(localized: "No matches")
        } else {
            count.stringValue = index >= 0 ? "\(index + 1) / \(total)" : "\(total)"
        }
    }

    private var lastNeedle = ""

    /// The field's action fires on each edit and again on Return; an unchanged needle means Return.
    @objc private func fieldChanged() {
        let needle = field.stringValue
        if needle == lastNeedle, !needle.isEmpty {
            onStep?(!(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false))
            return
        }
        lastNeedle = needle
        onSearch?(needle)
    }
    @objc private func stepOlder() { onStep?(true) }
    @objc private func stepNewer() { onStep?(false) }
    @objc private func close() { onClose?() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
            return true
        default:
            return false
        }
    }
}

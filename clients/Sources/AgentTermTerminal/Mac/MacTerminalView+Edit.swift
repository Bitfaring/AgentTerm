#if os(macOS)
import AgentTermProtocol
import AppKit
import Carbon.HIToolbox
import GhosttyVt
import QuartzCore

/// Copy, paste and find.
extension MacTerminalView {
    @objc public func copy(_ sender: Any?) {
        guard let text = engine.selectedText, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc public func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        sendTyped(Data(SentText.text(text, bracketedPaste: engine.pastesInBrackets).utf8))
    }

    @objc public override func selectAll(_ sender: Any?) {
        engine.selectAll()
        redraw()
    }

    public final var selectedText: String? { engine.selectedText }

    public final var pastesInBrackets: Bool { engine.pastesInBrackets }

    public func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): engine.hasSelection
        case #selector(paste(_:)): NSPasteboard.general.availableType(from: [.string, .fileURL, .png, .tiff]) != nil
        default: true
        }
    }

    @objc public func performFindPanelAction(_ sender: Any?) { performTextFinderAction(sender) }

    public override func performTextFinderAction(_ sender: Any?) {
        switch NSTextFinder.Action(rawValue: (sender as? NSValidatedUserInterfaceItem)?.tag ?? 1) {
        case .nextMatch: findNext(older: true)
        case .previousMatch: findNext(older: false)
        case .hideFindInterface: endFinding()
        default: showFindBar()
        }
    }

    private func showFindBar() {
        let bar = findBar ?? TerminalFindBar()
        if findBar == nil {
            bar.onFind = { [weak self] text in
                guard let self else { return }
                self.show(self.engine.find(text))
            }
            bar.onNext = { [weak self] older in self?.findNext(older: older) }
            bar.onClose = { [weak self] in self?.endFinding() }
            bar.setFrameOrigin(NSPoint(x: bounds.width - bar.frame.width - 12, y: 8))
            bar.autoresizingMask = [.minXMargin, .maxYMargin]
            addSubview(bar)
            findBar = bar
        }
        bar.takeKeyboard()
    }

    private func findNext(older: Bool) {
        guard findBar != nil else { return showFindBar() }
        show(engine.findNext(older: older))
    }

    private func show(_ found: (total: Int, index: Int?)) {
        shift = 0
        findBar?.show(total: found.total, index: found.index)
        redraw()
    }

    private func endFinding() {
        engine.endFinding()
        guard let findBar else { return }
        findBar.removeFromSuperview()
        self.findBar = nil
        window?.makeFirstResponder(self)
        redraw()
    }
}
#endif

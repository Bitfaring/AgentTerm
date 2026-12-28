import AppKit

/// An item of a menu, as it is to be now.
struct MenuEntry {
    var title = ""
    var key = ""
    var modifiers: NSEvent.ModifierFlags = .command
    var symbol: String?
    var isOn = true
    var isChecked = false
    var isSeparator = false
    var help: String?
    var submenu: [MenuEntry]?
    var action: (() -> Void)?

    static let separator = MenuEntry(isSeparator: true)

    /// Words that are only read.
    static func note(_ title: String) -> MenuEntry { MenuEntry(title: title, isOn: false) }
}

/// A menu's item that does what its entry says.
@MainActor
final class EntryItem: NSMenuItem, NSMenuItemValidation {
    private var run: (() -> Void)?
    private var isOn = true

    init(_ entry: MenuEntry) {
        super.init(title: entry.title, action: nil, keyEquivalent: "")
        show(entry)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    func show(_ entry: MenuEntry) {
        if title != entry.title { title = entry.title }
        if keyEquivalent != entry.key { keyEquivalent = entry.key }
        keyEquivalentModifierMask = entry.key.isEmpty ? [] : entry.modifiers
        run = entry.action
        isOn = entry.isOn
        isEnabled = entry.isOn
        state = entry.isChecked ? .on : .off
        toolTip = entry.help
        image = entry.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        if let entries = entry.submenu {
            let menu = submenu ?? NSMenu(title: entry.title)
            menu.show(entries)
            submenu = menu
        } else {
            // The item may have opened a menu before.
            submenu = nil
            target = self
            action = #selector(chosen)
        }
    }

    @objc private func chosen() { run?() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { isOn }
}

extension NSMenu {
    /// Holds these items and no others. The items there are kept and changed:
    /// a menu that is open is not made again under the pointer.
    @MainActor
    func show(_ entries: [MenuEntry]) {
        for (index, entry) in entries.enumerated() {
            let old = index < items.count ? items[index] : nil
            if entry.isSeparator {
                if old?.isSeparatorItem != true {
                    if old != nil { removeItem(at: index) }
                    insertItem(.separator(), at: index)
                }
            } else if let old = old as? EntryItem {
                old.show(entry)
            } else {
                if old != nil { removeItem(at: index) }
                insertItem(EntryItem(entry), at: index)
            }
        }
        while items.count > entries.count { removeItem(at: items.count - 1) }
    }

    /// A menu that opens under the pointer.
    @MainActor
    convenience init(_ entries: [MenuEntry]) {
        self.init(title: "")
        show(entries)
    }
}

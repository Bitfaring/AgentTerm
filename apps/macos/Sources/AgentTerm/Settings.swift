import AppKit

/// What the user can set, kept in UserDefaults. Views listen for `Settings.didChange`.
@MainActor
final class Settings {
    static let shared = Settings()
    static let didChange = Notification.Name("AgentTerm.settingsDidChange")

    enum Appearance: String, CaseIterable {
        case system, light, dark
    }

    static let defaultFontSize: CGFloat = 12
    static let fontSizes: ClosedRange<CGFloat> = 8...36
    static let defaultScrollbackMegabytes = 10

    private enum Key {
        static let fontName = "fontName"
        static let fontSize = "fontSize"
        static let appearance = "appearance"
        static let scrollbackMegabytes = "scrollbackMegabytes"
        static let asksBeforeQuitting = "asksBeforeQuitting"
    }

    private let defaults = UserDefaults.standard

    /// Empty means the system's monospaced font (SF Mono).
    var fontName: String {
        get { defaults.string(forKey: Key.fontName) ?? "" }
        set {
            defaults.set(newValue, forKey: Key.fontName)
            changed()
        }
    }

    var fontSize: CGFloat {
        get {
            let stored = defaults.double(forKey: Key.fontSize)
            return stored > 0 ? CGFloat(stored).clamped(to: Settings.fontSizes) : Settings.defaultFontSize
        }
        set {
            defaults.set(Double(newValue.clamped(to: Settings.fontSizes)), forKey: Key.fontSize)
            changed()
        }
    }

    var appearance: Appearance {
        get { Appearance(rawValue: defaults.string(forKey: Key.appearance) ?? "") ?? .system }
        set {
            defaults.set(newValue.rawValue, forKey: Key.appearance)
            changed()
        }
    }

    /// Scrollback a new tab may keep. Tabs already open keep the limit they started with.
    var scrollbackMegabytes: Int {
        get {
            let stored = defaults.integer(forKey: Key.scrollbackMegabytes)
            return stored > 0 ? stored : Settings.defaultScrollbackMegabytes
        }
        set {
            defaults.set(max(1, newValue), forKey: Key.scrollbackMegabytes)
            changed()
        }
    }

    /// Quitting with tabs open says they keep running in the background, and offers to end them
    /// (owner, 2026-12-19). On until "Don't ask again" in that question, or this switch, turns it off.
    var asksBeforeQuitting: Bool {
        get { defaults.object(forKey: Key.asksBeforeQuitting) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: Key.asksBeforeQuitting)
            changed()
        }
    }

    var font: NSFont {
        if !fontName.isEmpty, let font = NSFont(name: fontName, size: fontSize) { return font }
        return NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }

    /// The appearance terminal colours follow; nil follows the system.
    var nsAppearance: NSAppearance? {
        switch appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    private func changed() {
        NotificationCenter.default.post(name: Settings.didChange, object: self)
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}

/// The Settings window: font, size, appearance, scrollback.
@MainActor
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private let fontPopup = NSPopUpButton()
    private let sizeField = NSTextField()
    private let sizeStepper = NSStepper()
    private let appearancePopup = NSPopUpButton()
    private let scrollbackField = NSTextField()
    private let asksBeforeQuittingBox = NSButton(
        checkboxWithTitle: String(localized: "Ask before quitting while tabs run in the background"), target: nil,
        action: nil)
    private static let systemFontTitle = String(localized: "SF Mono (system)")

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 200),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = String(localized: "Settings")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        build()
        load()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private static func monospacedFamilies() -> [String] {
        let manager = NSFontManager.shared
        return manager.availableFontFamilies.filter { family in
            guard let font = manager.font(withFamily: family, traits: [], weight: 5, size: 12) else { return false }
            return font.isFixedPitch || (CTFontGetSymbolicTraits(font as CTFont).contains(.traitMonoSpace))
        }
    }

    private func build() {
        fontPopup.addItem(withTitle: Self.systemFontTitle)
        fontPopup.menu?.addItem(.separator())
        fontPopup.addItems(withTitles: Self.monospacedFamilies())
        fontPopup.target = self
        fontPopup.action = #selector(fontChosen)

        sizeField.formatter = {
            let formatter = NumberFormatter()
            formatter.minimum = NSNumber(value: Double(Settings.fontSizes.lowerBound))
            formatter.maximum = NSNumber(value: Double(Settings.fontSizes.upperBound))
            return formatter
        }()
        sizeField.target = self
        sizeField.action = #selector(sizeTyped)
        sizeStepper.minValue = Double(Settings.fontSizes.lowerBound)
        sizeStepper.maxValue = Double(Settings.fontSizes.upperBound)
        sizeStepper.increment = 1
        sizeStepper.target = self
        sizeStepper.action = #selector(sizeStepped)

        appearancePopup.addItems(withTitles: [
            String(localized: "Follow the system"), String(localized: "Light"), String(localized: "Dark"),
        ])
        appearancePopup.target = self
        appearancePopup.action = #selector(appearanceChosen)

        scrollbackField.formatter = {
            let formatter = NumberFormatter()
            formatter.minimum = 1
            formatter.maximum = 4096
            return formatter
        }()
        scrollbackField.target = self
        scrollbackField.action = #selector(scrollbackTyped)

        let sizeRow = NSStackView(views: [sizeField, sizeStepper])
        sizeField.widthAnchor.constraint(equalToConstant: 48).isActive = true
        let scrollbackRow = NSStackView(views: [
            scrollbackField, NSTextField(labelWithString: String(localized: "MB a tab, for new tabs")),
        ])
        scrollbackField.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "Font:")), fontPopup],
            [NSTextField(labelWithString: String(localized: "Size:")), sizeRow],
            [NSTextField(labelWithString: String(localized: "Colours:")), appearancePopup],
            [NSTextField(labelWithString: String(localized: "Scrollback:")), scrollbackRow],
            [NSTextField(labelWithString: String(localized: "Quitting:")), asksBeforeQuittingBox],
        ])
        asksBeforeQuittingBox.target = self
        asksBeforeQuittingBox.action = #selector(asksBeforeQuittingToggled)
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 10
        grid.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -20),
        ])
        window?.contentView = content
    }

    private func load() {
        let settings = Settings.shared
        if settings.fontName.isEmpty || fontPopup.item(withTitle: settings.fontName) == nil {
            fontPopup.selectItem(withTitle: Self.systemFontTitle)
        } else {
            fontPopup.selectItem(withTitle: settings.fontName)
        }
        sizeField.doubleValue = Double(settings.fontSize)
        sizeStepper.doubleValue = Double(settings.fontSize)
        appearancePopup.selectItem(at: Settings.Appearance.allCases.firstIndex(of: settings.appearance) ?? 0)
        scrollbackField.integerValue = settings.scrollbackMegabytes
        asksBeforeQuittingBox.state = settings.asksBeforeQuitting ? .on : .off
    }

    func show() {
        load()
        window?.center()
        showWindow(nil)
    }

    @objc private func fontChosen() {
        let title = fontPopup.titleOfSelectedItem ?? ""
        Settings.shared.fontName = title == Self.systemFontTitle ? "" : title
    }

    @objc private func sizeTyped() {
        Settings.shared.fontSize = CGFloat(sizeField.doubleValue)
        load()
    }

    @objc private func sizeStepped() {
        Settings.shared.fontSize = CGFloat(sizeStepper.doubleValue)
        load()
    }

    @objc private func appearanceChosen() {
        Settings.shared.appearance = Settings.Appearance.allCases[max(0, appearancePopup.indexOfSelectedItem)]
    }

    @objc private func asksBeforeQuittingToggled() {
        Settings.shared.asksBeforeQuitting = asksBeforeQuittingBox.state == .on
    }

    @objc private func scrollbackTyped() {
        Settings.shared.scrollbackMegabytes = scrollbackField.integerValue
    }
}

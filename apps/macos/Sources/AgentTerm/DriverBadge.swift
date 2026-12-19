import AppKit

/// "iPhone của Mạnh is using this tab", over the top of a terminal that another device drives: the
/// tab is drawn at that device's size until this window is clicked or typed in.
@MainActor
final class DriverBadge: NSView {
    private static let height: CGFloat = 26
    private static let sideInset: CGFloat = 10

    private let icon = NSImageView()
    private let words = NSTextField(labelWithString: "")

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: Self.height))
        wantsLayer = true
        layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.92).cgColor
        layer?.cornerRadius = Self.height / 2
        icon.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        icon.contentTintColor = .white
        words.font = .systemFont(ofSize: 12, weight: .medium)
        words.textColor = .white
        words.lineBreakMode = .byTruncatingTail
        addSubview(icon)
        addSubview(words)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ driver: TabDriver) {
        icon.image = NSImage(systemSymbolName: driver.symbol, accessibilityDescription: nil)
        words.stringValue = String(
            localized: "\(driver.name) is using this tab · click here to use it")
        setAccessibilityLabel(words.stringValue)
        words.sizeToFit()
        let iconSide: CGFloat = 16
        let width = min(
            Self.sideInset + iconSide + 6 + words.frame.width + Self.sideInset,
            (superview?.bounds.width ?? 600) - 20)
        setFrameSize(NSSize(width: width, height: Self.height))
        icon.frame = NSRect(x: Self.sideInset, y: (Self.height - iconSide) / 2, width: iconSide, height: iconSide)
        let wordsX = icon.frame.maxX + 6
        words.frame = NSRect(
            x: wordsX, y: (Self.height - words.frame.height) / 2,
            width: width - wordsX - Self.sideInset, height: words.frame.height)
    }

    /// Clicks go to the terminal below, which takes the tab back.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

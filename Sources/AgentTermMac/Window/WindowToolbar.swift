import AgentTermProtocol
import AppKit

/// The window's header. Middle: which Mac all of the window is about, then
/// starting an agent on it, the main thing to do here. Pairing an iPhone or
/// another Mac is what sets the app apart, so it sits with them and stands
/// out.
@MainActor
final class WindowToolbar: NSObject, NSToolbarDelegate {
    let toolbar = NSToolbar(identifier: "main")
    private let model: AppModel
    private let bar: HeaderBar
    private static let header = NSToolbarItem.Identifier("header")

    init(model: AppModel) {
        self.model = model
        bar = HeaderBar(model: model)
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [Self.header]
    }

    func update() { bar.update() }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.header, .flexibleSpace] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.header] }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        guard id == Self.header else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.view = bar
        item.visibilityPriority = .high
        // Its buttons have their own shapes.
        item.isBordered = false
        return item
    }
}

/// The buttons of the header, in a row.
private final class HeaderBar: NSView {
    private let model: AppModel
    private let switcher: MacSwitcher
    private let pair = PillButton()
    private var launches: [PillButton] = []
    private let lines = [Ground(.hairline), Ground(.hairline)]

    init(model: AppModel) {
        self.model = model
        switcher = MacSwitcher(model: model)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        pair.look = .init(title: "Pair Device", symbol: "qrcode", symbolWeight: .bold, fill: NSColor(red: 0.33, green: 0.52, blue: 0.96, alpha: 1))
        pair.name("Pair Device", id: "pair-device", help: "Pair an iPhone or another Mac to use this Mac's sessions from it")
        pair.press = { model.showPairing = true }
        for view in [switcher, pair] + lines { addSubview(view) }
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func update() {
        switcher.update()
        showLaunches()
        // Pairing a device is done on the Mac it is paired with.
        pair.isHidden = model.isRemote
        lines[1].isHidden = model.isRemote
        place()
    }

    /// One for every agent AgentTerm knows, plus a plain shell. One that is
    /// not installed on the Mac is there all the same, dimmed, and says how
    /// to install it (#50): here only, as the owner decided; everywhere else
    /// lists the agents that are installed.
    private func showLaunches() {
        let folder = model.workingDirectory, isOn = model.status == .connected
        while launches.count < model.agents.count + 1 {
            let button = PillButton()
            launches.append(button)
            addSubview(button)
        }
        while launches.count > model.agents.count + 1 { launches.removeLast().removeFromSuperview() }
        for (button, agent) in zip(launches, model.agents) {
            button.look = .init(
                title: agent.name, symbol: Theme.symbol(for: agent.id), symbolColor: NSColor(Theme.accent(for: agent.id)),
                mark: agent.isInstalled ? nil : "arrow.down.circle")
            if agent.isInstalled {
                button.name(agent.name, id: "launch-\(agent.id)", help: "Start \(agent.name) in \(folder)")
                button.press = { [model] in model.launch(agent) }
            } else {
                button.name(
                    "\(agent.name), not installed", id: "launch-\(agent.id)",
                    help: AgentInstallGuide.forAgent(agent.id, name: agent.name)?.help(on: model.macName) ?? "\(agent.name) is not installed.")
                button.press = { [model] in model.showInstallGuide(for: agent) }
            }
        }
        if let shell = launches.last {
            shell.look = .init(title: "Shell", symbol: Theme.symbol(for: "shell"), symbolColor: NSColor(Theme.accent(for: "shell")))
            shell.name("Shell", id: "launch-shell", help: "Start a shell in \(folder)")
            shell.press = { [model] in model.launch(nil) }
        }
        for button in launches { button.isOn = isOn }
        setAccessibilityChildrenInNavigationOrder([switcher] + launches + [pair])
    }

    private static let height: CGFloat = 28

    private func place() {
        var x: CGFloat = 0
        func put(_ view: NSView, _ size: NSSize, gap: CGFloat) {
            guard !view.isHidden else { return }
            if x > 0 { x += gap }
            view.frame = NSRect(x: x, y: ((Self.height - size.height) / 2).rounded(toMultipleOf: 0.5), width: size.width, height: size.height)
            x += size.width
        }
        let line = NSSize(width: 1, height: 16)
        put(switcher, switcher.fittingSize, gap: 0)
        put(lines[0], line, gap: 10)
        for (index, button) in launches.enumerated() { put(button, button.fittingSize, gap: index == 0 ? 10 : 6) }
        put(lines[1], line, gap: 10)
        put(pair, pair.fittingSize, gap: 10)
        guard x != width else { return }
        width = x
        invalidateIntrinsicContentSize()
    }

    private var width: CGFloat = 0
    override var intrinsicContentSize: NSSize { NSSize(width: width, height: Self.height) }
}

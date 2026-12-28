import AgentTermProtocol
import AppKit

/// Words laid out by AppKit, for what is read by VoiceOver as text.
@MainActor
func label(_ words: String = "", _ font: NSFont, _ color: NSColor = .labelColor, lines: Int = 1) -> NSTextField {
    let label = lines == 1 ? NSTextField(labelWithString: words) : NSTextField(wrappingLabelWithString: words)
    label.font = font
    label.textColor = color
    label.maximumNumberOfLines = lines
    label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
    label.isSelectable = false
    return label
}

/// The room macOS leaves in a label before its words.
let labelInset: CGFloat = 2

/// macOS's push button, as wide as SwiftUI makes it: 2 points less on each
/// side of its words.
final class PushButton: NSButton {
    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width -= 4
        return size
    }
}

extension NSView {
    /// How large it is seen: a button's own size has room for its shadow in it.
    var shownSize: NSSize {
        let seen = alignmentRect(forFrame: NSRect(origin: .zero, size: fittingSize)).size
        return NSSize(width: seen.width.rounded(.up), height: seen.height.rounded(.up))
    }
}

/// The project's place with no tab in it: starting one.
final class EmptyPlace: Ground {
    private let model: AppModel
    private let picture = NSImageView()
    private let title = label("", .systemFont(ofSize: 22, weight: .semibold), lines: 0)
    private let detail = label("", .systemFont(ofSize: 13), .secondaryLabelColor, lines: 0)
    private let add = PushButton(title: "Add Folder…", target: nil, action: nil)
    private var launches: [PillButton] = []
    private let noAgent = label("", .preferredFont(forTextStyle: .callout), .secondaryLabelColor, lines: 0)
    private let again = PushButton(title: "Check Again", target: nil, action: nil)
    private let problem = label("", .preferredFont(forTextStyle: .callout), NSColor(Theme.removed), lines: 0)

    init(model: AppModel) {
        self.model = model
        super.init()
        picture.image = Symbols.image("terminal", 40, .light, .secondaryLabelColor)
        picture.setAccessibilityLabel("Terminal")
        add.controlSize = .large
        add.keyEquivalent = "\r"
        add.target = self
        add.action = #selector(addFolder)
        again.controlSize = .small
        again.target = self
        again.action = #selector(checkAgain)
        for text in [title, detail, noAgent, problem] { text.alignment = .center }
        for view in [picture, title, detail, add, noAgent, again, problem] { addSubview(view) }
    }

    @objc private func addFolder() { model.addFolder() }
    @objc private func checkAgain() { model.refreshAgents() }

    func update() {
        let folder = model.selectedFolder
        title.stringValue = folder.map { ($0 as NSString).lastPathComponent } ?? "AgentTerm"
        detail.stringValue = folder == nil ? "Add a project folder, then start an agent in it." : "Start an agent in this folder."
        add.isHidden = folder != nil
        showLaunches()
        let isWithoutAgent = model.agentsLoaded && model.installedAgents.isEmpty
        noAgent.stringValue = "No agent CLI was found on \(model.macName)."
        noAgent.isHidden = !isWithoutAgent
        again.isHidden = !isWithoutAgent
        problem.stringValue = model.lastError ?? ""
        problem.isHidden = model.lastError == nil
        needsLayout = true
    }

    private func showLaunches() {
        let agents: [AgentInfo?] = model.installedAgents + [nil]
        while launches.count < agents.count {
            let button = PillButton()
            launches.append(button)
            addSubview(button)
        }
        while launches.count > agents.count { launches.removeLast().removeFromSuperview() }
        for (button, agent) in zip(launches, agents) {
            let id = agent?.id ?? "shell", name = agent?.name ?? "Shell"
            button.look = .init(title: name, symbol: Theme.symbol(for: id), symbolColor: NSColor(Theme.accent(for: id)), large: true)
            button.name(name, id: "launch-\(id)")
            button.press = { [model] in model.launch(agent) }
        }
    }

    // MARK: One under another, in the middle

    private static let gap: CGFloat = 22
    private static let sides: CGFloat = 40

    /// The buttons in rows, each as wide as it asks to be: in a narrow
    /// window they do not all fit in one, and squeezed their labels broke
    /// inside words (#223).
    private func rows(in width: CGFloat) -> [[PillButton]] {
        var rows: [[PillButton]] = [], used: CGFloat = 0
        for button in launches {
            let wide = button.fittingSize.width
            if !rows.isEmpty, used + 10 + wide <= width {
                rows[rows.count - 1].append(button)
                used += 10 + wide
            } else {
                rows.append([button])
                used = wide
            }
        }
        return rows
    }

    override func layout() {
        super.layout()
        let width = max(0, bounds.width - 2 * Self.sides)
        let rows = rows(in: width)
        var lines: [(views: [NSView], above: CGFloat)] = [([picture], 0), ([title], Self.gap), ([detail], 6)]
        if !add.isHidden { lines.append(([add], Self.gap)) }
        for (index, row) in rows.enumerated() { lines.append((row, index == 0 ? Self.gap : 10)) }
        if !noAgent.isHidden { lines += [([noAgent], Self.gap), ([again], 6)] }
        if !problem.isHidden { lines.append(([problem], Self.gap)) }
        func size(_ view: NSView) -> NSSize {
            let fits = (view as? NSTextField)?.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)) ?? view.fittingSize
            return NSSize(width: min(fits.width.rounded(.up), width), height: fits.height.rounded(.up))
        }
        let heights = lines.map { line in line.views.map { size($0).height }.max() ?? 0 }
        var y = (bounds.height - heights.reduce(0, +) - lines.reduce(0) { $0 + $1.above }) / 2
        for (line, height) in zip(lines, heights) {
            y += line.above
            let sizes = line.views.map(size)
            var x = (bounds.width - sizes.reduce(0) { $0 + $1.width } - CGFloat(line.views.count - 1) * 10) / 2
            for (view, size) in zip(line.views, sizes) {
                view.frame = backingAlignedRect(NSRect(x: x, y: y, width: size.width, height: size.height), options: .alignAllEdgesNearest)
                x += size.width + 10
            }
            y += height
        }
    }
}

/// Said in the middle of the window while the host is being reached, or when
/// it cannot be.
final class ReachingPlace: Ground {
    private let model: AppModel
    private let column = NSStackView()
    private var shown: [String] = []
    private var wrapped: [NSTextField] = []

    init(model: AppModel) {
        self.model = model
        super.init(.canvas)
        column.orientation = .vertical
        column.spacing = 12
        addSubview(column)
        update()
    }

    func update() {
        var said: [String]
        switch model.status {
        case .connected: return
        case .connecting: said = [model.remote.map { StateWords.connecting(to: $0.name) } ?? "Starting the AgentTerm host…"]
        case .failed(let reason):
            said = [
                model.remote.map { StateWords.cantReach($0.name) } ?? (model.host.isBroken ? "The AgentTerm host keeps stopping" : "Can't reach the AgentTerm host"),
                // How the last one ended may be known only after it was said
                // that it keeps stopping.
                model.host.isBroken && !model.isRemote ? model.host.brokenReason : reason,
            ]
            if model.isRemote { said.append("remote") }
        }
        guard said != shown else { return }
        shown = said
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if said.count == 1 { showConnecting(said[0]) } else { showFailed(said[0], said[1]) }
        needsLayout = true
    }

    private func showConnecting(_ words: String) {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        column.setViews([spinner, label(words, .systemFont(ofSize: 13), .secondaryLabelColor)], in: .center)
    }

    private func showFailed(_ title: String, _ reason: String) {
        let picture = NSImageView()
        picture.image = Symbols.image("bolt.horizontal.circle", 34, .regular, .secondaryLabelColor)
        let detail = label(reason, .preferredFont(forTextStyle: .callout), .secondaryLabelColor, lines: 0)
        detail.alignment = .center
        let headline = label(title, .preferredFont(forTextStyle: .headline), lines: 0)
        headline.alignment = .center
        wrapped = [headline, detail]
        var views: [NSView] = [picture, headline, detail, PushButton(title: StateWords.tryAgain, target: self, action: #selector(tryAgain))]
        if model.isRemote { views.append(PushButton(title: "Use This Mac", target: self, action: #selector(useThisMac))) }
        column.setViews(views, in: .center)
    }

    @objc private func tryAgain() { model.reconnect() }
    @objc private func useThisMac() { model.switchTo(nil) }

    override func layout() {
        super.layout()
        let room = max(80, bounds.width - 80)
        for (index, text) in wrapped.enumerated() { text.preferredMaxLayoutWidth = index == 0 ? room : min(520, room) }
        let size = column.fittingSize
        column.frame = backingAlignedRect(
            NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height), options: .alignAllEdgesNearest)
    }
}

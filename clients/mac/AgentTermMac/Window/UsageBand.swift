import AgentTermProtocol
import AgentTermTerminal
import AppKit
import SwiftUI

/// What an agent's session has used, under its terminal: the figures of
/// `UsageCell`, as many as fit, and whether its hooks talk to the host.
final class UsageBand: Ground {
    /// A line of a hair, and the figures' two lines with room around them.
    static let height: CGFloat = 47
    private let model: AppModel
    private let line = Ground(.hairline)
    private let figures = UsageFigures()
    private let link = LinkMark()
    private var popover: NSPopover?

    init(model: AppModel) {
        self.model = model
        super.init(.panel)
        for view in [line, figures, link] { addSubview(view) }
    }

    func show(_ session: SessionInfo, agent: String) {
        let name = session.agent == nil ? model.agentName(agent) : session.title
        let account = model.accountUsage[agent]
        let words = session.usage?.modelLine(or: name) ?? name
        figures.look = .init(
            agent: agent, words: words, cells: UsageCell.all(usage: session.usage, account: account), problem: account?.problem ?? "No usage yet")
        figures.press = { [weak self] in self?.showDetails(session.id, agent: agent, name: name) }
        link.isHidden = session.link == nil
        if let said = session.link {
            let typed = session.agent == nil ? name : nil
            link.show(said, typed: typed)
            link.press = { [weak self] in
                guard let self else { return }
                self.open(LinkPopover(session: session.id, first: said, typed: typed).environmentObject(self.model), from: self.link, edge: .minY)
            }
        }
        needsLayout = true
    }

    private func showDetails(_ session: SessionID, agent: String, name: String) {
        open(UsagePopover(session: session, agent: agent, name: name).environmentObject(model), from: figures, edge: .maxY)
    }

    private func open(_ view: some View, from anchor: NSView, edge: NSRectEdge) {
        popover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        let content = NSHostingController(rootView: view)
        // As large as what it holds, before it is placed and while it is
        // open: placed for another size, its arrow is not at the anchor.
        content.sizingOptions = .preferredContentSize
        popover.contentViewController = content
        popover.contentSize = content.view.fittingSize
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: edge)
        self.popover = popover
    }

    override func layout() {
        super.layout()
        line.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1)
        let side = link.isHidden ? 0 : link.width
        link.frame = NSRect(x: bounds.width - side, y: 1, width: side, height: 46)
        figures.frame = NSRect(x: 0, y: 1, width: bounds.width - side, height: 46)
    }
}

/// All that is known of an agent's usage, following it while it is open.
private struct UsagePopover: View {
    @EnvironmentObject private var model: AppModel
    let session: SessionID
    let agent: String
    let name: String

    var body: some View {
        ScrollView {
            UsageDetails(agent: agent, name: name, usage: model.sessions.first { $0.id == session }?.usage, account: model.accountUsage[agent]) {
                model.refreshAccountUsage()
            }
        }
        .frame(width: 380)
        .frame(maxHeight: 520)
    }
}

/// What the hooks' mark says, following the session while it is open.
private struct LinkPopover: View {
    @EnvironmentObject private var model: AppModel
    let session: SessionID
    let first: AgentLink
    let typed: String?

    var body: some View { AgentLinkDetails(link: model.sessions.first { $0.id == session }?.link ?? first, typed: typed) }
}

private let divider = NSColor(white: 1, alpha: 0.08)

private final class UsageFigures: PressView {
    struct Look: Equatable {
        var agent = ""
        var words = ""
        var cells: [UsageCell] = []
        /// Said when there is no figure.
        var problem = ""
    }

    var look = Look() {
        didSet {
            guard look != oldValue else { return }
            // Read as one: the model, and each figure with its name.
            let said = [look.words] + (look.cells.isEmpty ? [look.problem] : look.cells.flatMap { [$0.label, $0.value] + ($0.note.map { [$0] } ?? []) })
            name(said.joined(separator: ", "), id: "usage-bar", help: "Show the account's usage")
            needsDisplay = true
        }
    }

    private static let cellWidth: CGFloat = 132
    private static let sides: CGFloat = 14

    override func draw(_ dirtyRect: NSRect) {
        var x = Self.sides
        if let symbol = Symbols.image(AgentStyle.symbol(for: look.agent), 11.5, .semibold, NSColor(AgentStyle.accent(for: look.agent))) {
            symbol.draw(atX: x, middle: bounds.midY)
            x += symbol.size.width + 6
        }
        let words = Words(look.words, .systemFont(ofSize: 12, weight: .medium), .labelColor.withAlphaComponent(0.9 * NSColor.labelColor.alphaComponent))
        words.draw(atX: x, middle: bounds.midY)
        x += words.size.width + Self.sides
        // The arrow at the end says it opens.
        let arrow = Symbols.image("chevron.up", 9.5, .bold, .tertiaryLabelColor)
        let end = bounds.width - Self.sides * 2 - (arrow?.size.width ?? 0)
        arrow?.draw(atX: end + Self.sides, middle: bounds.midY)
        // Fewer figures on a narrow screen, rather than squeezed until they
        // cannot be read.
        let each = Self.cellWidth + 2 * Self.sides + 1, more: CGFloat = 32
        var count = look.cells.count
        while count > 0, x + CGFloat(count) * each + (count < look.cells.count ? more : 0) > end { count -= 1 }
        guard count > 0 else {
            drawDivider(at: x)
            Words(look.problem, .systemFont(ofSize: 11.5), .secondaryLabelColor).draw(atX: x + 1 + Self.sides, middle: bounds.midY, width: max(0, min(392, end - x)))
            return
        }
        for cell in look.cells.prefix(count) {
            drawDivider(at: x)
            draw(cell, atX: x + 1 + Self.sides)
            x += each
        }
        if count < look.cells.count {
            Words("+\(look.cells.count - count)", .systemFont(ofSize: 11, weight: .medium), .tertiaryLabelColor).draw(atX: x + 12, middle: bounds.midY)
        }
    }

    private func drawDivider(at x: CGFloat) {
        divider.setFill()
        NSRect(x: x, y: (bounds.height - 24) / 2, width: 1, height: 24).fill()
    }

    private func draw(_ cell: UsageCell, atX x: CGFloat) {
        // Its second line is as high as the note, or only as the bar.
        let upper = bounds.midY - (cell.note == nil ? 4 : 8.5), lower = bounds.midY + (cell.note == nil ? 9 : 9.5)
        let label = Words(cell.label, .systemFont(ofSize: 10.5), .secondaryLabelColor)
        label.draw(atX: x, middle: upper)
        let value = Words(cell.value, .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium), NSColor(cell.valueColor))
        value.draw(atX: x + label.size.width + 14, middle: upper)
        var width = Self.cellWidth
        if let note = cell.note {
            let words = Words(note, .monospacedDigitSystemFont(ofSize: 10, weight: .regular), .tertiaryLabelColor)
            words.draw(atX: x + Self.cellWidth - words.size.width, middle: lower)
            width -= words.size.width + 6
        }
        let bar = NSRect(x: x, y: lower - 1.5, width: max(0, width), height: 3)
        NSColor(white: 1, alpha: 0.12).setFill()
        NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        NSColor(cell.barColor).setFill()
        let used = NSRect(x: bar.minX, y: bar.minY, width: max(2, bar.width * min(1, max(0, cell.fill))), height: 3)
        NSBezierPath(roundedRect: used, xRadius: 1.5, yRadius: 1.5).fill()
    }
}

/// Says whether the session's hooks talk to the host (#129).
private final class LinkMark: PressView {
    private var symbol: NSImage?

    init() {
        super.init(frame: .zero)
        isButton = true
    }

    var width: CGFloat { 1 + 24 + (symbol?.size.width ?? 14) }

    func show(_ link: AgentLink, typed: String?) {
        let look: (String, NSColor) =
            link.isWhole ? ("link.circle.fill", .systemGreen) : link.isMissing ? ("exclamationmark.circle.fill", .systemOrange) : ("circle.dotted", .secondaryLabelColor)
        symbol = Symbols.image(look.0, 13.5, .semibold, look.1)
        name(AgentLinkWords.summary(link), id: "agent-link")
        let said = [typed.map(AgentLinkWords.typed), AgentLinkWords.hooks(link.hooks), link.isMissing ? AgentLinkWords.fix : nil]
        setAccessibilityValue(said.compactMap { $0 }.joined(separator: " "))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        divider.setFill()
        NSRect(x: 0, y: (bounds.height - 24) / 2, width: 1, height: 24).fill()
        symbol?.draw(atX: 13, middle: bounds.midY)
    }
}

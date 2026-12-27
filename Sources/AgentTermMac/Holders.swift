import AgentTermProtocol
import SwiftUI

/// The row under the strip (#127): the items of the group in front, those
/// on show marked; a + where one more can be made. An agent's row has the
/// agent first, then its shells, one shell more for it, and at its end what
/// shows and hides them: its area is managed here, not in the area.
struct GroupRow: View {
    // periphery:ignore - drawn again when it changes; read through the model
    /// What is in front, which it shows (#178).
    @EnvironmentObject private var front: FrontState
    @EnvironmentObject private var model: AppModel
    let group: String

    /// Its height, which a terminal does not have.
    static let height: CGFloat = 30

    /// The keys that pick the item of that number in the row in front.
    static func shortcut(_ number: Int) -> String { "⌥⌘\(number)" }

    var body: some View {
        let items = model.members(of: group)
        // The item the keyboard is in; an agent's area shows more than it.
        let keyboard = model.shownMember(of: group)
        let split = model.isShellsSplit(group)
        let isShells = TabID.shellsProject(of: group) != nil
        // An agent's area, or a split Shells tab: several on show, one with the keyboard.
        let area = (!isShells && model.hasArea(group)) || split
        let onShow =
            split ? model.shellsOnShow(of: group) : area ? model.itemsOnShow(of: group) : Set([keyboard].compactMap { $0 })
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(items.enumerated()), id: \.element) { index, item in
                        GroupItemChip(
                            group: group, item: item, selected: onShow.contains(item), keyboard: area && item == keyboard,
                            shortcut: index < 9 ? Self.shortcut(index + 1) : nil
                        )
                        // Its shortcut, told on the pointer too (#171).
                        .help(index < 9 ? "\(Self.shortcut(index + 1)) shows it" : "")
                    }
                }
            }
            Button {
                if isShells { model.launch(nil) } else { model.newShell(besideAgent: group) }
            } label: {
                Label(isShells ? "New Shell" : "Shell", systemImage: "plus")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(isShells ? "New Shell" : "New shell beside this agent, in its folder")
            .accessibilityLabel(isShells ? "New Shell" : "New Shell for the Agent")
            .accessibilityIdentifier(isShells ? "shells-new" : "agent-new-shell")
            Spacer(minLength: 0)
            if isShells {
                ShellSplitToggles(group: group)
            } else if area {
                AgentShellsToggle(agent: group)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("group-row")
    }
}

/// Shows and hides the shell under an agent, at the end of its row (#127).
/// Hidden, its shells keep running.
private struct AgentShellsToggle: View {
    @EnvironmentObject private var model: AppModel
    let agent: String

    var body: some View {
        let hidden = (model.agentAreas[agent] ?? AgentArea()).shellsHidden
        Button {
            model.toggleAgentShells(of: agent)
        } label: {
            Image(systemName: "rectangle.bottomhalf.inset.filled")
                .font(.system(size: 11.5))
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(hidden ? .tertiary : .primary)
        .help(hidden ? "Show its shell under the agent" : "Hide its shells. They keep running, and stay in the list of sessions.")
        .accessibilityLabel(hidden ? "Show Its Shells" : "Hide Its Shells")
        .accessibilityValue(hidden ? "hidden" : "shown")
        .accessibilityIdentifier("agent-part-shells")
    }
}

/// What an item of a group's row shows, and what closing it does.
private struct ItemLook {
    var symbol: String
    var tint: Color = .secondary
    var title: String
    var session: SessionInfo?
    /// What closing it is called, in its menu.
    var closing = "Close"
    /// Its name for assistive tools: "item-" and its session's number;
    /// not the strip's name for an agent's tab, as
    /// the agent is in both.
    var identifier: String
    var close: (() -> Void)?
}

/// One item of a group's row.
private struct GroupItemChip: View {
    @EnvironmentObject private var model: AppModel
    let group: String
    let item: String
    /// On show: the one item of a group of the user's, or one of those an
    /// agent's area shows.
    let selected: Bool
    /// The one the keyboard is in, of those an agent's area shows.
    var keyboard = false
    /// The keys that pick it, for the first nine (#171).
    var shortcut: String?

    var body: some View {
        ItemChip(look: look, selected: selected, keyboard: keyboard, shortcut: shortcut, places: places) { model.selectTab(id: item) }
            // A shell of the user's: dragged to a part of the split tab.
            .modifier(ShellDrag(item: item, enabled: TabID.shellsProject(of: group) != nil))
    }

    /// Where a shell of the user's may be shown in its tab split in three
    /// (the owner's request, 2026-11-21): its menu says each.
    private var places: [ItemPlace] {
        guard TabID.shellsProject(of: group) != nil else { return [] }
        return [(ShellPart.main, ShellSplitWords.left), (.right, ShellSplitWords.right), (.below, ShellSplitWords.below)].map { part, title in
            ItemPlace(title: title) { model.showShell(item, in: part, of: group) }
        }
    }

    private var look: ItemLook {
        if let session = model.session(forTab: item) {
            if let agent = session.agent {
                // "Agent", not its name, which its tab above says: the two
                // would read as one tab twice (#146).
                return ItemLook(
                    symbol: Theme.symbol(for: agent), tint: Theme.accent(for: agent), title: AgentPartWords.agent, session: session,
                    identifier: "item-\(session.id)")
            }
            return ItemLook(symbol: "terminal", title: session.displayName, session: session, closing: "End Session", identifier: "item-\(session.id)") {
                model.requestEnd(session.id)
            }
        }
        return ItemLook(symbol: "questionmark", title: item, identifier: "item-\(item)")
    }
}

private struct ItemChip: View {
    let look: ItemLook
    let selected: Bool
    /// The one the keyboard is in, of several on show: a line under it.
    var keyboard = false
    /// The keys that pick it, at its end as a tab of the strip has its ⌘
    /// and number (#171, the owner's decision, 2026-11-21): the close
    /// button takes their place under the pointer.
    var shortcut: String?
    /// Where else it may be shown, from its menu: a shell of a Shells tab.
    var places: [ItemPlace] = []
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        chip
            .overlay(alignment: .bottom) { if keyboard { Color.accentColor.opacity(0.7).frame(height: 1.5).padding(.horizontal, 6) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(look.title)
            .accessibilityValue(keyboard ? "has the keyboard" : "")
            .accessibilityIdentifier(look.identifier)
            .accessibilityAddTraits(traits)
            .accessibilityAction { select() }
            .accessibilityAction(named: look.closing) { look.close?() }
            .modifier(PlaceActions(places: places))
            // Drawn over the place kept for it at the chip's end: over the
            // chip, it is an element of its own, which the chip's one
            // element would take in otherwise.
            .overlay(alignment: .trailing) {
                if let shortcut {
                    shortcutText(shortcut)
                        .opacity(hovering ? 0 : 1)
                        .padding(.trailing, 8)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier(shortcutIdentifier)
                }
            }
    }

    /// As a tab of the strip shows its ⌘ and number.
    private func shortcutText(_ shortcut: String) -> some View {
        Text(shortcut)
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.tertiary)
            .fixedSize()
    }

    /// "row-shortcut-1" for ⌥⌘1, for the tests.
    private var shortcutIdentifier: String { "row-shortcut-" + String(shortcut?.last.map(String.init) ?? "") }
    private var traits: AccessibilityTraits { selected ? [.isButton, .isSelected] : .isButton }
    private var fill: Color { selected ? Color.white.opacity(0.12) : (hovering ? Color.white.opacity(0.05) : .clear) }

    private var chip: some View {
        HStack(spacing: 5) {
            Image(systemName: look.symbol)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(look.tint)
            Text(look.title)
                .font(.system(size: 11.5, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 170, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            if let session = look.session { AgentStateMark(session: session) }
            if shortcut != nil || look.close != nil {
                ZStack {
                    // Its place: the shortcut is drawn over it (`body`).
                    if let shortcut { shortcutText(shortcut).hidden() }
                    if let close = look.close {
                        CloseButton(help: look.closing, glyph: 8.5, action: close)
                            .opacity(shortcut == nil ? (hovering || selected ? 1 : 0) : (hovering ? 1 : 0))
                            .accessibilityLabel("\(look.closing) \(look.title)")
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(fill))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: select)
        .contextMenu {
            ForEach(places) { place in Button(place.title, action: place.action) }
            if !places.isEmpty { Divider() }
            if let close = look.close { Button(look.closing, action: close) }
        }
    }
}

/// Somewhere an item of the row may be shown, offered in its menu.
struct ItemPlace: Identifiable {
    let title: String
    let action: () -> Void
    var id: String { title }
}

/// An item's places as actions of its own, for VoiceOver and the tests,
/// as its menu has them.
private struct PlaceActions: ViewModifier {
    let places: [ItemPlace]

    func body(content: Content) -> some View {
        places.reduce(AnyView(content)) { view, place in AnyView(view.accessibilityAction(named: place.title, place.action)) }
    }
}

/// A shell of a Shells tab's row, picked up to be dropped on a part of it.
private struct ShellDrag: ViewModifier {
    @EnvironmentObject private var model: AppModel
    let item: String
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.onDrag {
                model.draggedTab = nil
                model.startShellDrag(item)
                let provider = NSItemProvider()
                provider.registerDataRepresentation(forTypeIdentifier: TabDrag.type.identifier, visibility: .ownProcess) { done in
                    done(Data(item.utf8), nil)
                    return nil
                }
                return provider
            }
        } else {
            content
        }
    }
}

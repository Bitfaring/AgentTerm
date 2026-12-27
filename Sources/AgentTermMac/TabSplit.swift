import AgentTermProtocol
import SwiftUI

extension AppModel {
    // Which tabs are on show, and where, is `TabSplit`'s (AgentTermProtocol),
    // one for each project, given the project's tabs.

    private static func splitsKey(_ mac: String?) -> String { mac.map { "tabSplits.\($0)" } ?? "tabSplits" }

    static func savedSplits(for mac: String?) -> [String: TabSplit] {
        UserDefaults.standard.data(forKey: splitsKey(mac)).flatMap { try? JSONDecoder().decode([String: TabSplit].self, from: $0) } ?? [:]
    }

    func saveSplits() {
        if let data = try? JSONEncoder().encode(splits) { UserDefaults.standard.set(data, forKey: Self.splitsKey(remote?.id)) }
    }

    /// The split of the project on show.
    var tabSplit: TabSplit {
        get { splits[shownProject] ?? TabSplit() }
        set { splits[shownProject] = newValue }
    }

    /// The parts on show in the project on show.
    var shownParts: [SplitPart] { tabSplit.parts(in: tabs(in: shownProject)) }

    /// Turns the right or the one below on, with a tab not on show, or a
    /// new shell when there is none; or off, its tab still running and
    /// still in the strip.
    func togglePart(_ part: SplitPart) {
        guard part != .main else { return }
        let members = tabs(in: shownProject)
        var split = tabSplit
        if split.parts(in: members).contains(part) {
            split.turnOff(part)
            tabSplit = split
            adoptFocusedFront()
            focusKeyboard()
            return
        }
        lastPartLaunch += 1
        let request = lastPartLaunch
        switch split.turnOn(part, members: members, request: request) {
        case .shown:
            tabSplit = split
            adoptFocusedFront()
            focusKeyboard()
        case .waiting:
            // None left to show: a new shell, launched with a number of its
            // own, which goes there once the host has given that number back
            // with it and it is in the strip (#189); a session started
            // elsewhere meanwhile is not taken. The part waits until then,
            // or until the host refuses that launch or goes, either of which
            // is said. Not connected, nothing is started and the part does
            // not wait: that is said at once (#202).
            guard canStartSessions() else { return }
            tabSplit = split
            launch(nil, request: request)
        }
    }

    /// Shows a tab in a part, the part turned on if it was off, with the
    /// keyboard: from its menu, or dropped there. The left's tab, with none
    /// free to take its place, stays, and the user is told why (#188).
    func showTab(_ id: String, in part: SplitPart) {
        let members = tabs(in: shownProject)
        guard members.contains(id) else { return }
        var split = tabSplit
        guard split.show(id, in: part, members: members) else {
            notice = TabSplitWords.leftKeepsIt
            return
        }
        tabSplit = split
        adoptFocusedFront()
        focusKeyboard()
    }

    /// Puts the keyboard in a part, as a click there does.
    func focusPart(_ part: SplitPart) {
        guard shownParts.contains(part) else { return }
        var split = tabSplit
        split.focus(part)
        if split != tabSplit { tabSplit = split }
        adoptFocusedFront()
        focusKeyboard()
    }

    func setShares(across: Double? = nil, down: Double? = nil) {
        var split = tabSplit
        split.setShares(across: across, down: down)
        if split != tabSplit { tabSplit = split }
    }

    // MARK: A part waiting for a new shell (#189)

    /// The host made the shell launched for a part, and gave its request
    /// back with it: that part, and no other, takes it.
    func partLaunched(request: Int, session: SessionInfo) {
        changeWaits { $0.launched(request: request, shell: TabID.session(session)) }
    }

    /// The host refused the launch asked with this request: the part that
    /// waited for it waits no more, the others still do.
    func stopPartWait(request: Int) { changeWaits { $0.stopWaiting(request: request) } }

    /// No part waits for a new shell any more: the connection went.
    func stopPartWaits() { changeWaits { $0.stopWaiting() } }

    private func changeWaits(_ change: (inout TabSplit) -> Void) {
        for (project, split) in splits where !split.waits.isEmpty {
            var changed = split
            change(&changed)
            if changed != split { splits[project] = changed }
        }
    }

    // MARK: Dragging

    /// A tab picked up from the strip or the list: dropped on a part, it is
    /// shown there. Forgotten once the mouse is let go, dropped or not, so
    /// that the parts' drop areas do not stay over their terminals.
    func startTabDrag(_ id: String) -> NSItemProvider {
        draggedFolder = nil
        draggedTab = id
        forgetTabDragOnceLetGo(id)
        // Plain data: a terminal does not take it for text to insert.
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: TabDrag.type.identifier, visibility: .ownProcess) { done in
            done(Data(id.utf8), nil)
            return nil
        }
        return provider
    }

    private func forgetTabDragOnceLetGo(_ id: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.draggedTab == id else { return }
            guard NSEvent.pressedMouseButtons == 0 else { return self.forgetTabDragOnceLetGo(id) }
            // A moment for the drop itself, which reads what was dragged.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in if self?.draggedTab == id { self?.draggedTab = nil } }
        }
    }
}

/// The tabs on show in a project: one, or one on the left, one on the right
/// and one below the full width.
struct TabSplitView: View {
    // periphery:ignore - drawn again when it changes; read through the model
    /// What is in front, which it shows (#178).
    @EnvironmentObject private var front: FrontState
    @EnvironmentObject private var model: AppModel
    let paneFocused: Bool

    var body: some View {
        let members = model.tabs(in: model.shownProject)
        let split = model.tabSplit
        let parts = split.parts(in: members)
        if parts.contains(.below) {
            SplitContainer(axis: .stacked, fraction: split.down, setFraction: { model.setShares(down: $0) }) {
                top(split, parts, members)
            } second: {
                part(.below, split, parts, members)
            }
        } else {
            top(split, parts, members)
        }
    }

    @ViewBuilder
    private func top(_ split: TabSplit, _ parts: [SplitPart], _ members: [String]) -> some View {
        if parts.contains(.right) {
            SplitContainer(axis: .sideBySide, fraction: split.across, setFraction: { model.setShares(across: $0) }) {
                part(.main, split, parts, members)
            } second: {
                part(.right, split, parts, members)
            }
        } else {
            part(.main, split, parts, members)
        }
    }

    private func part(_ part: SplitPart, _ split: TabSplit, _ parts: [SplitPart], _ members: [String]) -> some View {
        let focused = paneFocused && split.focusedPart(members: members) == part
        return ZStack {
            Theme.canvas
            if let id = split.tab(in: part, members: members), let session = model.session(forTab: id) {
                SessionContent(session: session, focused: focused).id(session.id)
            }
        }
        .modifier(PartRing(on: focused && parts.count > 1))
        // While a tab is dragged: dropped here, shown here.
        .overlay { if parts.count > 1, let dragged = model.draggedTab, members.contains(dragged) { TabDropArea(part: part) } }
        .background(PaneFrameReader(place: .part(part)))
    }
}

/// The frame of the part the keyboard is in, when several are on show
/// (the owner's request, 2026-11-21): a line at its top was hard to see.
private struct PartRing: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        content.overlay {
            if on {
                Rectangle()
                    .strokeBorder(Color.accentColor.opacity(0.85), lineWidth: 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Where a dragged tab is dropped, over a part.
private struct TabDropArea: View {
    @EnvironmentObject private var model: AppModel
    let part: SplitPart
    @State private var targeted = false

    var body: some View {
        Rectangle()
            .fill(Color.accentColor.opacity(targeted ? 0.18 : 0.001))
            .overlay { if targeted { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2) } }
            .onDrop(of: [TabDrag.type], isTargeted: $targeted) { _ in
                guard let id = model.draggedTab else { return false }
                model.draggedTab = nil
                model.showTab(id, in: part)
                return true
            }
    }
}

/// The buttons at the end of the strip that turn the right and the lower
/// part on and off.
struct SplitToggles: View {
    // periphery:ignore - drawn again when it changes; read through the model
    /// What is in front, which it shows (#178).
    @EnvironmentObject private var front: FrontState
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 2) {
            toggle(.right, symbol: "rectangle.righthalf.inset.filled", on: "Hide the tab on the right", off: "Show a tab on the right")
            toggle(.below, symbol: "rectangle.bottomhalf.inset.filled", on: "Hide the tab below", off: "Show a tab below")
        }
        .padding(.horizontal, 8)
    }

    private func toggle(_ part: SplitPart, symbol: String, on: String, off: String) -> some View {
        let isOn = model.shownParts.contains(part)
        return Button {
            model.togglePart(part)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(isOn ? Color.accentColor : .secondary)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isOn ? on + ". It keeps running, in the strip." : off)
        .accessibilityLabel(isOn ? on : off)
        .accessibilityValue(isOn ? "shown" : "hidden")
        .accessibilityIdentifier("split-\(part.rawValue)")
    }
}

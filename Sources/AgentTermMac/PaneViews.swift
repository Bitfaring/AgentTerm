import AgentTermProtocol
import AgentTermTerminal
import SwiftUI

/// The pane a view is in, for its strip of tabs and what it shows (#69).
private struct PaneIDKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var paneID: String? {
        get { self[PaneIDKey.self] }
        set { self[PaneIDKey.self] = newValue }
    }
}

/// The middle of the window in Sessions: the project on show's one pane.
/// What it shows of the project's tabs is split by `TabSplitView`.
struct WorkspaceView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        PaneView(pane: model.paneLayout.focusedPane)
    }
}

/// Two views side by side or one above the other, with a divider between
/// them that is dragged to give one more room.
struct SplitContainer<First: View, Second: View>: View {
    let axis: PaneLayout.Axis
    let fraction: Double
    /// Called once it is dragged.
    var setFraction: ((Double) -> Void)?
    @ViewBuilder let first: () -> First
    @ViewBuilder let second: () -> Second
    @State private var dragging: Double?

    /// A gutter rather than a line, so that the parts read as parts.
    private static var divider: CGFloat { 6 }

    var body: some View {
        GeometryReader { proxy in
            let total = axis == .sideBySide ? proxy.size.width : proxy.size.height
            let share = CGFloat(dragging ?? fraction)
            let firstLength = max(0, (total - Self.divider) * share)
            let secondLength = max(0, total - Self.divider - firstLength)
            let layout = axis == .sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                first()
                    .frame(width: axis == .sideBySide ? firstLength : nil, height: axis == .stacked ? firstLength : nil)
                // Lighter than the parts on both sides, edged by a line on
                // each, so that where one ends is seen at once.
                Color(white: 0.17)
                    .frame(width: axis == .sideBySide ? Self.divider : nil, height: axis == .stacked ? Self.divider : nil)
                    .overlay {
                        let edge = Color.white.opacity(0.10)
                        if axis == .sideBySide {
                            HStack(spacing: 0) {
                                edge.frame(width: 1); Spacer(minLength: 0); edge.frame(width: 1)
                            }
                        } else {
                            VStack(spacing: 0) {
                                edge.frame(height: 1); Spacer(minLength: 0); edge.frame(height: 1)
                            }
                        }
                    }
                    // A grip in the middle, which says it can be dragged.
                    .overlay {
                        Capsule()
                            .fill(Color.white.opacity(0.35))
                            .frame(width: axis == .sideBySide ? 2 : 28, height: axis == .stacked ? 2 : 28)
                    }
                    .overlay {
                        // A handle wider than the gutter, so it is easy to catch.
                        Color.clear
                            .frame(width: axis == .sideBySide ? 12 : nil, height: axis == .stacked ? 12 : nil)
                            .contentShape(Rectangle())
                            .onHover { inside in
                                if inside { (axis == .sideBySide ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
                            }
                            .gesture(
                                DragGesture(minimumDistance: 1, coordinateSpace: .named(SplitSpace.name))
                                    .onChanged { value in
                                        let at = axis == .sideBySide ? value.location.x : value.location.y
                                        dragging = min(max(Double(at / max(total, 1)), 0.1), 0.9)
                                    }
                                    .onEnded { _ in
                                        if let dragging { setFraction?(dragging) }
                                        dragging = nil
                                    }
                            )
                            .accessibilityLabel("Divider")
                    }
                    // Over both sides, so that its handle can be caught on either.
                    .zIndex(1)
                second()
                    .frame(width: axis == .sideBySide ? secondLength : nil, height: axis == .stacked ? secondLength : nil)
            }
            .coordinateSpace(name: SplitSpace.name)
        }
    }
}

private enum SplitSpace {
    static let name = "split"
}

/// One pane: its strip of tabs, and those on show.
struct PaneView: View {
    // periphery:ignore - drawn again when it changes; read through the model
    /// What is in front, which it shows (#178).
    @EnvironmentObject private var front: FrontState
    @EnvironmentObject private var model: AppModel
    let pane: PaneLayout.Pane

    private var focused: Bool { model.paneLayout.focused == pane.id }

    var body: some View {
        VStack(spacing: 0) {
            SessionTabs(pane: pane)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PaneFrameReader(place: .pane(pane.id)))
        .environment(\.paneID, pane.id)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pane-\(pane.id)")
    }

    @ViewBuilder
    private var content: some View {
        if pane.front != nil {
            TabSplitView(paneFocused: focused)
        } else {
            EmptyPaneView()
        }
    }
}

/// Tells the model where a pane, or a part of it, is in the
/// window, for a click to find it.
struct PaneFrameReader: View {
    @EnvironmentObject private var model: AppModel
    let place: PanePlace
    /// Which reader wrote the place's frame. When a part is made again, as
    /// when a shell comes beside the agent, the new reader
    /// appears before the old one goes: the old one then took the new
    /// one's frame away, and a click in the agent found no part and left
    /// the keyboard where it was (the owner's report, 2026-11-21).
    @State private var token = UUID()

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { model.setPaneFrame(proxy.frame(in: .global), for: place, by: token) }
                .onChange(of: proxy.frame(in: .global)) { _, frame in model.setPaneFrame(frame, for: place, by: token) }
                .onDisappear { model.setPaneFrame(nil, for: place, by: token) }
        }
    }
}

/// A session's terminal, with what goes with it: the banner while another
/// device sizes it, and what an agent has used under it.
struct SessionContent: View {
    // periphery:ignore - drawn again when it changes; read through the model
    /// What is in front, which it shows (#178).
    @EnvironmentObject private var front: FrontState
    @EnvironmentObject private var model: AppModel
    let session: SessionInfo
    /// Whether the keyboard is to be in it: its pane's, and its part's.
    let focused: Bool

    var body: some View {
        if let controller = model.controller(for: session.id) {
            VStack(spacing: 0) {
                let foreign = model.foreignSizes[session.id]
                if let foreign {
                    ForeignSizeBanner(size: foreign, session: session.id)
                }
                TerminalPane(controller: controller, foreignSize: foreign, focused: focused && model.selectedSession == session.id)
                    .id(controller.session)
                    // Which terminal has the keyboard is told by the element
                    // that holds it (PANE-16).
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("terminal-\(session.id)")
                    .overlay {
                        // The session's earlier output is on its way,
                        // megabytes of it: a terminal racing through that
                        // says less than a word that it is loading.
                        if model.replaying.contains(controller.session) {
                            LoadingView("Loading the session…", cover: Theme.canvas.opacity(0.92))
                        }
                    }
                    // The framed preview of another device's screen is
                    // centered, so it gets no one-sided padding.
                    .padding(.horizontal, foreign == nil ? TerminalInsets.horizontal : 0)
                    .padding(.top, foreign == nil ? TerminalInsets.top : 0)
                    // Room under the last row: the rows fill the pane from
                    // the top, so what is left over is anything from nothing
                    // to almost a row, and the last line could sit on the edge.
                    .padding(.bottom, foreign == nil ? TerminalInsets.bottom : 0)
                    .background(Theme.canvas)
                    .background(TerminalAreaReader(insets: foreign == nil ? TerminalInsets.total : CGSize(width: 10, height: 12), reports: focused))
                // What an agent's session has used, under its terminal.
                SessionUsageBar(session: session)
            }
        } else {
            LoadingView("Loading the session…", cover: Theme.canvas)
        }
    }
}

/// What an agent's session has used, under its terminal.
private struct SessionUsageBar: View {
    @EnvironmentObject private var model: AppModel
    let session: SessionInfo
    @State private var showingUsage = false

    var body: some View {
        // An agent typed by hand in a shell has one too, while it runs (#129).
        if let agent = session.agent ?? session.typedAgent {
            let name = session.agent == nil ? model.agentName(agent) : session.title
            Theme.hairline.frame(height: 1)
            HStack(spacing: 0) {
                UsageBar(agent: agent, name: name, usage: session.usage, account: model.accountUsage[agent]) {
                    showingUsage = true
                }
                .help("Show the account's usage")
                .popover(isPresented: $showingUsage, arrowEdge: .bottom) {
                    ScrollView {
                        UsageDetails(agent: agent, name: name, usage: session.usage, account: model.accountUsage[agent]) {
                            model.refreshAccountUsage()
                        }
                    }
                    .frame(width: 380)
                    .frame(maxHeight: 520)
                }
                // Whether its hooks talk to the host.
                if let link = session.link {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1, height: 24)
                    AgentLinkMark(link: link, typed: session.agent == nil ? name : nil)
                }
            }
            .frame(height: 46)
            .background(Theme.panel)
        }
    }
}

/// The project's pane with no tab in it: the launch screen.
private struct EmptyPaneView: View {
    var body: some View {
        WelcomeView().frame(maxWidth: .infinity, maxHeight: .infinity)
            // Where a terminal would go, less its padding, and less the
            // strip of tabs it will have then.
            .background(TerminalAreaReader(insets: TerminalInsets.total, stripShown: false, reports: true))
    }
}

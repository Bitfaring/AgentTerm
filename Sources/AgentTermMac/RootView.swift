import AgentTermProtocol
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            ActivityBar()
            Theme.hairline.frame(width: 1)
            panes
        }
        .background(Theme.canvas)
    }

    private var panes: some View {
        HSplitView {
            if model.showSidebar {
                PlaceList().frame(minWidth: 210, idealWidth: 250, maxWidth: 380)
            }
            // In parts of their own: in one expression, the compiler of a
            // slower machine (CodeQL's) gave up on it.
            MiddleColumn()
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
        }
        .background(Theme.canvas)
        .toolbar {
            // The list at the left is hidden from the bar of places, at the
            // window's edge. Middle: which Mac all of the window is about, then starting an
            // agent on it, the main thing to do here. Pairing an iPhone or
            // another Mac is what sets the app apart, so it sits with them
            // and stands out.
            ToolbarItem(placement: .principal) {
                HStack(spacing: 10) {
                    MacSwitcher()
                    Theme.hairline.frame(width: 1, height: 16)
                    LaunchBar()
                    // Pairing a device is done on the Mac it is paired with.
                    if !model.isRemote {
                        Theme.hairline.frame(width: 1, height: 16)
                        PairButton()
                    }
                }
            }
        }
        .modifier(WindowSheets())
        .modifier(WindowQuestions())
        .modifier(WindowAlerts())
        .modifier(WindowHandoff())
    }
}

// The window's sheets, questions and alerts, each a chain of its own: in
// one with the toolbar, the compiler of a slower machine (CodeQL's) gave up.

struct CenterView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        ZStack {
            Theme.canvas
            switch model.status {
            case .connecting:
                VStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(model.remote.map { StateWords.connecting(to: $0.name) } ?? "Starting the AgentTerm host…").foregroundStyle(.secondary)
                }
            case .failed(let reason):
                VStack(spacing: 12) {
                    Image(systemName: "bolt.horizontal.circle").font(.system(size: 34)).foregroundStyle(.secondary)
                    Text(model.remote.map { StateWords.cantReach($0.name) } ?? (model.host.isBroken ? "The AgentTerm host keeps stopping" : "Can't reach the AgentTerm host"))
                        .font(.headline)
                    // How the last one ended may be known only after it was said that it keeps stopping.
                    Text(model.host.isBroken && !model.isRemote ? model.host.brokenReason : reason)
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .frame(maxWidth: 520)
                    if let remote = model.remote {
                        Text(StateWords.reachAdvice(remote.name, way: remote.way)).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 520)
                    }
                    Button(StateWords.tryAgain) { model.reconnect() }
                    if model.isRemote { Button("Use This Mac") { model.switchTo(nil) } }
                }
                .padding(40)
            case .connected:
                // The panes of the project on show (#69).
                WorkspaceView()
            }
        }
    }
}

/// Tells the model how much room a terminal has, so a new session can be
/// started at the size it will be shown at.
/// The list at the window's left: the place's own.
private struct PlaceList: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        switch model.place {
        case .sessions: SidebarView()
        case .settings: SettingsSections()
        }
    }
}

/// The middle of the window: what stopped, and the
/// terminals with the place over them and the agents' notices floating
/// over both.
private struct MiddleColumn: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Banners()
            // Settings over the terminals rather than in
            // their place, which would start them again when left.
            ZStack {
                Terminals()
                PlaceInTheMiddle()
            }
            // An agent finished, or waits for you: over the content, not
            // above it, so that the terminal keeps its size (#225). What
            // stopped stays a banner above, in the flow.
            // Under the strip of tabs and the row of a tab's items, not on
            // them: what is clicked there stays reachable (#225).
            .overlay(alignment: .top) {
                FloatingNoticeStack(notices: model.notices)
                    .padding(.top, model.place == .sessions && model.selectedSession != nil ? model.tabStripHeight + GroupRow.height : 0)
            }
        }
    }
}

private struct Terminals: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let shown = model.place == .sessions
        CenterView()
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
    }
}

private struct PlaceInTheMiddle: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        switch model.place {
        case .sessions: EmptyView()
        case .settings: SettingsPane()
        }
    }
}

/// Room around the terminal, so its text does not sit on the pane's edges.
enum TerminalInsets {
    static let horizontal: CGFloat = 14
    static let top: CGFloat = 10
    static let bottom: CGFloat = 8
    /// What the padding takes off the terminal's area.
    static let total = CGSize(width: 2 * horizontal, height: top + bottom)
}

/// Tells the model how much room a terminal has, so a new session can be
/// started at the size it will be shown at: the room of the pane the
/// keyboard is in, where a new session goes (#69).
struct TerminalAreaReader: View {
    @EnvironmentObject private var model: AppModel
    /// What to take off for the padding a terminal gets.
    let insets: CGSize
    /// False on the launch screen with no session: the strip of tabs a
    /// session brings is taken off too, and the row of its tab's items
    /// under it (#127).
    var stripShown = true
    /// Whether this is the place a new session would be shown in.
    var reports = true

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { report(proxy.size) }
                .onChange(of: proxy.size) { _, size in report(size) }
                .onChange(of: reports) { _, _ in report(proxy.size) }
        }
    }

    private func report(_ size: CGSize) {
        guard reports else { return }
        let strip = stripShown ? 0 : model.tabStripHeight + GroupRow.height
        model.terminalArea = CGSize(width: size.width - insets.width, height: size.height - insets.height - strip)
    }
}

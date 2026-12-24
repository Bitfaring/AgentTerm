import AgentTermKit
import SwiftUI

struct RootView: View {
    let model: WindowModel
    /// By their sides.
    let terminals: [TerminalView]

    var body: some View {
        let (shown, settings) = (model.shown, model.settings)
        VStack(spacing: 0) {
            ToolBar(model: model)
            Theme.edge.frame(height: 1)
            HStack(spacing: 0) {
                PlacesBar(model: model)
                if settings.isListOpen {
                    SideList(model: model).frame(width: settings.listWidth)
                    Edge(isUpright: true) { model.settings.listWidth += $0 }
                }
                VStack(spacing: 0) {
                    // Over both halves, or under the tabs of the one there is.
                    if shown.split != nil { TopPanel(model: model) }
                    middle
                    if let bottom = shown.view(in: .bottom) {
                        Edge(isUpright: false) { model.settings.bottomHeight -= $0 }
                        Panel(model: model, area: .bottom, shown: bottom).frame(height: settings.bottomHeight)
                    }
                }
                .frame(minWidth: 200)
                if settings.isPanelOpen {
                    Edge(isUpright: true) { model.settings.rightWidth -= $0 }
                    Panel(model: model, area: .right, shown: shown.view(in: .right)).frame(width: settings.rightWidth)
                }
            }
            Theme.edge.frame(height: 1)
            StatusBar(model: model)
        }
        .background(Theme.canvas)
        .foregroundStyle(Theme.text)
        .tint(Theme.main)
        .font(.system(size: 13))
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
        .sheet(isPresented: Binding(get: { model.popup != nil }, set: { if !$0 { model.closePopup() } })) {
            Dialog(model: model)
        }
    }

    private var middle: some View {
        let shown = model.shown
        return GeometryReader { room in
            HalvesLayout(split: shown.split) {
                // Each stays what it is when the other comes or goes, and so does its terminal.
                ForEach(shown.halves) { half in
                    HalfView(model: model, half: half, terminal: terminals[half.side == .first ? 0 : 1])
                }
                if let split = shown.split {
                    let isBeside = split.axis == .sideBySide
                    Edge(isUpright: isBeside) { by in
                        let whole = isBeside ? room.size.width : room.size.height
                        // As it is by now: this may be told more than once before it is drawn.
                        if let now = model.shown.split { model.setShare(now.share + Double(by / max(whole, 1))) }
                    }
                }
            }
        }
        .overlay(alignment: .bottomTrailing) { Cards(model: model) }
        .overlay(alignment: .top) { MessageBanner(model: model).padding(12).padding(.top, 36) }
        .clipped()
    }
}

/// One half or two, and the line between them: as `places` of core/desktop.
private struct HalvesLayout: Layout {
    private static let line: CGFloat = 1
    let split: Shown.Split?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        for (part, place) in zip(subviews, places(in: bounds)) {
            part.place(at: place.origin, proposal: ProposedViewSize(place.size))
        }
    }

    private func places(in bounds: CGRect) -> [CGRect] {
        guard let split else { return [bounds] }
        let isBeside = split.axis == .sideBySide
        let edge: CGRectEdge = isBeside ? .minX : .minY
        let room = (isBeside ? bounds.width : bounds.height) - Self.line
        let (first, rest) = bounds.divided(atDistance: (room * CGFloat(split.share)).rounded(), from: edge)
        let (line, second) = rest.divided(atDistance: Self.line, from: edge)
        return [first, second, line]
    }
}

private struct TopPanel: View {
    let model: WindowModel

    var body: some View {
        if let top = model.shown.view(in: .top) {
            Panel(model: model, area: .top, shown: top)
                .frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true)
            Theme.edge.frame(height: 1)
        }
    }
}

/// The tabs of a half, and its terminal or what is in the terminal's place.
private struct HalfView: View {
    let model: WindowModel
    let half: Shown.Half
    let terminal: TerminalView

    var body: some View {
        VStack(spacing: 0) {
            TabBar(model: model, half: half)
            Theme.edge.frame(height: 1)
            if model.shown.split == nil { TopPanel(model: model) }
            ZStack {
                // It stays, under what is in its place: a session is not drawn anew each time.
                Terminal(view: terminal, settings: model.settings)
                if let center = half.center {
                    PluginPage(model: model, view: center).background(Theme.canvas)
                } else if !half.isTerminalSeen {
                    StartPage(model: model, side: half.side)
                }
            }
            .overlay(alignment: .bottom) {
                if half.isTerminalSeen, let name = half.onScreen.usedBy {
                    UsedBy(name: name) { model.core?.on(half.side).act("takeControl") }
                }
            }
        }
        .clipped()
        // The user goes on where they press. The terminal says so itself.
        .simultaneousGesture(TapGesture().onEnded { model.turn(to: half.side) })
    }
}

struct Terminal: NSViewRepresentable {
    let view: TerminalView
    /// So that a change of the font is heard of.
    let settings: Settings

    func makeNSView(context: Context) -> TerminalView { view }
    func updateNSView(_ view: TerminalView, context: Context) { view.fit() }
}

// The bars

struct ToolBar: View {
    /// That of AppKit's own, which places the window's buttons.
    static let height: CGFloat = 52
    /// The window's own buttons.
    private static let lights: CGFloat = 84

    let model: WindowModel

    var body: some View {
        ZStack {
            Theme.bar
            Grip()
            ViewThatFits(in: .horizontal) {
                pills(areLabelled: true)
                pills(areLabelled: false)
                pills(areLabelled: false, isShort: true)
            }
            .padding(.leading, Self.lights + 38)
            .padding(.trailing, 48)
            HStack {
                IconButton(symbol: "macwindow.badge.plus", label: "\(Words.newWindow) (⌘N)", size: 30, font: 14) {
                    NSApp.sendAction(#selector(AppDelegate.newWindow), to: nil, from: nil)
                }
                Spacer()
                IconButton(symbol: "sidebar.right", label: Words.panel, size: 30, font: 14) {
                    model.settings.isPanelOpen.toggle()
                }
            }
            .padding(.leading, Self.lights)
            .padding(.trailing, 8)
        }
        .frame(height: Self.height)
    }

    /// Which computer all of the window is about, what can be started on it, and pairing.
    private func pills(areLabelled: Bool, isShort: Bool = false) -> some View {
        let state = model.state
        return HStack(spacing: 8) {
            if let computer = state.computer {
                Menu {
                    ComputersMenu(model: model)
                } label: {
                    // Another color for another computer, which is hard to miss.
                    let back = computer.isHere ? Theme.main : Theme.away
                    Pill(
                        symbol: "desktopcomputer", label: computer.label, tint: state.isConnected ? .white : Theme.orange,
                        back: state.isConnected ? back : nil, hasMenu: true, isLabelled: !isShort)
                }
            }
            if state.isConnected {
                if state.computer != nil { divider }
                ForEach(state.launchers) { launcher in
                    Button {
                        model.start(.launcher(launcher))
                    } label: {
                        Pill(
                            symbol: Symbols.named(launcher.icon), label: launcher.title, tint: launcher.color.color,
                            isLabelled: areLabelled)
                    }
                }
                Button {
                    model.start(.terminal)
                } label: {
                    Pill(symbol: "terminal", label: Words.terminal, isLabelled: areLabelled)
                }
            }
            if state.isHere {
                divider
                Button {
                    model.pairDevice()
                } label: {
                    Pill(
                        symbol: "iphone", label: Words.pair, tint: .white, back: Theme.main, isLabelled: !isShort)
                }
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
    }

    private var divider: some View { Theme.edge.frame(width: 1, height: 16) }
}

struct ComputersMenu: View {
    let model: WindowModel

    var body: some View {
        let state = model.state
        ForEach(state.computers) { computer in
            Toggle(computer.label, isOn: Binding(get: { state.current == computer.id }, set: { _ in model.connect(computer.id) }))
        }
        Divider()
        Button(Words.addComputer) { model.addComputer() }
        ForEach(state.computers.filter { !$0.isHere }) { computer in
            Button(Words.forgetMenu(computer.name)) { model.askForget(computer) }
        }
    }
}

/// Asks what to start: one of the agents there are, or a terminal of one of the shells.
struct StartButton: View {
    let model: WindowModel
    /// Where it is started, when it is not where the user is.
    var side: Side?

    var body: some View {
        Menu {
            ForEach(model.state.launchers) { launcher in
                Button(launcher.title) { model.start(.launcher(launcher), in: side) }
            }
            if !model.state.launchers.isEmpty { Divider() }
            Button(model.shown.terminal) { model.start(.terminal, in: side) }
            ForEach(model.shown.shells, id: \.self) { shell in
                Button(shell) { model.start(.shell(shell), in: side) }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.dim).frame(width: 26, height: 26).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(Words.start).accessibilityLabel(Words.start)
    }
}

/// The bar at the window's left edge. The place that is shown hides its list when pressed again.
struct PlacesBar: View {
    let model: WindowModel

    var body: some View {
        let shown = model.shown.view(in: .left)?.id
        VStack(spacing: 0) {
            Place(symbol: "terminal", label: Words.sessions, isShown: model.settings.isListOpen && shown == nil) {
                model.showSessions()
            }
            ForEach(model.shown.views[.left] ?? []) { view in
                Place(symbol: Symbols.named(view.icon), label: view.title, isShown: shown == view.id) {
                    if shown == view.id { model.hide(view.id) } else { model.show(view.id) }
                }
                .contextMenu { ViewMenu(model: model, view: view) }
            }
            Spacer()
            if model.state.isHere {
                Place(symbol: "puzzlepiece.extension", label: Words.plugins, isShown: false) { model.show(.plugins) }
            }
            Place(symbol: "gearshape", label: Words.options, isShown: false) { model.show(.options) }
        }
        .padding(.vertical, 6)
        .frame(width: 46)
        .background(Theme.places)
    }

    private struct Place: View {
        let symbol: String
        let label: String
        let isShown: Bool
        let action: () -> Void
        @State private var isUnder = false

        var body: some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 16))
                    .foregroundStyle(isShown ? Theme.text : isUnder ? Theme.text.opacity(0.85) : Theme.dim)
                    .frame(width: 46, height: 40)
                    .overlay(alignment: .leading) { if isShown { Theme.blue.frame(width: 2) } }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { isUnder = $0 }
            .help(label)
            .accessibilityLabel(label)
        }
    }
}

/// Where a view can go.
struct ViewMenu: View {
    let model: WindowModel
    let view: PluginView

    var body: some View {
        let now = model.shown.area(of: view)
        ForEach(Area.allCases.filter { $0 != now }, id: \.self) { area in
            Button(Words.move(to: area)) { model.move(view.id, to: area) }
        }
        Divider()
        Button(Words.hide) { model.hide(view.id) }
    }
}

/// What the bar of places opened: the sessions, or a view.
struct SideList: View {
    let model: WindowModel

    var body: some View {
        let view = model.shown.view(in: .left)
        VStack(spacing: 0) {
            HStack {
                Text((view?.title ?? Words.sessions).uppercased())
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.dim)
                Spacer()
                if view == nil, model.state.isConnected {
                    StartButton(model: model)
                }
            }
            .padding(.leading, 14).padding(.trailing, 8)
            .frame(height: 37)
            if let view {
                PluginPage(model: model, view: view.id)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.state.sessions) { SessionRow(model: model, session: $0) }
                    }
                    .padding(.horizontal, 8)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.chrome)
    }
}

private struct SessionRow: View {
    let model: WindowModel
    let session: Session
    @State private var isUnder = false

    var body: some View {
        let isChosen = model.shown.halves.contains { $0.center == nil && $0.onScreen.shown == session.id }
        HStack(spacing: 8) {
            SessionIcon(model: model, session: session)
            Text(session.title).lineLimit(1).layoutPriority(1)
            Text(Folders.name(session.cwd)).font(.system(size: 12)).foregroundStyle(Theme.faint).lineLimit(1)
            Spacer(minLength: 0)
            if isUnder {
                IconButton(symbol: "xmark", label: Words.end, size: 22, font: 9) { model.askEnd(session.id) }
            }
        }
        .padding(.leading, 8).padding(.trailing, 4)
        .frame(height: 32)
        .background(isChosen ? Theme.chosen : isUnder ? Theme.hover : .clear, in: .rect(cornerRadius: 5))
        .pressed { model.open(session.id) }
        .onHover { isUnder = $0 }
    }
}

/// With a dot when something in it is for the user.
private struct SessionIcon: View {
    let model: WindowModel
    let session: Session

    var body: some View {
        Image(systemName: session.symbol)
            .font(.system(size: 12, weight: .medium)).foregroundStyle(session.tint)
            .symbolEffect(.pulse, isActive: session.look?.isBusy == true)
            .frame(width: 18)
            .overlay(alignment: .topTrailing) {
                if let notice = model.state.notice(of: session.id) { Dot(color: notice.tint).offset(x: 3, y: -4) }
            }
    }
}

/// The sessions, and the views that were opened in the place of the terminal.
struct TabBar: View {
    let model: WindowModel
    let half: Shown.Half

    var body: some View {
        let isInUse = model.shown.split != nil && model.shown.side == half.side
        HStack(spacing: 0) {
            tabs
            if model.shown.canSplit, half.isAtTheCorner {
                splitButton(.sideBySide, "square.split.2x1", Words.splitRight, "⌘D")
                splitButton(.stacked, "square.split.1x2", Words.splitDown, "⇧⌘D").padding(.trailing, 8)
            }
        }
        .frame(height: 36)
        .background(Theme.chrome)
        .overlay(alignment: .top) { if isInUse { Theme.main.frame(height: 2) } }
    }

    /// That of the way the window is split already makes it one again.
    private func splitButton(_ axis: Shown.Axis, _ symbol: String, _ name: String, _ keys: String) -> some View {
        let isSo = model.shown.split?.axis == axis
        return IconButton(
            symbol: symbol, label: "\(isSo ? Words.join : name) (\(keys))", tint: isSo ? Theme.blue : Theme.dim
        ) { model.split(by: axis) }
    }

    private var tabs: some View {
        let state = model.state
        let shown = half.center == nil ? half.onScreen.shown : nil
        return ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(state.sessions.filter { half.tabs.contains($0.id) }) { session in
                        Tab(
                            title: session.title, isOpen: shown == session.id, open: { model.open(session.id) },
                            close: { model.askEnd(session.id) }
                        ) { SessionIcon(model: model, session: session) }
                        .help(session.cwd)
                        .id(session.id)
                    }
                    ForEach(half.opened) { view in
                        Tab(
                            title: view.title, isOpen: half.center == view.id, open: { model.show(view.id) },
                            close: { model.hide(view.id) }
                        ) {
                            Image(systemName: Symbols.named(view.icon)).font(.system(size: 12)).foregroundStyle(Theme.blue)
                        }
                        .contextMenu { ViewMenu(model: model, view: view) }
                    }
                    if state.isConnected {
                        StartButton(model: model, side: half.side)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 36)
            }
            .onChange(of: shown) { _, shown in if let shown { reader.scrollTo(shown) } }
        }
    }

    private struct Tab<Icon: View>: View {
        let title: String
        let isOpen: Bool
        let open: () -> Void
        let close: () -> Void
        @ViewBuilder let icon: Icon
        @State private var isUnder = false

        var body: some View {
            HStack(spacing: 6) {
                icon
                Text(title).font(.system(size: 12.5)).lineLimit(1).foregroundStyle(isOpen ? Theme.text : Theme.dim)
                Spacer(minLength: 0)
                IconButton(symbol: "xmark", label: "Close", size: 20, font: 8.5, action: close)
                    .opacity(isOpen || isUnder ? 1 : 0)
            }
            .padding(.leading, 9).padding(.trailing, 4)
            .frame(minWidth: 96, maxWidth: 220)
            .frame(height: 27)
            .fixedSize()
            .background(isOpen ? Theme.raised : isUnder ? Theme.hover : .clear, in: .rect(cornerRadius: 6))
            .pressed(isOpen ? [.isButton, .isSelected] : .isButton, perform: open)
            .onHover { isUnder = $0 }
        }
    }
}

struct StatusBar: View {
    let model: WindowModel

    var body: some View {
        let state = model.state
        HStack(spacing: 8) {
            Dot(color: state.isConnected ? Theme.green : Theme.orange)
            // Which computer it is, the tool bar says.
            let path = state.session(model.shown.half?.onScreen.open)?.cwd
            Text(state.isConnected ? path ?? Words.connected : Words.connecting)
                .foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.head)
            Spacer()
            if model.shown.isTerminalSeen, let size = model.gridSize {
                Text("\(size.cols) × \(size.rows)").foregroundStyle(Theme.faint).monospacedDigit()
            }
            ForEach(model.shown.loose, id: \.view.id) { loose in
                let (view, isShown) = (loose.view, loose.isShown)
                IconButton(
                    symbol: Symbols.named(view.icon), label: view.title, size: 24, font: 11.5,
                    tint: isShown ? Theme.blue : Theme.dim
                ) { if isShown { model.hide(view.id) } else { model.show(view.id) } }
                .contextMenu { ViewMenu(model: model, view: view) }
            }
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 12)
        .frame(height: 25)
        .background(Theme.chrome)
    }
}

// In the place of a terminal, and over it

struct StartPage: View {
    let model: WindowModel
    let side: Side

    var body: some View {
        let state = model.state
        VStack(spacing: 0) {
            Text(Words.app).font(.system(size: 22, weight: .semibold)).padding(.bottom, 8)
            if model.shown.folder == nil {
                Text(Words.folderWhy).foregroundStyle(Theme.dim).padding(.bottom, 20)
                Button {
                    model.chooseFolder()
                } label: {
                    Text(Words.openFolder).fontWeight(.semibold).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 40)
                        .background(Theme.main, in: .rect(cornerRadius: 6)).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .frame(width: 440)
                .padding(.bottom, 18)
                folders
            } else {
                Text(state.isConnected ? Words.tagline : Words.connecting).foregroundStyle(Theme.dim).padding(.bottom, 24)
                if state.isConnected {
                    VStack(spacing: 6) {
                        ForEach(state.launchers) { launcher in
                            Choice(symbol: Symbols.named(launcher.icon), label: launcher.title, tint: launcher.color.color) {
                                model.start(.launcher(launcher), in: side)
                            }
                        }
                        Choice(symbol: "terminal", label: model.shown.terminal, tint: Theme.text, keys: "⌘T") {
                            model.start(.terminal, in: side)
                        }
                        ForEach(model.shown.shells, id: \.self) { shell in
                            Choice(symbol: "terminal", label: shell, tint: Theme.text) {
                                model.start(.shell(shell), in: side)
                            }
                        }
                    }
                    .frame(width: 300)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
    }

    private var folders: some View {
        let isHere = model.state.current == Computer.here
        let home = NSHomeDirectory()
        let hasHome = isHere && !model.shown.recent.contains { Folders.isSame($0, home) }
        return VStack(alignment: .leading, spacing: 4) {
            if !model.shown.recent.isEmpty || hasHome {
                Text(Words.recent).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
                    .padding(.leading, 10).padding(.bottom, 4)
            }
            ForEach(model.shown.recent, id: \.self) { folder in
                Choice(symbol: "folder", label: isHere ? Folders.shortened(folder) : folder, tint: Theme.dim) {
                    model.open(folder: folder)
                } remove: {
                    model.forget(folder: folder)
                }
            }
            if hasHome { Choice(symbol: "house", label: "~", tint: Theme.dim) { model.open(folder: home) } }
        }
        .frame(width: 440)
    }

    private struct Choice: View {
        let symbol: String
        let label: String
        let tint: Color
        var keys = ""
        let action: () -> Void
        var remove: (() -> Void)?
        @State private var isUnder = false

        var body: some View {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 20)
                Text(label).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 0)
                Text(keys).foregroundStyle(Theme.faint)
                if let remove, isUnder {
                    IconButton(symbol: "xmark", label: Words.forgetFolder, size: 24, font: 9, action: remove)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(Theme.panel, in: .rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).fill(isUnder ? Theme.hover : .clear).allowsHitTesting(false) }
            .pressed(perform: action)
            .onHover { isUnder = $0 }
        }
    }
}

/// Somebody else uses the terminal that is shown, at their size.
struct UsedBy: View {
    let name: String
    let take: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Text(Words.usedBy(name))
            Button(Words.useHere, action: take).buttonStyle(.borderedProminent)
        }
        .padding(.leading, 16).padding([.vertical, .trailing], 8)
        .floating()
        .padding(14)
    }
}

/// What waits for the user in sessions that are not on screen, in the corner of the terminal.
struct Cards: View {
    private static let most = 3
    let model: WindowModel

    var body: some View {
        VStack(spacing: 10) {
            ForEach(model.shown.cards.prefix(Self.most).reversed()) { notice in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(notice.title).fontWeight(.semibold).foregroundStyle(Theme.yellow).lineLimit(1)
                        Spacer()
                        IconButton(symbol: "xmark", label: Words.hide, size: 22, font: 9) { model.hide(notice) }
                    }
                    Text(notice.text.trimmingCharacters(in: .whitespacesAndNewlines)).lineLimit(8)
                    if !notice.buttons.isEmpty {
                        HStack {
                            ForEach(Array(notice.buttons.enumerated()), id: \.offset) { index, button in
                                if index == 0 {
                                    Button(button.title) { model.answer(notice, button.action) }
                                        .buttonStyle(.borderedProminent)
                                } else {
                                    Button(button.title) { model.answer(notice, button.action) }
                                }
                            }
                        }
                    }
                }
                .padding(12)
                .frame(width: 360, alignment: .leading)
                .floating()
                .onTapGesture { if let session = notice.session { model.open(session) } }
            }
        }
        .padding(12)
    }
}

struct MessageBanner: View {
    let model: WindowModel

    var body: some View {
        if let message = model.state.message {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.orange)
                Text(message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                IconButton(symbol: "xmark", label: Words.hide, size: 20, font: 9) { model.act("dismiss") }
            }
            .padding(10)
            .floating()
            .frame(maxWidth: 560)
        }
    }
}

extension View {
    fileprivate func floating() -> some View {
        background(Theme.panel, in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.edge) }
            .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
    }
}

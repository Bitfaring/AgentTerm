import AgentTermKit
import SwiftUI

struct RootView: View {
    let model: WindowModel
    let terminal: TerminalView

    var body: some View {
        let (state, settings) = (model.state, model.settings)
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
                    TabBar(model: model)
                    Theme.edge.frame(height: 1)
                    if let top = settings.view(in: .top, of: state) {
                        Panel(model: model, area: .top, shown: top)
                            .frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true)
                        Theme.edge.frame(height: 1)
                    }
                    middle
                    if let bottom = settings.view(in: .bottom, of: state) {
                        Edge(isUpright: false) { model.settings.bottomHeight -= $0 }
                        Panel(model: model, area: .bottom, shown: bottom).frame(height: settings.bottomHeight)
                    }
                }
                .frame(minWidth: 200)
                if let right = settings.view(in: .right, of: state) {
                    Edge(isUpright: true) { model.settings.rightWidth -= $0 }
                    Panel(model: model, area: .right, shown: right).frame(width: settings.rightWidth)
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
        ZStack {
            // It stays, under what is in its place: a session is not drawn anew each time.
            Terminal(view: terminal, settings: model.settings)
            if let center = model.center {
                PluginPage(model: model, view: center).background(Theme.canvas)
            } else if !model.isTerminalSeen {
                StartPage(model: model)
            }
        }
        .overlay(alignment: .bottom) {
            if model.isTerminalSeen, let name = model.state.usedBy { UsedBy(name: name) { model.act("takeControl") } }
        }
        .overlay(alignment: .bottomTrailing) { Cards(model: model) }
        .overlay(alignment: .top) { MessageBanner(model: model).padding(12) }
        .clipped()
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
            .padding(.leading, Self.lights)
            .padding(.trailing, 48)
            HStack {
                Spacer()
                if !model.settings.views(in: .right, of: model.state).isEmpty {
                    IconButton(symbol: "sidebar.right", label: Words.panel, size: 30, font: 14) {
                        model.settings.isPanelOpen.toggle()
                    }
                }
            }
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
                divider
            }
            Menu {
                FoldersMenu(model: model)
            } label: {
                Pill(
                    symbol: "folder", label: model.folder.map(Folders.name) ?? Words.openFolder, tint: Theme.blue,
                    hasMenu: true, isLabelled: !isShort)
            }
            if state.isConnected {
                divider
                ForEach(state.launchers) { launcher in
                    Button {
                        model.start(launcher)
                    } label: {
                        Pill(
                            symbol: Symbols.named(launcher.icon), label: launcher.title, tint: launcher.color.color,
                            isLabelled: areLabelled)
                    }
                }
                Button {
                    model.start(nil)
                } label: {
                    Pill(symbol: "terminal", label: Words.terminal, isLabelled: areLabelled)
                }
            }
            if state.isHere {
                divider
                let connected = state.devices.first(where: \.isConnected)
                Button {
                    model.pairDevice()
                } label: {
                    Pill(
                        symbol: "iphone", label: connected?.name ?? Words.pair,
                        tint: connected == nil ? .white : Theme.green, back: connected == nil ? Theme.main : nil,
                        isLabelled: !isShort)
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

struct FoldersMenu: View {
    let model: WindowModel

    var body: some View {
        ForEach(model.recent, id: \.self) { folder in
            let isNow = model.folder.map { Folders.isSame($0, folder) } ?? false
            Toggle(Folders.shortened(folder), isOn: Binding(get: { isNow }, set: { _ in model.open(folder: folder) }))
        }
        if !model.recent.isEmpty { Divider() }
        Button(Words.openFolder) { model.chooseFolder() }
    }
}

/// The bar at the window's left edge. The place that is shown hides its list when pressed again.
struct PlacesBar: View {
    let model: WindowModel

    var body: some View {
        let (state, settings) = (model.state, model.settings)
        let shown = settings.view(in: .left, of: state)?.id
        VStack(spacing: 0) {
            Place(symbol: "terminal", label: Words.sessions, isShown: settings.isListOpen && shown == nil) {
                model.showSessions()
            }
            ForEach(settings.views(in: .left, of: state)) { view in
                Place(symbol: Symbols.named(view.icon), label: view.title, isShown: shown == view.id) {
                    if shown == view.id { model.hide(view.id) } else { model.show(view.id) }
                }
                .contextMenu { ViewMenu(model: model, view: view) }
            }
            Spacer()
            if state.isHere {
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
        let now = model.settings.area(of: view)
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
        let view = model.settings.view(in: .left, of: model.state)
        VStack(spacing: 0) {
            HStack {
                Text((view?.title ?? Words.sessions).uppercased())
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.dim)
                Spacer()
                if view == nil, model.state.isConnected {
                    IconButton(symbol: "plus", label: Words.newTerminal) { model.start(nil) }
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
        let isChosen = model.state.shown == session.id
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

    var body: some View {
        let state = model.state
        let shown = model.center == nil ? state.shown : nil
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(state.sessions) { session in
                        Tab(
                            title: session.title, isOpen: shown == session.id, open: { model.open(session.id) },
                            close: { model.askEnd(session.id) }
                        ) { SessionIcon(model: model, session: session) }
                        .help(session.cwd)
                        .id(session.id)
                    }
                    ForEach(model.opened, id: \.self) { id in
                        if let view = state.views.first(where: { $0.id == id }) {
                            Tab(
                                title: view.title, isOpen: model.center == id, open: { model.show(id) },
                                close: { model.hide(id) }
                            ) {
                                Image(systemName: Symbols.named(view.icon)).font(.system(size: 12)).foregroundStyle(Theme.blue)
                            }
                            .contextMenu { ViewMenu(model: model, view: view) }
                        }
                    }
                    if state.isConnected {
                        IconButton(symbol: "plus", label: "\(Words.newTerminal) (⌘T)") { model.start(nil) }
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 36)
            }
            .onChange(of: shown) { _, shown in if let shown { reader.scrollTo(shown) } }
        }
        .frame(height: 36)
        .background(Theme.chrome)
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
            let path = state.session(state.open)?.cwd
            Text(state.isConnected ? path ?? Words.connected : Words.connecting)
                .foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.head)
            Spacer()
            if model.isTerminalSeen, let size = model.gridSize {
                Text("\(size.cols) × \(size.rows)").foregroundStyle(Theme.faint).monospacedDigit()
            }
            ForEach(others(state)) { view in
                let isShown = isShown(view)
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

    /// The views without a place of their own in the window's bars.
    private func others(_ state: CoreState) -> [PluginView] {
        state.views.filter { view in
            switch model.settings.area(of: view) {
            case .left, .right: false
            // The plugin's other views open it, with something in it.
            case .center: !isOpenedByAnother(view, state.views)
            case .top, .bottom: true
            }
        }
    }

    private func isOpenedByAnother(_ view: PluginView, _ views: [PluginView]) -> Bool {
        let plugin = { (view: PluginView) in view.id.split(separator: "/").first }
        return view.area == .center && views.contains { $0.area != .center && plugin($0) == plugin(view) }
    }

    private func isShown(_ view: PluginView) -> Bool {
        let area = model.settings.area(of: view)
        return area == .center ? model.center == view.id : model.settings.shown[area.rawValue] == view.id
    }
}

// In the place of a terminal, and over it

struct StartPage: View {
    let model: WindowModel

    var body: some View {
        let state = model.state
        VStack(spacing: 0) {
            Text(Words.app).font(.system(size: 22, weight: .semibold)).padding(.bottom, 8)
            if model.folder == nil {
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
                                model.start(launcher)
                            }
                        }
                        Choice(symbol: "terminal", label: Words.terminal, tint: Theme.text, keys: "⌘T") { model.start(nil) }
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
        let hasHome = isHere && !model.recent.contains { Folders.isSame($0, home) }
        return VStack(alignment: .leading, spacing: 4) {
            if !model.recent.isEmpty || hasHome {
                Text(Words.recent).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
                    .padding(.leading, 10).padding(.bottom, 4)
            }
            ForEach(model.recent, id: \.self) { folder in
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
            ForEach(model.cards.prefix(Self.most).reversed()) { notice in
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

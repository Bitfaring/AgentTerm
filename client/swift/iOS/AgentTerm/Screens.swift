import AgentTermKit
import SwiftUI

/// What asks before something is stopped or forgotten.
private struct Careful {
    let title: String
    let detail: String
    let act: String
    let confirm: () -> Void
}

extension View {
    fileprivate func asking(_ asked: Binding<Careful?>) -> some View {
        confirmationDialog(
            asked.wrappedValue?.title ?? "",
            isPresented: Binding(get: { asked.wrappedValue != nil }, set: { if !$0 { asked.wrappedValue = nil } }),
            titleVisibility: .visible, presenting: asked.wrappedValue
        ) { careful in
            Button(careful.act, role: .destructive, action: careful.confirm)
            Button(Words.cancel, role: .cancel) {}
        } message: {
            Text($0.detail)
        }
    }

    /// Lists and pages in the app's own colors.
    func canvas() -> some View {
        scrollContentBackground(.hidden).background(Theme.canvas)
            .toolbarBackground(Theme.chrome, for: .navigationBar)
    }

    /// Text does not run over the whole of an iPad.
    func readable() -> some View { frame(maxWidth: 700).frame(maxWidth: .infinity) }
}

struct OptionsButton: View {
    let model: PhoneModel
    var body: some View {
        Button(Words.options, systemImage: "gearshape") { model.sheet = .options }
    }
}

struct ComputersScreen: View {
    let model: PhoneModel
    @State private var link = ""
    @State private var asked: Careful?

    var body: some View {
        List {
            Text(Words.phoneTagline).foregroundStyle(Theme.dim).listRowBackground(Color.clear)
            if !model.state.computers.isEmpty {
                Section(Words.computers) {
                    ForEach(model.state.computers) { computer in
                        Button {
                            model.act("connect", computer.id)
                        } label: {
                            Label(computer.name, systemImage: "desktopcomputer").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .swipeActions { forget(computer) }
                        .contextMenu { forget(computer) }
                    }
                }
                .listRowBackground(Theme.panel)
            }
            Section(Words.pairComputer) {
                Text(Words.pairComputerSteps).foregroundStyle(Theme.dim)
                Button {
                    model.sheet = .scanner
                } label: {
                    Label(model.isPairing ? Words.adding : Words.scan, systemImage: "qrcode.viewfinder")
                        .fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.main)
                .disabled(model.isPairing)
                HStack {
                    TextField(Words.pasteLink, text: $link)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .submitLabel(.go).onSubmit(pair)
                    Button(Words.add, action: pair)
                        .disabled(link.isEmpty || model.isPairing).buttonStyle(.borderless)
                }
                .listRowSeparator(.hidden)
            }
            .listRowBackground(Theme.panel)
        }
        .readable()
        .canvas()
        .navigationTitle(Words.app)
        .toolbar { OptionsButton(model: model) }
        .asking($asked)
    }

    private func forget(_ computer: Computer) -> some View {
        Button(Words.forget, systemImage: "trash", role: .destructive) {
            asked = Careful(
                title: Words.forgetQuestion(computer.name), detail: Words.forgetWarning(computer.name), act: Words.forget
            ) { model.forget(computer) }
        }
    }

    private func pair() {
        model.pair(link)
        link = ""
    }
}

struct ComputerScreen: View {
    let model: PhoneModel
    private var notices = Notices.shared
    @State private var asked: Careful?

    init(model: PhoneModel) { self.model = model }

    var body: some View {
        let state = model.state
        List {
            Label {
                Text(state.isConnected ? Words.connected : state.message ?? Words.connecting).foregroundStyle(Theme.dim)
            } icon: {
                Circle().fill(state.isConnected ? Theme.green : Theme.orange).frame(width: 8, height: 8)
            }
            .listRowBackground(Color.clear)
            if state.isConnected, model.preferences.wantsNotices, notices.isUndecided { Section { NoticesCard(model: model) } }
            ForEach(model.questions) { question in
                Section { QuestionCard(model: model, notice: question) }.listRowBackground(Theme.panel)
            }
            Section(Words.sessions) {
                if state.sessions.isEmpty { Text(Words.noSessions).foregroundStyle(Theme.dim) }
                ForEach(state.sessions) { session in
                    Button {
                        model.open(session.id)
                    } label: {
                        SessionRow(session: session, notice: state.notice(of: session.id))
                    }
                    .swipeActions { end(session) }
                    .contextMenu { end(session) }
                }
            }
            .listRowBackground(Theme.panel)
            if !model.views.isEmpty {
                Section(Words.views) {
                    ForEach(model.views) { view in
                        Button {
                            model.show(view.id)
                        } label: {
                            Label(view.title, systemImage: Symbols.named(view.icon))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .listRowBackground(Theme.panel)
            }
        }
        .readable()
        .canvas()
        .safeAreaInset(edge: .bottom, spacing: 0) { if state.isConnected { StartPanel(model: model) } }
        .navigationTitle(state.computer?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { OptionsButton(model: model) }
        .asking($asked)
    }

    private func end(_ session: Session) -> some View {
        Button(Words.end, systemImage: "xmark", role: .destructive) {
            asked = Careful(title: Words.endQuestion(session.title), detail: Words.endWarning, act: Words.end) {
                model.core?.end(session.id)
            }
        }
    }
}

private struct SessionRow: View {
    let session: Session
    let notice: Notice?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: session.look.map { Symbols.named($0.icon) } ?? "terminal")
                .foregroundStyle(session.look?.color.color ?? Theme.dim).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title).fontWeight(.medium).lineLimit(1)
                if let notice {
                    Text(notice.title).font(.subheadline).foregroundStyle(notice.isQuestion ? Theme.yellow : Theme.green)
                } else if session.look?.isBusy == true {
                    Text(Words.working).font(.subheadline).foregroundStyle(Theme.dim)
                }
                Text(session.cwd).font(.footnote).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.faint)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Asked in our words first: iOS asks once.
private struct NoticesCard: View {
    let model: PhoneModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Words.noticesTitle).fontWeight(.semibold)
            Text(Words.noticesReason).font(.subheadline).foregroundStyle(Theme.dim)
            HStack {
                Spacer()
                Button(Words.notNow) { model.preferences.wantsNotices = false }
                Button(Words.turnOn) { Task { model.preferences.wantsNotices = await Notices.shared.ask() } }
                    .fontWeight(.semibold)
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 4)
        .listRowBackground(Theme.panel)
    }
}

/// Something in a session that waits for the user, to be answered without opening it.
struct QuestionCard: View {
    let model: PhoneModel
    let notice: Notice
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(notice.title).fontWeight(.semibold).foregroundStyle(Theme.yellow)
                Spacer()
                Button(Words.hide, systemImage: "xmark") { model.hide(notice) }
                    .labelStyle(.iconOnly).foregroundStyle(Theme.dim).buttonStyle(.borderless)
            }
            Text(notice.text).font(.subheadline).lineLimit(12)
                .onTapGesture { if let session = notice.session { model.open(session) } }
            Flow {
                ForEach(Array(notice.buttons.enumerated()), id: \.offset) { index, button in
                    if index == 0 {
                        Button(button.title) { model.answer(notice.id, action: button.action) }
                            .buttonStyle(.borderedProminent).tint(Theme.main)
                    } else {
                        Button(button.title) { model.answer(notice.id, action: button.action) }.buttonStyle(.bordered)
                    }
                }
            }
            if let input = notice.input {
                HStack {
                    TextField(input, text: $text, axis: .vertical).lineLimit(1...4)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Theme.raised, in: .rect(cornerRadius: 10))
                    Button(Words.send) {
                        model.answer(notice.id, text: text)
                        text = ""
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).buttonStyle(.bordered)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// What can be started, and where.
private struct StartPanel: View {
    let model: PhoneModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                model.chooseFolder()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "folder").foregroundStyle(Theme.blue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.folder.map(Folders.name) ?? Words.openFolder).lineLimit(1)
                        if let folder = model.folder {
                            Text(folder).font(.footnote).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.head)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(Theme.dim)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Theme.raised, in: .rect(cornerRadius: 12))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Flow {
                Button {
                    model.start(nil)
                } label: {
                    Label(Words.terminal, systemImage: "terminal")
                }
                .buttonStyle(.borderedProminent).tint(Theme.main)
                ForEach(model.state.launchers) { launcher in
                    Button {
                        model.start(launcher)
                    } label: {
                        Label(launcher.title, systemImage: Symbols.named(launcher.icon))
                    }
                    .buttonStyle(.bordered).tint(launcher.color.color)
                }
            }
            .controlSize(.large)
        }
        .padding(16)
        .readable()
        .background(Theme.chrome)
        .overlay(alignment: .top) { Theme.edge.frame(height: 1) }
    }
}

struct TerminalScreen: View {
    let model: PhoneModel
    @Environment(\.verticalSizeClass) private var height
    @State private var isKeyboardUp = false

    var body: some View {
        let state = model.state
        VStack(spacing: 0) {
            if state.isConnected, state.open != nil, !state.isOurs {
                HStack {
                    Text(Words.usedBy(state.usedBy ?? Words.anotherDevice)).font(.footnote).foregroundStyle(Theme.dim)
                    Spacer()
                    Button(Words.useHere) { model.act("takeControl") }.buttonStyle(.bordered).controlSize(.small)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Theme.chrome)
            }
            Terminal(model: model, preferences: model.preferences)
                // Over it: a terminal of another size each time something is asked would be in the way.
                .overlay(alignment: .top) {
                    if let question = model.questions.first {
                        QuestionCard(model: model, notice: question)
                            .padding(12)
                            .background(Theme.panel, in: .rect(cornerRadius: 12))
                            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.edge) }
                            .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
                            .frame(maxWidth: 480)
                            .padding(8)
                    }
                }
            KeyRow(model: model, isKeyboardUp: isKeyboardUp)
        }
        .background(Color(cgColor: Theme.cgColor(Theme.terminal)))
        .navigationTitle(state.session(state.shown)?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.chrome, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        // On its side, a phone's keyboard leaves room for little else.
        .toolbar(height == .compact && isKeyboardUp ? .hidden : .visible, for: .navigationBar)
        .toolbar {
            if state.isConnected {
                SessionMenu(model: model)
            } else {
                Text(Words.connecting).font(.footnote).foregroundStyle(Theme.orange)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardUp = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardUp = false
        }
    }
}

/// What can be started beside the session, and seen of it.
private struct SessionMenu: View {
    let model: PhoneModel

    var body: some View {
        Menu(Words.more, systemImage: "ellipsis.circle") {
            Section(Words.start) {
                Button(Words.terminal, systemImage: "plus") { model.startBeside(nil) }
                ForEach(model.state.launchers) { launcher in
                    Button(launcher.title, systemImage: "plus") { model.startBeside(launcher) }
                }
            }
            Section(Words.views) {
                ForEach(model.views) { view in
                    Button(view.title, systemImage: Symbols.named(view.icon)) { model.show(view.id) }
                }
            }
        }
    }
}

/// What a phone's keyboard lacks. Control and Alt hold for the next key.
private struct KeyRow: View {
    let model: PhoneModel
    let isKeyboardUp: Bool

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    key("esc", .escape)
                    key("tab", .tab)
                    cap("⇧tab") { model.terminal?.press(.tab, .shift) }
                    hold("ctrl", .control)
                    hold("alt", .alt)
                    cap("^C") { model.terminal?.type("c", .control) }
                    key("←", .left)
                    key("↑", .up)
                    key("↓", .down)
                    key("→", .right)
                    // The system's own button: it does not ask about the clipboard each time.
                    PasteButton(payloadType: String.self) { texts in
                        let text = texts.joined(separator: "\n")
                        Task { @MainActor in model.terminal?.paste(text: text) }
                    }
                    .labelStyle(.iconOnly).tint(Theme.panel).buttonBorderShape(.roundedRectangle(radius: 9))
                    ForEach(["|", "/", "~", "-", "_"], id: \.self) { symbol in
                        cap(symbol) {
                            guard let terminal = model.terminal else { return }
                            terminal.type(symbol, terminal.takeHeld())
                        }
                    }
                    key("home", .home)
                    key("end", .end)
                    key("pgup", .pageUp)
                    key("pgdn", .pageDown)
                }
                .padding(6)
            }
            // An iPad's keyboard has a key for it.
            if isKeyboardUp, UIDevice.current.userInterfaceIdiom == .phone {
                Button(Words.hideKeyboard, systemImage: "keyboard.chevron.compact.down") {
                    _ = model.terminal?.resignFirstResponder()
                }
                .labelStyle(.iconOnly).frame(width: 48, height: 40)
            }
        }
        .background(Theme.chrome)
    }

    private func key(_ label: String, _ key: Key) -> some View { cap(label) { model.terminal?.press(key) } }

    private func hold(_ label: String, _ modifier: Modifiers) -> some View {
        cap(label, isHeld: model.held.contains(modifier)) { model.held.formSymmetricDifference(modifier) }
    }

    private func cap(_ label: String, isHeld: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 15, weight: .medium))
                .foregroundStyle(isHeld ? .white : Theme.text)
                .padding(.horizontal, 10).frame(minWidth: 44, minHeight: 40)
                .background(isHeld ? Theme.main : Theme.raised, in: .rect(cornerRadius: 9))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isHeld ? .isSelected : [])
    }
}

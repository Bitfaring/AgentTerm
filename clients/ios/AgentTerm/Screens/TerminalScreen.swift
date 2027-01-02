import AgentTermProtocol
import AgentTermTerminal
import SwiftUI

/// A session's terminal, sized to this screen, with a key bar and a compose
/// field.
struct TerminalScreen: View {
    @EnvironmentObject private var model: PhoneModel
    /// The computer the session runs on.
    @EnvironmentObject private var link: MacLink
    let session: SessionID
    @State private var confirmingEnd = false
    @State private var showingUsage = false
    /// What the agent asks is being answered under the terminal.
    @State private var isAnswering = false
    @StateObject private var keyboard = KeyboardWatcher()
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.dismiss) private var dismiss

    /// A phone on its side: far wider than it is high, and with the
    /// keyboard up there is hardly any height left. The navigation bar, the
    /// key bar and the message field would take all of it between them, so
    /// there they share one row and the terminal has the rest.
    private var isOnItsSide: Bool { verticalSize == .compact }

    /// What the agents' forms were answered in when they were tried (#382).
    private static let rowsForAQuestion = 40

    private var controller: TerminalController? {
        link.controller?.session == session ? link.controller : nil
    }

    private var readAnswer: some View { ReadAnswerButton(reader: model.reader, answer: link.session(session)?.state?.answer) }

    /// Text size and ending the session; on its side, which has no room for
    /// its button, reading the answer aloud too.
    private var sessionMenu: some View {
        Menu {
            if isOnItsSide {
                readAnswer
                Divider()
            }
            Button {
                model.looks.changeFontSize(by: 1)
            } label: {
                Label("Larger Text", systemImage: "textformat.size.larger")
            }
            Button {
                model.looks.changeFontSize(by: -1)
            } label: {
                Label("Smaller Text", systemImage: "textformat.size.smaller")
            }
            Divider()
            Button(role: .destructive) {
                confirmingEnd = true
            } label: {
                Label("End Session", systemImage: "xmark.circle")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityIdentifier("session-menu")
    }

    var body: some View {
        VStack(spacing: 0) {
            if link.status != .connected {
                // The session is still running on the Mac. The app is
                // getting back to it by itself; nothing to do but wait.
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Reconnecting to \(link.name)…")
                        .font(.footnote)
                        .lineLimit(1)
                    Spacer()
                    Button("Try Now") { link.retry() }
                        .font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Palette.panel)
                .accessibilityIdentifier("reconnecting")
            }
            terminalColumn
        }
        .background(Palette.canvas.ignoresSafeArea())
        // With what its agent is doing, when that is known (#3).
        .navigationTitle(link.session(session).map { info in info.doing.map { "\(info.displayName) · \($0)" } ?? info.displayName } ?? "Session")
        // The terminal needs the room, and its own bars are under it.
        .toolbar(.hidden, for: .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isOnItsSide ? .hidden : .visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) { SessionTitle(link: link, session: session, saysWhatIsLeft: keyboard.isUp) }
            ToolbarItem(placement: .topBarTrailing) { readAnswer }
            ToolbarItem(placement: .topBarTrailing) {
                sessionMenu
            }
        }
        .confirmationDialog(CloseWords.endQuestion("this session"), isPresented: $confirmingEnd, titleVisibility: .visible) {
            Button(CloseWords.endButton, role: .destructive) { link.end(session) }
        } message: {
            Text(CloseWords.endMessage)
        }
        .sheet(item: $link.openFile) { FileScreen(link: link, file: $0) }
        .fullScreenCover(item: $link.openPage) { WebPageScreen(link: link, page: $0) }
        .onReceive(model.reader.problems) { model.say($0) }
        .onAppear { link.open(session) }
        .onDisappear { link.leave(session) }
    }

    /// The terminal on screen, with its bars.
    @ViewBuilder private var terminalColumn: some View {
        VStack(spacing: 0) {
            if let size = link.foreignSize {
                ForeignSizeBanner(size: size)
            }
            if let controller {
                TerminalPane(controller: controller, foreignSize: link.foreignSize, leastRows: isAnswering ? Self.rowsForAQuestion : 0)
                    .id(ObjectIdentifier(controller))
                    .accessibilityIdentifier("terminal")
                    .overlay {
                        // The session's earlier output is on its way, up to
                        // megabytes of it: a terminal racing through all of
                        // that says less than a word that it is loading.
                        if link.replaying == session {
                            LoadingView("Loading the session…", cover: Palette.canvas.opacity(0.92))
                        }
                    }
                    .overlay(alignment: .top) {
                        // Earlier lines on their way, scrolled to the top of
                        // what was loaded: a strip, the screen stays (HIST-6).
                        if link.loadingHistory == session {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Loading earlier lines…").font(.footnote)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(Palette.panel))
                            .padding(.top, 6)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("loading-history")
                        }
                        // How many earlier lines were asked for, for the tests:
                        // a strip may come and go faster than they can look.
                        Color.clear.frame(width: 1, height: 1)
                            .accessibilityElement()
                            .accessibilityIdentifier("history-loaded")
                            .accessibilityValue(link.historyLoaded.map(String.init) ?? "")
                    }
                    // Room around the text, so it does not sit on the
                    // screen's edges; under the last row too, which can
                    // otherwise sit right on what is below.
                    .padding(.horizontal, link.foreignSize == nil ? TerminalInsets.horizontal(onItsSide: isOnItsSide) : 0)
                    .padding(.vertical, link.foreignSize == nil ? TerminalInsets.vertical : 0)
                if isOnItsSide {
                    HStack(spacing: 0) {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 17, weight: .semibold))
                                .frame(width: 40, height: 40)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Back")
                        .accessibilityIdentifier("terminal-back")
                        KeyBar(controller: controller)
                            .containerRelativeFrame(.horizontal) { width, _ in width * 0.36 }
                        ComposeBar(controller: controller, isOnItsSide: true, isAnswering: $isAnswering)
                        sessionMenu
                            .frame(width: 40, height: 40)
                    }
                    .background(Palette.panel)
                    .overlay(alignment: .top) { Palette.hairline.frame(height: 1) }
                } else {
                    // An agent typed by hand in a shell has one too, while it runs (#129).
                    // With the keyboard up the terminal has its room, and the
                    // title says what is left.
                    if !keyboard.isUp, let info = link.session(session), let agent = info.agent ?? info.typedAgent {
                        HStack(spacing: 0) {
                            UsageBar(agent: agent, name: info.agent == nil ? link.agentName(agent) : info.title, usage: info.usage, account: link.accountUsage[agent], compact: true) {
                                showingUsage = true
                            }
                            // Whether its hooks talk to the Mac.
                            if let hooks = info.link {
                                Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1, height: 22)
                                AgentLinkMark(link: hooks, typed: info.agent == nil ? link.agentName(agent) : nil, compact: true)
                            }
                        }
                        .frame(height: 38)
                        .background(Palette.panel)
                        .sheet(isPresented: $showingUsage) {
                            ScrollView {
                                UsageDetails(agent: agent, name: info.title, usage: info.usage, account: link.accountUsage[agent]) {
                                    link.refreshAccountUsage()
                                }
                            }
                            .background(Palette.canvas.ignoresSafeArea())
                            .presentationDetents([.medium, .large])
                            .preferredColorScheme(.dark)
                        }
                    }
                    KeyBar(controller: controller)
                    ComposeBar(controller: controller, isAnswering: $isAnswering)
                }
            } else {
                LoadingView("Opening the session…")
            }
        }
    }
}

/// Hosts the SwiftTerm view.
private struct TerminalPane: UIViewRepresentable {
    let controller: TerminalController
    /// The grid another device imposed, while it drives the session.
    let foreignSize: TermSize?
    let leastRows: Int

    func makeUIView(context: Context) -> TerminalContainerView {
        TerminalContainerView()
    }

    func updateUIView(_ container: TerminalContainerView, context: Context) {
        container.show(controller, foreignSize: foreignSize, leastRows: leastRows)
    }
}

private struct ForeignSizeBanner: View {
    /// The computer the session runs on.
    @EnvironmentObject private var link: MacLink
    let size: TermSize

    var body: some View {
        HStack(spacing: 8) {
            // The device's own icon; none for a Mac (#157).
            if let symbol = SizeDriver.symbol(for: link.sizeDriver) { Image(systemName: symbol).foregroundStyle(.secondary) }
            Text(SizeDriver.inUse(by: link.sizeDriver, size: size))
                .font(.footnote)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer()
            Button(StateWords.useThisSize) { link.takeControl() }
                .font(.footnote.weight(.semibold))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Palette.panel)
    }
}

/// Keys a phone keyboard does not have.
private struct KeyBar: View {
    let controller: TerminalController
    @ObservedObject private var layout = PhoneModel.shared.keyBar
    @StateObject private var keyboard = KeyboardWatcher()

    var body: some View {
        HStack(spacing: 0) {
            if !layout.keys.isEmpty { keys } else if keyboard.isUp { Spacer() }
            if keyboard.isUp {
                // Stays in place at the end of the bar while the keys
                // scroll: the keyboard covers half of the terminal, and
                // this is the way to have it back.
                HideKeyboardButton().padding(.horizontal, 8)
            }
        }
        .background(Palette.panel)
        .overlay(alignment: .top) { Palette.hairline.frame(height: 1) }
    }

    private func press(_ key: BarKey) {
        switch key.press {
        case .bytes(let bytes): controller.type(bytes)
        case .up: controller.view.sendKeyUp()
        case .down: controller.view.sendKeyDown()
        case .left: controller.view.sendKeyLeft()
        case .right: controller.view.sendKeyRight()
        }
    }

    private var keys: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(layout.keys) { key in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        press(key)
                    } label: {
                        KeyCap(key: key)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(key.name)
                    .accessibilityIdentifier("key-\(key.name)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
    }
}

/// Text is written here with the normal iOS keyboard and input methods, then
/// sent to the terminal as finished text. Composition (Vietnamese Telex, for
/// one) never happens inside the terminal emulator this way.
///
/// What is written and not sent yet is kept for the session: it is there
/// again when the terminal, or the app, is opened the next time.
///
/// The prompt and the answer to what the agent asks are two texts (#232):
/// while the agent asks, a button opens the place to answer it, and Send in
/// the prompt does not send, or the agent would take the prompt as its
/// answer (`ComposeSend`).
private struct ComposeBar: View {
    @EnvironmentObject private var model: PhoneModel
    /// The computer the session runs on.
    @EnvironmentObject private var link: MacLink
    let controller: TerminalController
    /// In the one row a phone on its side has for everything.
    var isOnItsSide = false
    /// For the terminal, which keeps the whole question then.
    @Binding var isAnswering: Bool
    @State private var text = ""
    @State private var answer = ""
    @State private var picked = ComposeSend.Side.prompt
    /// The choices ticked of a question that takes several.
    @State private var ticked: Set<Int> = []
    /// The state an answer was sent to from here, while the agent is in it.
    @State private var answered: AgentState?
    /// Why the last Send did not send, until the agent's state changes.
    @State private var held: String?
    /// What goes to the agent with the message, and whether it is on its way.
    @State private var pictures: [PictureToSend] = []
    @State private var isSendingPictures = false
    @FocusState private var focused: Bool
    @StateObject private var dictation = Dictation()
    /// What dictation wrote last: anything else in the field was typed.
    @State private var dictated: String?
    @Environment(\.scenePhase) private var scenePhase

    private var state: AgentState? { link.session(controller.session)?.state }
    private var side: ComposeSend.Side { ComposeSend.side(picked, state: state) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if side == .answer, let state, let question = ComposeSend.question(of: state) {
                answerPlace(state: state, question: question)
            } else if state?.isWaiting == true {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let held {
                        Text(held)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .lineLimit(isOnItsSide ? 1 : 3)
                            .accessibilityIdentifier("compose-held")
                    }
                    Spacer(minLength: 0)
                    Button {
                        show(.answer)
                    } label: {
                        Label(ComposeWords.answerButton, systemImage: "questionmark.bubble")
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    .accessibilityIdentifier("compose-answer-button")
                }
            } else if let held {
                // Why the last Send did not send, with no question asked:
                // the Mac is not connected (#280).
                Text(held)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .lineLimit(isOnItsSide ? 1 : 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("compose-held")
            }
            if let words = dictationWords {
                Text(words)
                    .font(.footnote)
                    .foregroundStyle(dictation.problem == nil ? Color.secondary : Color.orange)
                    .lineLimit(isOnItsSide ? 1 : 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("dictation-says")
            }
            if side == .prompt, !pictures.isEmpty {
                PictureStrip(pictures: pictures, areGoing: isSendingPictures, isSmall: isOnItsSide) { gone in pictures.removeAll { $0 == gone } }
            }
            HStack(alignment: .bottom, spacing: 8) {
                PromptMenu(
                    isSmall: isOnItsSide, picturesLeft: takesPictures ? SentPicture.mostAtOnce - pictures.count : nil,
                    noPictures: link.status == .connected ? link.files.problem : nil, add: put, addPictures: put, say: { held = $0 }
                )
                .disabled(isSendingPictures)
                Group {
                    if side == .answer {
                        TextField(hasChoices ? ComposeWords.ownAnswerField : ComposeWords.answerField, text: $answer, axis: .vertical)
                            .accessibilityIdentifier("compose-answer")
                    } else {
                        TextField("Message", text: $text, axis: .vertical)
                            .accessibilityIdentifier("compose")
                    }
                }
                .lineLimit(isOnItsSide ? 1...2 : 1...5)
                .focused($focused)
                .padding(.horizontal, 14)
                .padding(.vertical, isOnItsSide ? 7 : 9)
                .background(RoundedRectangle(cornerRadius: 19, style: .continuous).fill(Palette.raised))
                if Dictation.isThere {
                    DictationButton(dictation: dictation, isSmall: isOnItsSide, toggle: toggleDictation)
                }
                if side == .answer, let question = ComposeSend.question(of: state), question.takesSeveral {
                    Button(ComposeWords.sendSeveral(question)) {
                        dictation.stop()
                        sendAnswer(answer, picked: ticked.sorted().map { question.choices[$0] })
                    }
                    .font(.headline)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(.orange)
                    .foregroundStyle(Palette.canvas)
                    .disabled(answered == state || ticked.isEmpty && answer.allSatisfy(\.isWhitespace))
                    .accessibilityIdentifier("compose-send-several")
                } else {
                    Button {
                        // What is still worked on would come into the field after it was sent.
                        dictation.stop()
                        if side == .answer { sendAnswer(answer) } else { send() }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: isOnItsSide ? 30 : 34))
                            .symbolRenderingMode(.hierarchical)
                    }
                    .accessibilityLabel("Send")
                    .disabled(isSendingPictures)
                }
            }
        }
        .padding(.horizontal, isOnItsSide ? 6 : 10)
        .padding(.top, 4)
        .padding(.bottom, isOnItsSide ? 4 : 8)
        .background(Palette.panel)
        .onAppear {
            text = link.composeDraft(for: controller.session)
            pictures = link.pictures(for: controller.session)
            if let state { takeUp(state) }
        }
        .onDisappear { dictation.stop() }
        .onChange(of: dictation.phase) { _, now in model.reader.isHeld = now != .idle }
        .onChange(of: scenePhase) { _, now in if now == .background { dictation.stop() } }
        .onChange(of: side) { _, _ in dictation.stop() }
        .onChange(of: text) { _, written in
            stopDictation(ifTyped: written, on: .prompt)
            link.setComposeDraft(written, for: controller.session)
        }
        .onChange(of: pictures) { _, now in link.setPictures(now, for: controller.session) }
        .onChange(of: answer) { _, written in
            stopDictation(ifTyped: written, on: .answer)
            if let state, state.isWaiting { link.setAnswerDraft(written, for: controller.session, to: state) }
        }
        .onChange(of: side == .answer, initial: true) { _, now in isAnswering = now }
        .onChange(of: ticked) { _, now in
            if let state, state.isWaiting { link.setTicked(now, for: controller.session, of: state) }
        }
        // Refused, and said: it can be answered again.
        .onChange(of: model.message) { _, said in if said != nil { answered = nil } }
        .onChange(of: link.status) { _, now in
            // The Mac back: what was said of a Send it was away for goes.
            if now == .connected { held = nil }
        }
        .onChange(of: state) { _, now in
            // Another question, or none: what was said of the last Send
            // goes, and so does the answer to what is no longer asked. The
            // prompt is as it was.
            held = nil
            if answered != now { answered = nil }
            if let now, now.isWaiting {
                takeUp(now)
            } else {
                answer = ""
                ticked = []
                picked = .prompt
            }
        }
    }

    private var hasChoices: Bool {
        if case .waitingForAnswer(let question)? = state { return !question.choices.isEmpty }
        return false
    }

    /// What was begun of an answer to this. A question with choices is shown
    /// at once, unless a prompt is being written (#232).
    private func takeUp(_ state: AgentState) {
        guard state.isWaiting else { return }
        answer = link.answerDraft(for: controller.session, to: state)
        ticked = link.ticked(for: controller.session, of: state)
        if case .waitingForAnswer(let question) = state, !question.choices.isEmpty, text.isEmpty, !focused { picked = .answer }
    }

    @ViewBuilder private func answerPlace(state: AgentState, question: AgentQuestion) -> some View {
        if case .waitingForAnswer = state, !question.choices.isEmpty {
            QuestionPlace(
                question: question, ticked: $ticked, isSent: answered == state, isTyping: focused, isOnItsSide: isOnItsSide, pick: { sendAnswer($0) },
                goBack: { show(.prompt) })
            if let held { Text(held).font(.footnote).foregroundStyle(.orange).accessibilityIdentifier("compose-held") }
        } else {
            plainAnswerPlace(state: state, question: question)
        }
    }

    /// What the agent asks, its choices, and the way back to the prompt.
    private func plainAnswerPlace(state: AgentState, question: AgentQuestion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(ComposeWords.asks(state))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                Spacer(minLength: 0)
                Button {
                    show(.prompt)
                } label: {
                    Label(ComposeWords.promptButton, systemImage: "arrow.uturn.backward")
                        .font(.footnote)
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("compose-prompt-button")
            }
            if !question.text.isEmpty {
                Text(question.text)
                    .font(.footnote)
                    .lineLimit(isOnItsSide ? 1 : 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("compose-question")
            }
            if !question.choices.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(question.choices.enumerated()), id: \.offset) { index, choice in
                            Button(choice) { sendAnswer(choice) }
                                .font(.footnote)
                                .lineLimit(1)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityIdentifier("compose-choice-\(index)")
                        }
                    }
                }
            } else if case .waitingForPermission = state {
                Text(ComposeWords.choicesInTerminal).font(.caption).foregroundStyle(.secondary)
            }
            if let held {
                Text(held).font(.footnote).foregroundStyle(.orange).accessibilityIdentifier("compose-held")
            }
        }
    }

    /// A prompt picked from the lists, after what is written on the side
    /// shown. Sent by Send only.
    private func put(_ prompt: String) {
        if side == .answer { answer = Prompts.field(answer, adding: prompt) } else { text = Prompts.field(text, adding: prompt) }
    }

    /// An agent looks at a picture, a shell does not.
    private var takesPictures: Bool { side == .prompt && agent != nil }
    private var agent: String? { link.session(controller.session).flatMap { $0.agent ?? $0.typedAgent } }

    /// Pictures picked, taken or pasted: they wait over the field.
    private func put(_ found: [Data]) {
        held = nil
        Task {
            for data in found {
                guard let picture = await PictureToSend.make(from: data) else {
                    held = PictureWords.unreadable
                    continue
                }
                guard pictures.count < SentPicture.mostAtOnce else {
                    held = PictureWords.tooMany(SentPicture.mostAtOnce)
                    break
                }
                pictures.append(picture)
            }
        }
    }

    private var dictationWords: String? {
        switch dictation.phase {
        case .idle: return dictation.problem
        case .gettingReady(let language): return language.isEmpty ? nil : DictationWords.gettingReady(language)
        case .listening, .finishing: return DictationWords.listening
        }
    }

    /// What is said is written in the field on show, after what is there;
    /// it is sent by Send only, once it was read.
    private func toggleDictation() {
        guard dictation.phase == .idle else { return dictation.phase == .listening ? dictation.finish() : dictation.stop() }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let into = side
        dictated = nil
        model.reader.stop()
        dictation.start(after: into == .answer ? answer : text) { written in
            dictated = written
            if into == .answer { answer = written } else { text = written }
        }
    }

    /// Typed or cleared by hand meanwhile: the next words heard would put
    /// back what was there before.
    private func stopDictation(ifTyped written: String, on edited: ComposeSend.Side) {
        if dictation.phase != .idle, edited == side, written != dictated { dictation.stop() }
    }

    /// The prompt or the answer shown, the other kept as it is; the
    /// keyboard stays up if it was.
    private func show(_ shown: ComposeSend.Side) {
        let typing = focused
        held = nil
        picked = shown
        if typing { DispatchQueue.main.async { focused = true } }
    }

    /// An answer, typed or one of the choices, sent with the state it
    /// answers: the host types it only while the agent still asks that,
    /// and says so when it no longer does.
    private func sendAnswer(_ written: String, picked choices: [String]? = nil) {
        let reply = written.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty || choices?.isEmpty == false, answered == nil || answered != state else { return }
        switch ComposeSend.send(state: state, side: .answer, answered: answered) {
        case .answer(let to):
            link.answer(session: controller.session, to: to, text: reply, picked: choices)
            answered = to
            answer = ""
            link.setAnswerDraft("", for: controller.session, to: to)
            held = nil
            // The next of the questions asked together comes here.
            if let question = ComposeSend.question(of: to), question.number != question.of { break }
            picked = .prompt
        case .held(let why):
            held = why
        case .prompt:
            break
        }
    }

    private func send() {
        switch ComposeSend.send(state: state, side: .prompt, answered: answered) {
        case .prompt: break
        case .held(let why):
            // The agent asks something: the prompt is kept, and why it was
            // not sent is said.
            held = why
            return
        case .answer: return
        }
        // Never into a connection that is not there: the message is kept,
        // and why it was not sent is said (#280).
        guard link.status == .connected else {
            held = ComposeWords.notConnected(link.name)
            return
        }
        guard pictures.isEmpty else { return sendWithPictures() }
        let message = text
        text = ""
        guard !message.isEmpty else {
            controller.type([0x0d])
            return
        }
        // An agent's alone: what a shell is sent may be a password it asked for.
        if agent != nil { model.prompts.sent(message) }
        // A long or multi-line message goes as a paste to a program that
        // takes one (`SentText`). An answer to a question goes the
        // answer's way, as the host types it.
        controller.type(Array(SentText.text(message, bracketedPaste: controller.bracketedPasteMode).utf8))
        submit()
    }

    /// Sent separately: agents treat a burst that ends in Return as a
    /// paste and would not submit it.
    private func submit(after seconds: TimeInterval = 0.08) {
        let controller = controller
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { controller.type([0x0d]) }
    }

    /// The computer has the pictures first, each in a file there; then the
    /// agent is given their paths and the message. All of it stays in the
    /// field until then, and when it cannot be sent.
    private func sendWithPictures() {
        held = nil
        isSendingPictures = true
        let going = pictures, session = controller.session, link = link
        Task {
            defer { isSendingPictures = false }
            do {
                var paths: [String] = []
                for picture in going { paths.append(try await link.files.send(picture.data, to: session)) }
                // Left meanwhile: kept for when it is opened again.
                guard link.controller === controller else { return }
                // It began to ask meanwhile.
                if case .held(let why) = ComposeSend.send(state: state, side: .prompt, answered: answered) { return held = why }
                let message = text
                for path in paths { controller.type(Array(SentPicture.typed(path, bracketedPaste: controller.bracketedPasteMode).utf8)) }
                if !message.isEmpty {
                    model.prompts.sent(message)
                    controller.type(Array(SentText.text(message, bracketedPaste: controller.bracketedPasteMode).utf8))
                }
                text = ""
                pictures = []
                submit(after: SentPicture.pause)
            } catch {
                held = PictureWords.notSent(error.localizedDescription)
            }
        }
    }
}

/// Room around the terminal. A new session's size is worked out with it
/// taken off (`MacLink.startingSize`), so it starts at the size it is shown at.
enum TerminalInsets {
    static func horizontal(onItsSide: Bool) -> CGFloat { onItsSide ? 8 : 10 }
    static let vertical: CGFloat = 6
}

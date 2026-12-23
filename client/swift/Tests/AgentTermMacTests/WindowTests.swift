import AppKit
import Foundation
import Testing

@testable import AgentTermKit
@testable import AgentTermMac

@Suite struct SettingsTests {
    @Test func areKeptAndNeverOutOfBounds() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("window.json")
        var settings = Settings.load(from: file)
        #expect(settings == Settings())
        settings.fontSize = 20
        settings.places["git/changes"] = .bottom
        for number in 0..<10 { settings.opened(folder: "/\(number)", on: "here") }
        settings.opened(folder: "/5/", on: "here")
        #expect(settings.recent["here"]?.prefix(2) == ["/5/", "/9"])
        #expect(settings.recent["here"]?.count == 8)
        try settings.save(to: file)
        #expect(Settings.load(from: file) == settings)
        try Data(#"{"fontSize": 900, "listWidth": 1, "cursor": "a cat"}"#.utf8).write(to: file)
        let odd = Settings.load(from: file)
        #expect((odd.fontSize, odd.listWidth, odd.cursor) == (40, 180, .block))
        try Data("{".utf8).write(to: file)
        #expect(Settings.load(from: file) == Settings())
    }

    @Test func foldersAreWrittenTheSame() {
        #expect(Folders.written("/a/b/ ") == "/a/b")
        #expect(Folders.written("/") == "/")
        #expect(Folders.written("C:\\") == "C:/")
        #expect(Folders.name("/a/b/") == "b")
        #expect(Folders.name("/") == "/")
    }

    @Test @MainActor func aDroppedPathIsOneWord() {
        #expect(TerminalView.quoted("/a/b-1.txt") == "/a/b-1.txt")
        #expect(TerminalView.quoted("/a b/it's") == #"'/a b/it'\''s'"#)
        #expect(TerminalView.quoted("/a/$(rm)") == "'/a/$(rm)'")
    }
}

@Suite struct LineTests {
    @Test func whatAKeyboardChangesIsRubbedOut() {
        var line = Line()
        #expect(line.change(to: "vie") == (0, "vie"))
        // Telex, after another "e" and a "j".
        #expect(line.change(to: "viê") == (1, "ê"))
        #expect(line.change(to: "việt") == (1, "ệt"))
        #expect(line.change(to: "việt") == (0, ""))
        #expect(line.change(to: "") == (4, ""))
        // A letter with its accent apart is two to a shell.
        #expect(line.change(to: "e\u{302}") == (0, "e\u{302}"))
        #expect(line.change(to: "e") == (1, ""))
    }
}

@Suite struct StateTests {
    @Test func whatPluginsShowIsRead() throws {
        let json = """
            {"computers": [], "current": null, "status": "connected", "message": null, "launchers": [], "views": [],
             "sessions": [{"id": 3, "title": "zsh", "cwd": "/", "size": {"cols": 80, "rows": 24}, "createdAt": 1.5,
                           "look": {"icon": "agent", "color": "orange", "isBusy": true, "isCareful": true}}],
             "contents": {"git/changes": [
                {"heading": {"text": "Staged"}}, {"text": {"text": "None", "color": "dim"}},
                {"row": {"title": "a.rs", "depth": 1, "isChosen": false, "badge": "M"}},
                {"buttons": {"buttons": [{"title": "Commit", "action": "commit", "isMain": true}]}},
                {"input": {"id": "message", "value": "", "revision": 2, "hint": "Message", "lines": 3}},
                {"switch": {"action": "all", "title": "All", "detail": "", "isOn": true}},
                {"code": {"lines": [{"text": "+a", "kind": "added", "number": 4}, {"text": "b"}]}}]},
             "revealed": [2, "git/diff"], "notices": [], "plugins": [], "market": null, "offered": null, "open": 3,
             "opening": null, "isOurs": true, "usedBy": null, "devices": [], "unreachable": null, "paired": null,
             "adding": null, "settings": null, "listing": null}
            """
        let state = try JSONDecoder().decode(CoreState.self, from: Data(json.utf8))
        #expect(state.contents["git/changes"]?.count == 7)
        #expect(state.revealed?.view == "git/diff")
        #expect(state.session(3)?.look?.isCareful == true)
    }
}

/// With the real core, and a real host of its own: scripts/test-mac.sh puts it beside the tests,
/// with a folder and a port that nothing else has.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["AGENTTERM_STATE_DIR"] != nil))
@MainActor struct WindowTests {
    static let model: WindowModel = {
        _ = NSApplication.shared
        let folder = Core.folder!
        let model = WindowModel(folder: folder)
        let terminal = TerminalView(model: model)
        model.terminal = terminal
        // As the app's own, and never in front of the user.
        let window = AppDelegate.makeWindow(model, terminal)
        window.layoutIfNeeded()
        windows.append(window)
        views.append(terminal)
        #expect(model.start(folder: folder))
        return model
    }()
    /// As a shell in it says it, which is not how macOS names its folder of temporary things.
    static let home: String = {
        let path = realpath(ProcessInfo.processInfo.environment["TRIAL_HOME"]!, nil)!
        defer { free(path) }
        return String(cString: path)
    }()
    static var views: [TerminalView] = []
    static var windows: [NSWindow] = []

    private var model: WindowModel { Self.model }
    private var terminal: TerminalView { Self.views[0] }

    private func wait(_ what: Comment, until isSo: () -> Bool) async throws {
        for _ in 0..<1000 {
            if isSo() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("it did not happen: \(what). On screen: \(terminal.text)")
        throw CancellationError()
    }

    private func press(_ text: String, code: UInt16 = 0, _ held: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: held, timestamp: 0, windowNumber: 0, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
        terminal.keyDown(with: event!)
    }

    /// Of the window, when SHOTS says where to.
    private func picture(_ name: String) throws {
        guard let shots = ProcessInfo.processInfo.environment["SHOTS"], let content = model.window?.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let picture = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: picture)
        let png = picture.representation(using: .png, properties: [:])
        try png?.write(to: URL(fileURLWithPath: shots).appendingPathComponent("\(name).png"))
    }

    private func mouse(_ kind: NSEvent.EventType, _ point: CGPoint, _ held: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        let event = NSEvent.mouseEvent(
            with: kind, location: terminal.convert(point, to: nil), modifierFlags: held,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: model.window!.windowNumber, context: nil,
            eventNumber: 0, clickCount: clicks, pressure: 1)!
        switch kind {
        case .leftMouseDown: terminal.mouseDown(with: event)
        case .leftMouseDragged: terminal.mouseDragged(with: event)
        default: terminal.mouseUp(with: event)
        }
    }

    private func type(_ line: String) {
        terminal.insertText(line, replacementRange: NSRange(location: NSNotFound, length: 0))
        press("\r", code: 36)
    }

    @Test func aFolderOpensATerminalThatIsTypedIn() async throws {
        let (model, terminal) = (model, terminal)
        try await wait("the host answers") { model.state.isHere }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("a folder \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(!model.isTerminalSeen)
        model.open(folder: folder.path)
        try await wait("a session is on screen") { model.state.open != nil }
        type("echo $((40+2))-$(basename \"$PWD\")")
        try await wait("it answers, in the folder") { terminal.text.contains("42-a folder") }

        // Vietnamese, as an input method composes it, and then Return.
        type("clear")
        terminal.setMarkedText("việ", selectedRange: NSRange(), replacementRange: NSRange())
        #expect(terminal.hasMarkedText())
        terminal.insertText("echo tiếng việt", replacementRange: NSRange())
        #expect(!terminal.hasMarkedText())
        press("\r", code: 36)
        try await wait("it is typed whole") { terminal.text.contains("\ntiếng việt\n") }

        // Control is the program's.
        type("sleep 100")
        try await Task.sleep(for: .milliseconds(300))
        press("c", code: 8, .control)
        type("echo aft\"\"er")
        try await wait("Ctrl+C stopped it") { terminal.text.contains("\nafter") }

        // Its size is the window's.
        #expect(model.gridSize.map { $0.cols > 80 && $0.rows > 20 } == true)
        try picture("terminal")
    }

    @Test func tabsAreOpenedAndClosed() async throws {
        let model = model
        try await wait("the host answers") { model.state.isHere }
        for session in model.state.sessions { model.askEnd(session.id) }
        try await wait("those of other tests are gone") { model.state.sessions.isEmpty }
        model.open(folder: Self.home)
        try await wait("one is on screen") { model.state.open != nil }
        let first = model.state.open
        model.start(nil)
        try await wait("a second one is on screen") { model.state.sessions.count == 2 && model.state.open != first }
        model.openTab(by: 1)
        try await wait("the first is back") { model.state.open == first }
        model.closeTab()
        try await wait("the other takes its place") { model.state.sessions.count == 1 && model.state.open != nil }
        #expect(model.state.open != first)
        model.closeTab()
        try await wait("none is left") { model.state.sessions.isEmpty && model.state.open == nil }
        #expect(!model.isTerminalSeen)
    }

    @Test func theToolBarIsUnderNothing() throws {
        let window = try #require(model.window)
        let frame = try #require(window.contentView?.superview)
        // AppKit's title bar is over it, and has to leave the pointer to what is there.
        for x in stride(from: 100.0, to: window.frame.width, by: 20) {
            let hit = try #require(frame.hitTest(NSPoint(x: x, y: frame.bounds.height - ToolBar.height / 2)))
            #expect(hit.isDescendant(of: window.contentView!), "at \(x) is \(hit)")
        }
    }

    @Test func whatIsDraggedOverIsCopied() async throws {
        let (model, terminal) = (model, terminal)
        try await wait("the host answers") { model.state.isHere }
        model.open(folder: Self.home)
        try await wait("a session is on screen") { model.state.open != nil }
        type("clear; echo alpha beta; seq 200 | tail -3")
        try await wait("it is written") { terminal.text.hasPrefix("alpha beta") }
        let cell = terminal.cell
        let row = { (y: Double, x: Double) in CGPoint(x: 10 + cell.width * x, y: 8 + cell.height * (y + 0.5)) }
        mouse(.leftMouseDown, row(0, 0.1))
        mouse(.leftMouseDragged, row(0, 4.9))
        mouse(.leftMouseUp, row(0, 4.9))
        #expect(model.core?.selectedText == "alpha")
        // Two clicks take a word.
        for clicks in 1...2 {
            mouse(.leftMouseDown, row(0, 7.5), clicks: clicks)
            mouse(.leftMouseUp, row(0, 7.5), clicks: clicks)
        }
        #expect(model.core?.selectedText == "beta")
    }

    @Test func aPluginFromAFileShowsItsViews() async throws {
        let model = model
        let market = try #require(ProcessInfo.processInfo.environment["MARKET"])
        let files = try FileManager.default.contentsOfDirectory(atPath: market)
        let file = try #require(files.first { $0.hasPrefix("files-") })
        try await wait("the host answers") { model.state.isHere }
        if model.state.open == nil {
            model.open(folder: Self.home)
            try await wait("a session is on screen") { model.state.open != nil }
        }
        model.act("lookAtPluginFile", "\(market)/\(file)")
        try await wait("it is asked about") { model.popup == .offer }
        #expect(model.state.offered?.may.isEmpty == false)
        #expect(model.state.views.isEmpty)
        model.takeOffer()
        try await wait("it has a view") { !model.state.views.isEmpty }
        let view = try #require(model.state.views.first { $0.area == .left })
        model.closePopup()
        model.show(view.id)
        try await wait("the view has something in it") { model.state.contents[view.id]?.isEmpty == false }
        #expect(model.settings.view(in: .left, of: model.state) == view)
        try picture("plugin")
        // Elsewhere, and in the terminal's place.
        model.move(view.id, to: .center)
        #expect(model.center == view.id && !model.isTerminalSeen)
        model.closeTab()
        #expect(model.center == nil && model.isTerminalSeen)
    }

    @Test func anAgentIsAnsweredFromAnotherTab() async throws {
        let model = model
        try await wait("the host answers") { model.state.isHere }
        model.open(folder: Self.home)
        try await wait("a session is on screen") { model.state.open != nil }
        let shell = try #require(model.state.open)
        // Found by the computer's shell, which takes its time on a busy one.
        try await wait("Claude Code can be started") { model.state.launchers.contains { $0.id == "claude/claude" } }
        let claude = try #require(model.state.launchers.first { $0.id == "claude/claude" })
        model.start(claude)
        try await wait("it has its own tab") { model.state.open != nil && model.state.open != shell }
        let agent = try #require(model.state.open)
        model.open(shell)
        try await wait("it asks") { model.cards.contains { $0.session == agent && $0.isQuestion } }
        #expect(model.state.session(agent)?.look != nil)
        try await wait("the shell is back") { model.state.open == shell }
        try picture("question")
        let question = try #require(model.cards.first)
        #expect(question.text.contains("rm -r build"))
        model.answer(question, try #require(question.buttons.first).action)
        try await wait("the question is gone, and news of it is on its tab") {
            model.cards.isEmpty && model.state.notice(of: agent)?.isQuestion == false
        }
        model.open(agent)
        try await wait("it heard the answer") { terminal.text.contains("heard: allow") }
        try picture("agent")
        model.core?.end(agent)
        try await wait("it is gone") { model.state.session(agent) == nil }
    }

    @Test func aFolderThatIsGoneIsSaid() async throws {
        let model = model
        try await wait("the host answers") { model.state.isHere }
        model.open(folder: "/no such folder")
        try await wait("it is said") { model.state.message == Words.noFolder("/no such folder") }
        #expect(!model.recent.contains("/no such folder"))
        model.act("dismiss")
    }

    @Test func pluginsAreListedAndSwitched() async throws {
        let model = model
        try await wait("they are listed") { model.state.plugins.contains { $0.id == "claude" } }
        struct Switch: Encodable {
            let id = "claude"
            let isOn: Bool
        }
        let isOn = { model.state.plugins.first { $0.id == "claude" }?.isOn }
        #expect(isOn() == true)
        model.core?.act("switchPlugin", json: Switch(isOn: false))
        try await wait("it is off") { isOn() == false }
        model.core?.act("switchPlugin", json: Switch(isOn: true))
        try await wait("it is on again") { isOn() == true }
    }
}

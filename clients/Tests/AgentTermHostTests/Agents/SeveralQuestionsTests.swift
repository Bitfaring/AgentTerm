import AgentTermClient
import AgentTermProtocol
import XCTest

@testable import AgentTermHost

/// The questions an agent asks in one call (#382): all of them are told, one
/// after another, and answered with the keys the agent's form takes.
///
/// What the agents tell their hooks and show was recorded on 2027-01-02 with
/// Claude Code 2.1.358, Antigravity CLI 1.6.7 and Copilot CLI 1.0.129.
final class SeveralQuestionsTests: XCTestCase {
    private func questions(_ agent: String, _ event: String, _ json: String) throws -> [AgentQuestion] {
        let input = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        return AgentHooks.questions(agent: agent, event: event, input: input)
    }

    private let color = AgentQuestion(text: "Which color?", choices: ["Red", "Green", "Blue"], number: 1, of: 3)
    private let toppings = AgentQuestion(text: "Which toppings?", choices: ["Ham", "Corn", "Olive"], number: 2, of: 3, several: true)
    private let size = AgentQuestion(text: "Which size?", choices: ["Small", "Large"], number: 3, of: 3)

    // MARK: - What the hooks tell

    /// QUESTION-1: every question of a call, with its place and whether it
    /// takes several choices, from what each agent really says.
    func testEveryQuestionOfACallIsTold() throws {
        let claude =
            #"{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which color?","header":"Color","options":[{"label":"Red"},{"label":"Green"},{"label":"Blue"}],"multiSelect":false},{"question":"Which toppings?","header":"Toppings","options":[{"label":"Ham"},{"label":"Corn"},{"label":"Olive"}],"multiSelect":true},{"question":"Which size?","header":"Size","options":[{"label":"Small"},{"label":"Large"}],"multiSelect":false}]}}"#
        XCTAssertEqual(try questions("claude", "PreToolUse", claude), [color, toppings, size])
        let antigravity =
            #"{"toolCall":{"args":{"questions":[{"is_multi_select":false,"options":["Red","Green","Blue"],"question":"Which color?"},{"is_multi_select":true,"options":["Ham","Corn","Olive"],"question":"Which toppings?"},{"is_multi_select":false,"options":["Small","Large"],"question":"Which size?"}]},"name":"ask_question"}}"#
        XCTAssertEqual(try questions("agy", "PreToolUse", antigravity), [color, toppings, size])
        // What is said of the choices, where something is.
        let detailed =
            #"{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Why?","options":[{"label":"A","description":"First"},{"label":"B"}]}]}}"#
        XCTAssertEqual(try questions("claude", "PreToolUse", detailed), [AgentQuestion(text: "Why?", choices: ["A", "B"], details: ["First", ""])])
        // One asked alone is as it was, for apps that know no numbers.
        let alone = #"{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Why?","options":[{"label":"A"}],"multiSelect":false}]}}"#
        XCTAssertEqual(try questions("claude", "PreToolUse", alone), [AgentQuestion(text: "Why?", choices: ["A"])])
        XCTAssertEqual(try questions("claude", "PostToolUse", alone), [])
    }

    /// QUESTION-2: Copilot CLI asks with a form, in the order its fields were
    /// written, which reading them as JSON does not keep.
    func testCopilotsFormIsToldInItsOrder() throws {
        let form =
            #"{"toolArgs":{"message":"Please answer:","requestedSchema":{"properties":{"color":{"type":"string","title":"Which color?","enum":["Red","Green","Blue"]},"toppings":{"type":"array","title":"Which toppings?","items":{"type":"string","enum":["Ham","Corn","Olive"]}},"size":{"type":"string","title":"Which size?","enum":["Small","Large"]}}}},"toolName":"ask_user"}"#
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("questions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        AgentHooks.save(Data(form.utf8), agent: "copilot", event: "preToolUse", to: file.path)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(record["order"] as? [String], ["color", "toppings", "size"])
        var input = try XCTUnwrap(record["input"] as? [String: Any])
        input["order"] = record["order"]
        XCTAssertEqual(AgentHooks.questions(agent: "copilot", event: "preToolUse", input: input), [color, toppings, size])

        let mixed =
            #"{"toolArgs":{"message":"m","requestedSchema":{"properties":{"is_hot":{"type":"boolean","title":"Is it hot?"},"note":{"type":"string","title":"Any note?"}}}},"toolName":"ask_user"}"#
        XCTAssertEqual(
            try questions("copilot", "preToolUse", mixed),
            [AgentQuestion(text: "Is it hot?", choices: ["Yes", "No"], number: 1, of: 2), AgentQuestion(text: "Any note?", number: 2, of: 2)])
        let single = #"{"toolArgs":{"message":"Which one?","requestedSchema":{"properties":{"one":{"enum":["A","B"]}}}},"toolName":"ask_user"}"#
        XCTAssertEqual(try questions("copilot", "preToolUse", single), [AgentQuestion(text: "Which one?", choices: ["A", "B"])])
    }

    func testTheKeysOfAnObjectInTheOrderTheyWereWritten() {
        let json = Data(#"{ "a" : [1, {"x": "}"}], "b\"":{"z":1 , "y" : "\\", "m":[ ] }, "c": null }"#.utf8)
        XCTAssertEqual(JSONKeys.order(ofObjectAt: [], in: json), ["a", "b\"", "c"])
        XCTAssertEqual(JSONKeys.order(ofObjectAt: ["b\""], in: json), ["z", "y", "m"])
        XCTAssertEqual(JSONKeys.order(ofObjectAt: ["a"], in: json), [])
        XCTAssertEqual(JSONKeys.order(ofObjectAt: ["none"], in: json), [])
        for end in 0..<json.count { _ = JSONKeys.order(ofObjectAt: ["b\""], in: json.prefix(end)) }
    }

    // MARK: - What the terminal shows

    private let claudeColor = """
        ❯ Call the AskUserQuestion tool: (1) 'Which color?' (2) 'Which toppings?'
        ────────────────────────────────────────────────────────────
          Ask  Color   Toppings   Size   Submit

          Which color?

          ❯ 1. Red
               Red
            2. Green
               Green
            3. Blue
               Blue
            4. Type something else

          ↑/↓ to navigate · ←/→ to switch · enter to select · esc to cancel
        """
    private let claudeToppings = """
        ────────────────────────────────────────────────────────────
          Ask  Color ✔   Toppings   Size   Submit

          Which toppings?

            1. [✔] Ham
                   Ham topping
            2. [ ] Corn
                   Corn topping
          ❯ 3. [ ] Olive
                   Olive topping
            4. [ ] Type something else
               Next

          ↑/↓ to navigate · space to toggle · esc to cancel
        """
    private let claudeSubmit = """
        ────────────────────────────────────────────────────────────
          Ask  Color ✔   Toppings ✔   Size ✔   Submit

          Color:     Purple
          Size:      Small

          ❯ 1. Submit answers
            2. Cancel

          ↑/↓ to navigate · ←/→ to switch · enter to select · esc to cancel
        """
    private let antigravityToppings = """
        ? Which color?
        ? Which toppings?
        ? Which size?
        Question
        Question 2/3: Which toppings?
        > 1. [x] Ham
          2. [ ] Corn
          3. [ ] Olive
          4. Write-in...
          ↑/↓ navigate · ← back · → next · space toggle · enter submit · esc skip
        """
    private let copilotSize = """
         Copilot needs information.
         Please answer these questions:
          Which color?   Which toppings?  [Which size?]
         Which size?:
         Choose one
           Small
         ❯ Large
           Other (type your answer)
         ↑/↓ select · enter accept · shift+tab prev · ctrl+d decline · esc cancel
        """

    /// QUESTION-3: which question is shown, which row is marked and what is
    /// ticked, as each agent draws it, in a narrow terminal too.
    func testTheFormIsReadOffTheTerminal() {
        func read(_ question: AgentQuestion, _ agent: String, _ screen: String) -> QuestionForm? { QuestionForm.read(question, agent: agent, on: screen) }
        XCTAssertEqual(read(color, "claude", claudeColor), QuestionForm(marked: 0, choices: 3))
        XCTAssertEqual(read(toppings, "claude", claudeToppings), QuestionForm(ticked: [0], marked: 2, choices: 3))
        XCTAssertEqual(read(toppings, "agy", antigravityToppings), QuestionForm(ticked: [0], marked: 0, choices: 3))
        XCTAssertEqual(read(size, "copilot", copilotSize), QuestionForm(marked: 1, choices: 2), "it marks what its agent proposes")
        for (question, agent, screen) in [
            (toppings, "claude", claudeColor), (color, "claude", claudeToppings), (size, "claude", claudeSubmit), (color, "agy", antigravityToppings),
            (color, "copilot", copilotSize), (color, "codex", claudeColor), (color, "claude", ""),
        ] { XCTAssertNil(read(question, agent, screen), "\(question.text) in \(agent)") }

        let long = AgentQuestion(
            text: "Which of these colors do you want me to use for the buttons of the settings screen?", choices: ["Red as in the old design of 2019", "Green"],
            number: 1, of: 3)
        let narrow = """
            ────────────────────────────────────────────
              Ask  Color   Toppings   Size   Submit

              │ Which of these colors do you want me
              │ to use for the buttons of the settings
              │ screen?

              ❯ 1. Red as in the old design of
                   2019
                   Use the red color from the previous
                   design
                2. Green
                   Use green for the settings buttons
                3. Type something else

              enter to select · esc to cancel
            """
        XCTAssertEqual(read(long, "claude", narrow), QuestionForm(marked: 0, choices: 2))
    }

    func testWhichOfTheQuestionsIsShown() {
        var asked = AskedQuestions(questions: [color, toppings, size])
        XCTAssertEqual(asked.shown(agent: "claude", on: claudeColor), .question(0))
        XCTAssertEqual(asked.shown(agent: "claude", on: claudeToppings), .question(1))
        XCTAssertEqual(asked.shown(agent: "claude", on: claudeSubmit), .submit)
        XCTAssertEqual(asked.shown(agent: "claude", on: "❯ "), .nothing)
        XCTAssertEqual(asked.shown(agent: "copilot", on: copilotSize), .question(2))
        // All answered, in the terminal or from a device; or one passed over.
        XCTAssertTrue(asked.isComplete(on: claudeSubmit))
        let passedOver = claudeSubmit.replacingOccurrences(of: "Toppings ✔", with: "Toppings")
        XCTAssertFalse(asked.isComplete(on: passedOver))
        asked.answered = [0, 1, 2]
        XCTAssertTrue(asked.isComplete(on: passedOver))
        // Two with the same words: the one it is at stays.
        asked = AskedQuestions(questions: [color, color], index: 1)
        XCTAssertEqual(asked.shown(agent: "claude", on: claudeColor), .question(1))
        let note = AgentQuestion(text: "Any note?", number: 2, of: 2)
        XCTAssertTrue(QuestionForm.shows(note, agent: "copilot", on: " Copilot needs information.\n  Is it hot?  [Any note?]\n Any note?\n ❯\n enter accept"))
        XCTAssertFalse(QuestionForm.shows(note, agent: "copilot", on: " Copilot needs information.\n [Is it hot?]  Any note?\n Is it hot?:\n ❯ Yes"))
    }

    /// QUESTION-4: the keys start from the row that is marked and from what
    /// is ticked; nothing is typed when the question is not shown.
    func testAnAnswerIsTypedFromWhatTheFormShows() {
        let up = AgentAnswer.up
        let down = AgentAnswer.down
        func steps(_ question: AgentQuestion, _ agent: String, _ screen: String, _ text: String, _ picked: [String] = []) -> [String]? {
            AgentAnswer.steps(agent: agent, state: .waitingForAnswer(question), text: text, picked: picked, screen: screen)
        }
        XCTAssertEqual(steps(color, "claude", claudeColor, "Blue"), [down + down, "\r"])
        XCTAssertEqual(steps(color, "claude", claudeColor, "Purple"), [down + down + down, "Purple", "\r"])
        XCTAssertEqual(steps(size, "copilot", copilotSize, "Small"), [up, "\r"])
        XCTAssertEqual(steps(size, "copilot", copilotSize, "Large"), ["\r"])
        // Several: what is ticked and not wanted is unticked; then "Next".
        XCTAssertEqual(steps(toppings, "claude", claudeToppings, "", ["Corn", "Olive"]), [up + up, "\r", down, "\r", down, "\r", down + down, "\r"])
        XCTAssertEqual(steps(toppings, "claude", claudeToppings, "Basil", ["Ham"]), [down, "Basil", down, "\r"])
        XCTAssertEqual(steps(toppings, "claude", claudeToppings, "ham"), [down + down, "\r"], "one choice, as an earlier app or a reply sends it")
        XCTAssertEqual(steps(toppings, "agy", antigravityToppings, "", ["Ham", "Olive"]), [down + down, " ", "\r"])
        XCTAssertEqual(steps(toppings, "agy", antigravityToppings, "Basil", ["Ham"]), [down + down + down, "\r", "Basil", "\r"])
        XCTAssertNil(steps(color, "claude", claudeColor, " "), "Return alone takes the marked one")
        XCTAssertNil(steps(toppings, "claude", claudeToppings, "", []))
        // Words of the user's own written there before: still that question.
        let written = claudeColor.replacingOccurrences(of: "Type something else", with: "Teal")
        XCTAssertEqual(QuestionForm.read(color, agent: "claude", on: written), QuestionForm(marked: 0, choices: 3, hasOwnWords: true))
        XCTAssertEqual(steps(color, "claude", written, "Green"), [down, "\r"])
        XCTAssertNil(steps(color, "claude", written, "Purple"))
        for agent in ["claude", "agy", "copilot"] {
            XCTAssertNil(steps(toppings, agent, claudeColor, "Ham"), "\(agent): another question is shown")
            XCTAssertNil(steps(AgentQuestion(text: "Any note?", number: 2, of: 2), agent, claudeColor, "x"), agent)
        }
    }

    // MARK: - In a session

    private final class Client {
        let connection: AgentTermConnection
        private(set) var sessions: [SessionInfo] = []
        private(set) var errors: [String] = []
        private(set) var states: [AgentState?] = []
        private(set) var seen: [AgentState] = []

        init(port: UInt16, name: String) {
            connection = AgentTermConnection(host: "127.0.0.1", port: port, credential: .token(ReviewCore.token), clientName: name)
            connection.onMessage = { [weak self] message in
                switch message {
                case .sessions(let list):
                    self?.sessions = list
                    if let state = list.first?.state, self?.states.last != state { self?.states.append(state) }
                case .error(let text, _): self?.errors.append(text)
                case .noticeSeen(_, let state): self?.seen.append(state)
                default: break
                }
            }
            connection.connect()
        }

        var question: AgentQuestion? { ComposeSend.question(of: sessions.first?.state) }
    }

    private var tool: URL { Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("agenttermd") }

    /// A host, and a session of a stand-in for Claude Code that asks three
    /// questions (`scripts/test/demo-form.py`), with what it was answered.
    private func asking(cols: Int = 80) throws -> (phone: Client, session: SessionID, answers: () -> [[String]]?) {
        let folder = try ReviewCore.Folder("questions")
        addTeardownBlock { folder.remove() }
        let server = HostServer(configuration: folder.configuration())
        let port = try server.start()
        addTeardownBlock { server.stop() }
        let script = folder.root.appendingPathComponent("claude")
        let written = folder.root.appendingPathComponent("answers.json")
        try """
        #!/bin/sh
        export AGENTTERM_DEMO_TOOL=\(shellQuote(tool.path)) AGENTTERM_DEMO_FORM_ANSWERS=\(shellQuote(written.path))
        exec /usr/bin/python3 \(shellQuote(Repository.file("scripts/test/demo-form.py").path))
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let phone = Client(port: port, name: "phone")
        phone.connection.send(.create(CreateRequest(command: script.path, cwd: folder.root.path, title: "agent", size: TermSize(cols: cols, rows: 30))))
        XCTAssertTrue(ReviewCore.spin { phone.question?.text == "Which color?" }, "it never asked: \(phone.states)")
        let id = try XCTUnwrap(phone.sessions.first?.id)
        return (phone, id, { (try? Data(contentsOf: written)).flatMap { (data: Data) -> [[String]]? in try? JSONDecoder().decode([[String]].self, from: data) } })
    }

    /// QUESTION-5: each question is told once the one before is answered, and
    /// the answer to the last submits them all, without a key typed in the
    /// terminal. At the width of an iPhone as well.
    func testEveryQuestionIsAnsweredFromADevice() throws {
        for cols in [80, 44] {
            let (phone, id, answers) = try asking(cols: cols)
            XCTAssertEqual(phone.question?.heading, "Question 1 of 3")
            phone.connection.send(.answer(session: id, to: try XCTUnwrap(phone.sessions.first?.state), text: "Green", picked: nil))
            XCTAssertTrue(ReviewCore.spin { phone.question?.number == 2 }, "\(cols): the second was not told: \(phone.states) \(phone.errors)")
            XCTAssertEqual(phone.question?.heading, "Question 2 of 3 · Takes several answers")
            phone.connection.send(.answer(session: id, to: try XCTUnwrap(phone.sessions.first?.state), text: "Basil", picked: ["Ham", "Olive"]))
            XCTAssertTrue(ReviewCore.spin { phone.question?.number == 3 }, "\(cols): the third was not told: \(phone.states) \(phone.errors)")
            phone.connection.send(.answer(session: id, to: try XCTUnwrap(phone.sessions.first?.state), text: "Huge", picked: nil))
            XCTAssertTrue(ReviewCore.spin { answers() != nil }, "\(cols): never submitted: \(phone.states) \(phone.errors)")
            XCTAssertEqual(answers(), [["Green"], ["Ham", "Olive", "Basil"], ["Huge"]])
            XCTAssertTrue(ReviewCore.spin { phone.sessions.first?.state == .done(said: "All answered.") })
            XCTAssertEqual(phone.errors, [])
        }
    }

    /// QUESTION-6: one answered in the terminal is told as gone on, and an
    /// answer to it that comes later is refused, with a word, and typed
    /// nowhere. The user who ends it in the terminal submits it there.
    func testAQuestionAnsweredInTheTerminalIsGoneOnFrom() throws {
        let (phone, id, answers) = try asking()
        let first = try XCTUnwrap(phone.sessions.first?.state)
        phone.connection.send(.attach(session: id, size: TermSize(cols: 80, rows: 30)))
        // Answered there, and from the device before it was told.
        phone.connection.sendInput(Data("\r".utf8), to: id)
        XCTAssertTrue(ReviewCore.spin { phone.question?.number == 2 }, "\(phone.states)")
        phone.connection.send(.answer(session: id, to: first, text: "Blue", picked: nil))
        XCTAssertTrue(ReviewCore.spin { phone.errors == [PushWords.movedOn] }, "\(phone.errors)")
        // Back, and on again: the device follows.
        phone.connection.sendInput(Data("\u{1b}[D".utf8), to: id)
        XCTAssertTrue(ReviewCore.spin { phone.question?.number == 1 }, "\(phone.states)")
        phone.connection.sendInput(Data("\t".utf8), to: id)
        XCTAssertTrue(ReviewCore.spin { phone.question?.number == 2 })
        phone.connection.sendInput(Data("\r\u{1b}[C".utf8), to: id)
        XCTAssertTrue(ReviewCore.spin { phone.question?.number == 3 })
        phone.connection.sendInput(Data("\r".utf8), to: id)
        XCTAssertFalse(ReviewCore.spin(1.5) { answers() != nil }, "what is answered in the terminal is submitted there")
        phone.connection.send(.answer(session: id, to: try XCTUnwrap(phone.sessions.first?.state), text: "Small", picked: nil))
        XCTAssertTrue(ReviewCore.spin { phone.errors.last == PermissionChoice.notShown }, "\(phone.errors)")
        phone.connection.sendInput(Data("\r".utf8), to: id)
        XCTAssertTrue(ReviewCore.spin { answers() == [["Red"], ["Ham"], ["Small"]] }, "\(String(describing: answers()))")
    }

    /// QUESTION-8: two answers at once, as from two devices or a second
    /// touch: the first is taken, the other goes nowhere. One passed over in
    /// the terminal is not submitted for the user.
    func testASecondAnswerAndOnePassedOverAreNotTaken() throws {
        let (phone, id, answers) = try asking()
        let first = try XCTUnwrap(phone.sessions.first?.state)
        for text in ["Green", "Blue"] { phone.connection.send(.answer(session: id, to: first, text: text, picked: nil)) }
        XCTAssertTrue(ReviewCore.spin { phone.question?.number == 2 && phone.errors == [PushWords.movedOn] }, "\(phone.states) \(phone.errors)")
        phone.connection.send(.attach(session: id, size: TermSize(cols: 80, rows: 30)))
        phone.connection.sendInput(Data("\t".utf8), to: id)
        XCTAssertTrue(ReviewCore.spin { phone.question?.number == 3 })
        phone.connection.send(.answer(session: id, to: try XCTUnwrap(phone.sessions.first?.state), text: "Small", picked: nil))
        XCTAssertFalse(ReviewCore.spin(2) { answers() != nil }, "submitted with a question nobody answered")
        phone.connection.sendInput(Data("\r".utf8), to: id)
        XCTAssertTrue(ReviewCore.spin { answers() == [["Green"], [], ["Small"]] }, "\(String(describing: answers()))")
    }

    /// An agent typed by hand in a shell is answered like any other, and one
    /// seen on an app from before 2.0 is seen.
    func testAnAgentTypedInAShellIsAnswered() throws {
        let folder = try ReviewCore.Folder("typed")
        defer { folder.remove() }
        let server = HostServer(configuration: folder.configuration())
        let port = try server.start()
        defer { server.stop() }
        let phone = Client(port: port, name: "phone")
        let bin = folder.root.appendingPathComponent("claude")
        let written = folder.root.appendingPathComponent("answers.json")
        // Found by its command's name, as the agents' own programs are.
        try FileManager.default.copyItem(at: Repository.file("scripts/test/demo-form.py"), to: bin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        phone.connection.send(.create(CreateRequest(cwd: folder.root.path, size: TermSize(cols: 80, rows: 30))))
        XCTAssertTrue(ReviewCore.spin { phone.sessions.first != nil })
        let id = try XCTUnwrap(phone.sessions.first?.id)
        phone.connection.send(.attach(session: id, size: TermSize(cols: 80, rows: 30)))
        ReviewCore.spin(0.5) { false }
        let typed = "AGENTTERM_DEMO_FORM_AFTER=4 AGENTTERM_DEMO_TOOL=\(shellQuote(tool.path)) AGENTTERM_DEMO_FORM_ANSWERS=\(shellQuote(written.path)) \(shellQuote(bin.path))\r"
        phone.connection.sendInput(Data(typed.utf8), to: id)
        XCTAssertTrue(ReviewCore.spin(15) { phone.question?.number == 1 }, "\(phone.states) \(String(describing: phone.sessions.first))")
        let asEarlierAppsKnowIt = AgentState.waitingForAnswer(AgentQuestion(text: "Which color?", choices: ["Red", "Green", "Blue"]))
        let other = Client(port: port, name: "other")
        XCTAssertTrue(ReviewCore.spin { other.question != nil })
        phone.connection.send(.noticeSeen(session: id, state: asEarlierAppsKnowIt))
        XCTAssertTrue(ReviewCore.spin { other.seen.count == 1 }, "seen on one is seen on the other")
        phone.connection.send(.answer(session: id, to: asEarlierAppsKnowIt, text: "Blue", picked: nil))
        XCTAssertTrue(ReviewCore.spin { phone.question?.number == 2 }, "\(phone.states) \(phone.errors)")
        phone.connection.sendInput(Data("\u{1b}".utf8), to: id)
    }

    /// QUESTION-5 with the real agents, by hand only: it spends a little of the
    /// owner's accounts (`AGENTTERM_TRIAL_QUESTIONS=<a trusted folder> swift
    /// test --filter testTheRealAgentsAreAnswered`). Antigravity tells its
    /// questions through the hooks of the AgentTerm installed on this Mac.
    func testTheRealAgentsAreAnswered() throws {
        guard let trusted = ProcessInfo.processInfo.environment["AGENTTERM_TRIAL_QUESTIONS"] else { throw XCTSkip("by hand only") }
        let trial = URL(fileURLWithPath: trusted).appendingPathComponent("questions-trial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: trial) }
        let folder = try ReviewCore.Folder("questions-trial")
        defer { folder.remove() }
        var configuration = folder.configuration()
        configuration.home = FileManager.default.homeDirectoryForCurrentUser.path
        let server = HostServer(configuration: configuration)
        let port = try server.start()
        defer { server.stop() }
        let ask =
            "exactly once, now, with all of these questions in that one call, in this order: (1) Which color? with options Red, Green, Blue, one choice only. (2) Which toppings? with options Ham, Corn, Olive, several may be picked. (3) Which size? with options Small, Large, one choice only. Do nothing else."
        let plugin = folder.root.appendingPathComponent("plugin")
        func write(_ json: Any, _ path: String) throws {
            let file = plugin.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: json).write(to: file)
        }
        let hook = { (agent: String, event: String) in AgentHooks.command(tool: self.tool.path, agent: agent, event: event) }
        let about = ["name": "agentterm-trial", "version": "0.0.0", "description": "The trial's hooks"]
        try write(about, "claude/.claude-plugin/plugin.json")
        try write(["hooks": Dictionary(uniqueKeysWithValues: AgentHooks.claudeEvents.map { ($0, [["hooks": [["type": "command", "command": hook("claude", $0)]]]]) })], "claude/hooks/hooks.json")
        try write(about.merging(["hooks": "hooks.json"]) { $1 }, "copilot/plugin.json")
        try write(
            ["version": 1, "hooks": Dictionary(uniqueKeysWithValues: AgentHooks.copilotEvents.map { ($0, [["type": "command", "bash": hook("copilot", $0), "timeoutSec": 10] as [String: Any]]) })]
                as [String: Any],
            "copilot/hooks.json")
        // Its folders, for this run alone.
        let trust = #"{"trustedWorkspaces":["\#(trial.path)/agy-44","\#(trial.path)/agy-90"]}"#
        let agents = [
            "claude": "--model haiku --effort low --tools AskUserQuestion --strict-mcp-config --plugin-dir \(shellQuote(plugin.path))/claude \(shellQuote("Call the AskUserQuestion tool " + ask))",
            "copilot": "--model claude-haiku-4.5 --plugin-dir \(shellQuote(plugin.path))/copilot -i \(shellQuote("Call your ask_user tool with one form, a property for each question, " + ask))",
            "agy": "--settings \(shellQuote(trust)) --model gemini-helium-low -i \(shellQuote("Call your ask_question tool " + ask))",
        ]
        // With 9 rows, as an iPhone once left it with the keyboard up, they
        // show one choice at a time and are not answered (`TerminalContainerView.show`).
        let rows = ProcessInfo.processInfo.environment["AGENTTERM_TRIAL_ROWS"].flatMap { Int($0) } ?? 40
        let phone = Client(port: port, name: "phone")
        var screens: [SessionID: ScreenEmulator] = [:]
        phone.connection.onOutput = { id, data in screens[id]?.feed(data) }
        for (agent, flags) in agents where ProcessInfo.processInfo.environment["AGENTTERM_TRIAL_AGENT"].map({ $0 == agent }) ?? true {
            for cols in [44, 90] {
                let bin = folder.root.appendingPathComponent("\(agent)-\(cols)")
                let place = trial.appendingPathComponent("\(agent)-\(cols)")
                for one in [bin, place] { try FileManager.default.createDirectory(at: one, withIntermediateDirectories: true) }
                let script = bin.appendingPathComponent(agent)
                try "#!/bin/zsh -l\nexport AGENTTERM_EVENTS=\"$AGENTTERM_DEV_EVENTS\"\nexec \(agent) \(flags)\n".write(to: script, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
                phone.connection.send(.create(CreateRequest(command: script.path, cwd: place.path, title: "\(agent)-\(cols)", size: TermSize(cols: cols, rows: rows))))
            }
        }
        XCTAssertTrue(ReviewCore.spin(5) { phone.sessions.count == 6 } || ProcessInfo.processInfo.environment["AGENTTERM_TRIAL_AGENT"] != nil)
        for one in phone.sessions {
            screens[one.id] = ScreenEmulator(size: one.size, scrollback: 0)
            phone.connection.send(.attach(session: one.id, size: one.size))
        }
        let given = ["Which color?": ("Blue", nil), "Which toppings?": ("Basil", ["Ham", "Olive"]), "Which size?": ("Large", nil)] as [String: (String, [String]?)]
        var told: [String: [AgentQuestion]] = [:]
        var sent: [SessionID: (AgentState, Date)] = [:]
        var drawn = ""
        func isOver(_ one: SessionInfo) -> Bool { told[one.title ?? ""]?.count == 3 && one.state?.isWaiting == false }
        XCTAssertTrue(
            ReviewCore.spin(45) {
                for one in phone.sessions {
                    guard let state = one.state, case .waitingForAnswer(let question) = state, let answer = given[question.text] else { continue }
                    if told[one.title ?? "", default: []].last != question { told[one.title ?? "", default: []].append(question) }
                    // Refused until the form is drawn, so sent again.
                    if let last = sent[one.id], last.0 == state, Date().timeIntervalSince(last.1) < 4 { continue }
                    sent[one.id] = (state, Date())
                    drawn += "\n---- \(one.title ?? "") \(question.headed)\n\(screens[one.id]?.text ?? "")\n"
                    phone.connection.send(.answer(session: one.id, to: state, text: answer.0, picked: answer.1))
                }
                return phone.sessions.allSatisfy(isOver)
            })
        ReviewCore.spin(3) { false }
        var seen = "errors \(phone.errors)\n\(drawn)"
        for one in phone.sessions {
            let text = screens[one.id]?.text ?? ""
            let name = one.title ?? ""
            seen += "\n######## \(name) told \(told[name, default: []].map(\.headed)) state \(String(describing: one.state))\n\(text)\n"
            for wanted in ["Blue", "Large", "Ham, Olive, Basil"] { XCTAssertTrue(text.contains(wanted), "\(name): \(wanted)") }
        }
        try seen.write(to: URL(fileURLWithPath: trusted).appendingPathComponent("questions-trial.txt"), atomically: true, encoding: .utf8)
    }

    /// An app from before 2.0 sends back the question without what it does
    /// not know of it.
    func testAnEarlierAppsAnswerIsTaken() {
        let plain = AgentQuestion(text: color.text, choices: color.choices)
        XCTAssertTrue(AgentState.waitingForAnswer(color).isNamed(by: .waitingForAnswer(plain)))
        XCTAssertFalse(AgentState.waitingForAnswer(plain).isNamed(by: .waitingForAnswer(color)))
        XCTAssertFalse(AgentState.waitingForAnswer(color).isNamed(by: .waitingForAnswer(AgentQuestion(text: color.text, choices: color.choices, number: 2, of: 3))))
        XCTAssertFalse(AgentState.waitingForAnswer(color).isNamed(by: .waitingForPermission(plain)))
        XCTAssertEqual(PushNotice.digest(.waitingForAnswer(color)), PushNotice.digest(.waitingForAnswer(plain)), "a reply from its notification")
    }
}

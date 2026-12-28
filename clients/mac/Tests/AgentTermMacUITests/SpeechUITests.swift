import AgentTermProtocol
import XCTest

/// Dictation into the terminal, and an agent's answer read aloud (SPEECH-4
/// to SPEECH-6 in docs/TESTING.md). The app hears a file instead of the
/// microphone, and reads without a sound.
final class SpeechUITests: MacUITestCase {
    private static let said = "list all the files in this folder"

    override func setUpWithError() throws {
        let sound = FileManager.default.temporaryDirectory.appendingPathComponent("agentterm-speech-\(UUID().uuidString).aiff")
        addTeardownBlock { try? FileManager.default.removeItem(at: sound) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Samantha", "-o", sound.path, Self.said]
        try say.run()
        say.waitUntilExit()
        try XCTSkipUnless(say.terminationStatus == 0, "this Mac has no voice to make the sound with")
        appEnvironment["AGENTTERM_DICTATION_SOUND"] = sound.path
        appEnvironment["AGENTTERM_SILENT_SPEECH"] = "1"
        appArguments = ["-dictationLanguage", "en-US"]
        try super.setUpWithError()
    }

    private func newShell(_ phone: Device) throws -> SessionInfo {
        app.menu(["File", "New Shell"])
        wait("the shell to start") { phone.sessions.count == 1 }
        let shell = try XCTUnwrap(phone.sessions.first)
        app.wait(for: .id("terminal-\(shell.id)"))
        phone.send(.attach(session: shell.id, size: shell.size))
        return shell
    }

    /// SPEECH-4: what is heard shows over the terminal, and is on its
    /// command line, not sent, once the user is done: with the last word,
    /// which the recognizer keeps to itself until the sound is over.
    func testDictationGoesToTheTerminalWithoutReturn() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("dictation is there from macOS 26") }
        let phone = try device()
        let shell = try newShell(phone)
        app.press(.id("dictate"))
        // The first time, macOS downloads the language.
        app.wait("what was said to show over the terminal", timeout: 60) { (self.app.value(of: .id("dictation-heard")) ?? "").lowercased().contains("all the files") }
        XCTAssertFalse(phone.text(shell.id).lowercased().contains("files in this folder"), "typed before the user was done")
        shot("listening")
        app.press(.id("dictate"))
        app.waitGone(.id("dictation-heard"))
        wait("the words on the command line") { phone.text(shell.id).lowercased().contains("in this folder") }
        // Sent, the shell would say that there is no such command.
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(phone.text(shell.id).contains("command not found"), phone.text(shell.id))
        shot("typed")
    }

    /// SPEECH-5: the speaker reads the answer of an agent that is done, and
    /// stops; there is nothing to read of a shell.
    func testTheLastAnswerIsReadAndStopped() throws {
        let phone = try device()
        _ = try newShell(phone)
        XCTAssertEqual(app.wait(for: .id("read-answer"))?.enabled, false, "a shell has no answer")

        let folder = root.appendingPathComponent("speaker")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("claude")
        let answer = String(repeating: "I fixed the login test and ran all of the tests again. ", count: 20)
        let event = #"{"hook_event_name":"Stop","last_assistant_message":"\#(answer)"}"#
        try "#!/bin/sh\nsleep 1\nprintf '%s' '\(event)' | '\(hostExecutable.path)' hook claude Stop\nexec sleep 600\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        phone.send(.create(CreateRequest(command: script.path, cwd: project.path, title: "speaker")))
        wait("the agent's session") { phone.sessions.count == 2 }
        let agent = try XCTUnwrap(phone.sessions.max { $0.id < $1.id })
        app.press(.id("session-\(agent.id)"))
        wait("the agent to be done", timeout: 15) { phone.sessions.first { $0.id == agent.id }?.state?.answer != nil }

        app.press(.id("read-answer"))
        app.wait(for: .button("Stop Reading"))
        shot("reading")
        app.press(.id("read-answer"))
        app.wait(for: .button("Read Answer Aloud"))
    }

    /// SPEECH-6: the language is in Settings > Dictation; the switch in Read
    /// Aloud, off until it is wanted, with the rate and the voice under it.
    func testTheSettings() throws {
        app.press(.id("place-settings"))
        if #available(macOS 26.0, *) {
            app.press(.id("settings-dictation"))
            app.wait(for: .id("dictation-language"))
            shot("dictation-settings")
        }
        app.press(.id("settings-read-aloud"))
        app.wait(for: .id("read-aloud"))
        for id in ["speaking-rate", "voice-language", "speaking-voice", "voice-sample"] { app.wait(for: .id(id)) }
        XCTAssertFalse(app.isSelected(.id("read-aloud")) || app.value(of: .id("read-aloud")) == "1")
        app.press(.id("read-aloud"))
        app.wait("the switch to be on") { self.app.value(of: .id("read-aloud")) == "1" }
        shot("settings")
    }
}

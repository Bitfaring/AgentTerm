import AppKit
import QuartzCore

/// The measurement hooks `perf/macos.py` drives (DESIGN section 12, "the gate").
///
/// Off unless the app is started with `AGENTTERM_PERF=1`. Then it reads one command a line from
/// standard input and reports on standard output, so a script can open windows and tabs and type
/// without going through the keyboard and the owner's input method. Times are Unix seconds, so
/// the script can set them against its own clock.
@MainActor
final class Perf {
    nonisolated static let isEnabled = ProcessInfo.processInfo.environment["AGENTTERM_PERF"] == "1"
    static let shared = Perf()

    /// Commands the app answers: `window`, `tab`, `close`, `key`, `quit`.
    var onCommand: ((String) -> Void)?

    private var hasReportedFirstFrame = false
    private var hasReportedVisible = false
    /// When the injected key went in, and when the session first had output after it.
    private var pendingKey: (pressed: CFTimeInterval, output: CFTimeInterval?)?

    private init() {}

    func start() {
        guard Perf.isEnabled else { return }
        let thread = Thread {
            while let line = readLine() {
                let command = line.trimmingCharacters(in: .whitespaces)
                DispatchQueue.main.async { MainActor.assumeIsolated { Perf.shared.onCommand?(command) } }
            }
        }
        thread.stackSize = 64 * 1024
        thread.start()
    }

    nonisolated private static let markedLock = NSLock()
    nonisolated(unsafe) private static var marked: Set<String> = []

    /// Reports the first time a stage of launch is reached, for finding where launch time goes.
    nonisolated static func mark(_ stage: String) {
        guard isEnabled else { return }
        markedLock.lock()
        let isFirst = marked.insert(stage).inserted
        markedLock.unlock()
        if isFirst { report(String(format: "mark %@ %.6f", stage, Date().timeIntervalSince1970)) }
    }

    nonisolated static func report(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    /// Unix time of a host time from `CACurrentMediaTime`'s clock.
    /// A drawable that was never shown has a presented time of 0: then the time it was let go.
    nonisolated private static func unixTime(_ hostTime: CFTimeInterval) -> Double {
        let now = CACurrentMediaTime()
        return Date().timeIntervalSince1970 - (now - (hostTime > 0 ? hostTime : now))
    }

    /// The window server shows the first window: a frame drawn earlier is on screen only now.
    func windowBecameVisible() {
        guard Perf.isEnabled, !hasReportedVisible else { return }
        hasReportedVisible = true
        Perf.report(String(format: "window-visible %.6f", Date().timeIntervalSince1970))
    }

    /// Types `1` into `view` the way a key press arrives, through `keyDown` and the input method.
    func injectKey(into view: NSView) {
        guard let window = view.window else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: uptime,
                windowNumber: window.windowNumber, context: nil, characters: "1",
                charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18)
        }
        guard let down = event(.keyDown), let up = event(.keyUp) else { return }
        pendingKey = (CACurrentMediaTime(), nil)
        view.keyDown(with: down)
        view.keyUp(with: up)
    }

    /// The session had output at `time` (taken on its reader thread): the first after an injected
    /// key is the shell's echo.
    func sessionOutput(at time: CFTimeInterval) {
        guard Perf.isEnabled, var key = pendingKey, key.output == nil, time >= key.pressed else { return }
        key.output = time
        pendingKey = key
    }

    /// A frame showing new content was committed. Returns what to run once it is on screen.
    func framePresentedHandler() -> (@Sendable (CFTimeInterval) -> Void)? {
        guard Perf.isEnabled else { return nil }
        var actions: [@Sendable (CFTimeInterval) -> Void] = []
        if !hasReportedFirstFrame {
            hasReportedFirstFrame = true
            actions.append { Perf.report(String(format: "first-frame %.6f", Perf.unixTime($0))) }
        }
        if let key = pendingKey, let output = key.output {
            pendingKey = nil
            // The app's share is from the echo being read to its frame being committed: the
            // shell's time and the wait for the display's refresh are not the app's. The key's way
            // in (keyDown to the PTY write) is a few microseconds and is left in the total only.
            let pressed = key.pressed
            let committed = CACurrentMediaTime()
            let isActive = NSApp.isActive ? 1 : 0
            actions.append { presented in
                let total = ((presented > 0 ? presented : CACurrentMediaTime()) - pressed) * 1000
                let share = (committed - output) * 1000
                let echo = (output - pressed) * 1000
                Perf.report(String(format: "key %.3f %.3f %.3f %d", total, share, echo, isActive))
            }
        }
        if actions.isEmpty { return nil }
        let all = actions
        return { presented in
            for action in all { action(presented) }
        }
    }
}

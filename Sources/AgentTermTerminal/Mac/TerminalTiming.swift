#if os(macOS)
import AppKit
import Darwin
import QuartzCore

/// How long a key takes to be drawn, and the first screen after the app
/// started: for the measurements only (PERF-17). Off, and free, unless
/// AGENTTERM_MEASURE_KEYS names a file to note them in; then the terminal
/// that is on show presses keys of its own, as nothing may go through the
/// keyboard of the person at the Mac.
@MainActor
enum TerminalTiming {
    private static let file: FileHandle? = {
        guard let path = ProcessInfo.processInfo.environment["AGENTTERM_MEASURE_KEYS"] else { return nil }
        FileManager.default.createFile(atPath: path, contents: nil)
        return FileHandle(forWritingAtPath: path)
    }()
    private static var pressedAt: CFTimeInterval?
    private static var answeredAt: CFTimeInterval?
    private static var isDrawn = false, isNoted = false
    private static var pressing = false

    private static func note(_ text: String) { try? file?.write(contentsOf: Data((text + "\n").utf8)) }

    static func pressed() {
        guard file != nil else { return }
        pressedAt = CACurrentMediaTime()
        answeredAt = nil
    }

    static func fed() {
        if file != nil, answeredAt == nil { answeredAt = CACurrentMediaTime() }
    }

    /// The window is on screen, as the system says, and the terminal drawn in it.
    static func seen(_ isVisible: Bool) {
        guard file != nil, isVisible, isDrawn, !isNoted else { return }
        isNoted = true
        note(String(format: "launch %.1f", sinceTheProcessStarted * 1000))
    }

    /// A frame was handed to the system.
    static func shown(in view: MacTerminalView) {
        guard file != nil, let answered = answeredAt else { return }
        let now = CACurrentMediaTime()
        isDrawn = true
        seen(view.window?.occlusionState.contains(.visible) == true)
        if let pressed = pressedAt { note(String(format: "key %.3f %.3f", (now - pressed) * 1000, (now - answered) * 1000)) }
        pressedAt = nil
        guard !pressing else { return }
        pressing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak view] in press(300, in: view) }
    }

    private static func press(_ left: Int, in view: MacTerminalView?) {
        guard left > 0, let view, let window = view.window else { return note("done") }
        let isReturn = left % 60 == 0, text = isReturn ? "\r" : "a"
        if let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: isReturn ? 36 : 0)
        {
            view.keyDown(with: event)
        }
        // At no fixed place between two refreshes of the display.
        DispatchQueue.main.asyncAfter(deadline: .now() + .random(in: 0.03...0.07)) { [weak view] in press(left - 1, in: view) }
    }

    private static var sinceTheProcessStarted: TimeInterval {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return 0 }
        let start = info.kp_proc.p_starttime
        return Date().timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1e6
    }
}
#endif

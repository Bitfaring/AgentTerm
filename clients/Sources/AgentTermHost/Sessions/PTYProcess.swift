#if os(macOS)
import AgentTermProtocol
import CAgentTermPTY
import Darwin
import Foundation
import os

public enum PTYError: Error, CustomStringConvertible {
    case openFailed(Int32)
    case spawnFailed(Int32)

    public var description: String {
        switch self {
        case .openFailed(let code): return "could not open a pseudo terminal: \(String(cString: strerror(code)))"
        case .spawnFailed(let code): return "could not start the process: \(String(cString: strerror(code)))"
        }
    }
}

// These ioctl request codes are function-like macros in C and are not
// imported into Swift.
private let ioctlSetWindowSize: UInt = 0x8008_7467  // TIOCSWINSZ
private let ioctlGetWindowSize: UInt = 0x4008_7468  // TIOCGWINSZ

/// A child process attached to a pseudo terminal.
///
/// The child runs in its own session with the pseudo terminal as its
/// controlling terminal, so it is told about resizes (SIGWINCH) and job
/// control and Ctrl-C work as in any terminal. See `agentterm_spawn_pty` for
/// why starting it takes a small piece of C.
///
/// `onOutput` and `onExit` are called on the queue given at init. `onExit` is
/// called once, after all remaining output has been delivered.
public final class PTYProcess {
    public let pid: pid_t
    public var onOutput: ((Data) -> Void)?
    public var onExit: ((Int32) -> Void)?

    private let master: Int32
    private let queue: DispatchQueue
    private let writeQueue = DispatchQueue(label: "agentterm.pty.write")
    /// Whether `master` is still this terminal's, read and changed on
    /// `writeQueue` only: it is closed there, after every write asked
    /// before, so that no write reaches the number once it is another
    /// terminal's or file's (#275).
    private final class Descriptor { var isOpen = true }
    private let descriptor = Descriptor()
    /// Reading has a queue of its own: the kernel hands a terminal's output
    /// over a thousand bytes at a time, and a program that prints fast waits
    /// for each of them to be fetched. They are put together here and
    /// delivered in pieces of up to `pieceSize`.
    private let readQueue = DispatchQueue(label: "agentterm.pty.read")
    private var readSource: DispatchSourceRead?
    /// Its output is not read for now (#327): the program waits on a full
    /// PTY, as it does in a terminal that cannot keep up.
    private var readingPaused = false {
        didSet { stopsReading.withLock { $0 = readingPaused } }
    }
    /// The same for `readQueue`, which may be in the middle of reading.
    private let stopsReading = OSAllocatedUnfairLock(initialState: false)
    private static let pieceSize = 64 * 1024
    /// Pieces read and not yet delivered: past 1 MB of them reading waits.
    private let undelivered = DispatchSemaphore(value: piecesAhead)
    private static let piecesAhead = 16
    /// What may still be delivered once reading is paused: the pieces read
    /// ahead, and the one that waits to be.
    static let mostReadAhead = (piecesAhead + 1) * pieceSize
    private var exitSource: DispatchSourceProcess?
    private var finished = false

    public init(
        executable: String,
        arguments: [String],
        environment: [String: String],
        cwd: String,
        size: TermSize,
        queue: DispatchQueue
    ) throws {
        self.queue = queue

        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        let clamped = size.clamped
        var master: Int32 = -1
        var failure: Int32 = 0
        let pid = agentterm_spawn_pty(&master, &failure, executable, argv, envp, cwd, UInt16(clamped.rows), UInt16(clamped.cols))
        guard pid > 0 else { throw PTYError.spawnFailed(failure) }
        self.master = master
        self.pid = pid

        let readSource = DispatchSource.makeReadSource(fileDescriptor: master, queue: readQueue)
        readSource.setEventHandler { [weak self] in self?.readAll() }
        let writeQueue = writeQueue, descriptor = descriptor
        readSource.setCancelHandler {
            writeQueue.async {
                descriptor.isOpen = false
                close(master)
            }
        }
        self.readSource = readSource
        readSource.resume()

        let exitSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        exitSource.setEventHandler { [weak self] in self?.childExited() }
        self.exitSource = exitSource
        exitSource.resume()
    }

    deinit {
        exitSource?.cancel()
        // A source is let go resumed: a suspended one stops the process.
        if readingPaused { readSource?.resume() }
        readSource?.cancel()
    }

    /// Stops reading its output until `resumeReading`. On the queue given
    /// at init.
    public func pauseReading() {
        guard !readingPaused, !finished, let readSource else { return }
        readingPaused = true
        readSource.suspend()
    }

    public func resumeReading() {
        guard readingPaused else { return }
        readingPaused = false
        readSource?.resume()
    }

    /// Sends bytes to the program as if they were typed.
    public func write(_ data: Data) {
        guard !data.isEmpty else { return }
        let fd = master, descriptor = descriptor
        // Writes can block when the program is not reading. They run on their
        // own queue so output keeps flowing meanwhile.
        writeQueue.async {
            // Once the program has ended its terminal is closed, and its
            // number may be another's: nothing more is written (#275).
            guard descriptor.isOpen else { return }
            data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let n = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                    if n > 0 {
                        offset += n
                    } else if n < 0 && errno == EINTR {
                        continue
                    } else {
                        return
                    }
                }
            }
        }
    }

    /// Changes the terminal size. The kernel sends SIGWINCH to the program.
    /// The command the program in front of the terminal was started by:
    /// the leader of its foreground process group (#129). The shell itself
    /// at its prompt; nil when it cannot be told.
    public var foregroundCommand: String? {
        // Asked of an ended program's terminal, the number may be another's.
        guard !finished else { return nil }
        let group = tcgetpgrp(master)
        guard group > 0 else { return nil }
        return ProcessNames.command(of: group)
    }

    /// The folder the program in front of the terminal is in, as a path it
    /// writes there is often relative to it.
    public var foregroundFolder: String? {
        guard !finished else { return nil }
        let group = tcgetpgrp(master)
        return group > 0 ? ProcessNames.folder(of: group) : nil
    }

    /// Whether a program other than the one it started is in front of the
    /// terminal: a command run at the shell's prompt. False at the prompt,
    /// and once the program has ended.
    public var runsAnotherProgram: Bool {
        guard !finished else { return false }
        let group = tcgetpgrp(master)
        return group > 0 && group != pid
    }

    public func resize(_ size: TermSize) {
        guard !finished else { return }
        Self.setSize(size, on: master)
    }

    public var size: TermSize? {
        guard !finished else { return nil }
        var ws = winsize()
        guard ioctl(master, ioctlGetWindowSize, &ws) == 0 else { return nil }
        return TermSize(cols: Int(ws.ws_col), rows: Int(ws.ws_row))
    }

    /// Asks the program to quit the way closing a terminal window does.
    public func hangUp() {
        guard !finished else { return }
        kill(-pid, SIGHUP)
        kill(pid, SIGHUP)
    }

    public func forceKill() {
        guard !finished else { return }
        kill(-pid, SIGKILL)
        kill(pid, SIGKILL)
    }

    private static func setSize(_ size: TermSize, on fd: Int32) {
        let clamped = size.clamped
        var ws = winsize(ws_row: UInt16(clamped.rows), ws_col: UInt16(clamped.cols), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(fd, ioctlSetWindowSize, &ws)
    }

    /// Reads for as long as there is something to read, on `readQueue`, and
    /// delivers it. What a key brings back goes on at once; only in the
    /// middle of a lot of output is a moment given to more of it.
    /// - Parameter limit: To stop after so much, for a terminal whose
    ///   program ended and that something else may write to forever.
    private func readAll(limit: Int? = nil) {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Self.pieceSize, alignment: 16)
        defer { buffer.deallocate() }
        var filled = 0, total = 0
        func deliver() {
            guard filled > 0 else { return }
            let piece = Data(bytes: buffer, count: filled)
            total += filled
            filled = 0
            undelivered.wait()
            queue.async { [weak self, undelivered] in
                self?.onOutput?(piece)
                undelivered.signal()
            }
        }
        while limit.map({ total + filled < $0 }) ?? !stopsReading.withLock({ $0 }) {
            var ready = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
            let isBusy = filled >= 4096
            guard poll(&ready, 1, isBusy ? 1 : 0) > 0, ready.revents & Int16(POLLIN) != 0 else { break }
            let count = read(master, buffer + filled, Self.pieceSize - filled)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            filled += count
            if filled == Self.pieceSize { deliver() }
        }
        deliver()
    }

    private func childExited() {
        guard !finished else { return }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        finished = true
        exitSource?.cancel()
        exitSource = nil
        let exited = (status & 0x7f) == 0
        let code = exited ? (status >> 8) & 0xff : 128 + (status & 0x7f)

        // Deliver whatever the program wrote just before exiting.
        readQueue.async { [self] in
            readAll(limit: 4 * 1024 * 1024)
            queue.async { [self] in
                if readingPaused {
                    readingPaused = false
                    readSource?.resume()
                }
                readSource?.cancel()
                readSource = nil
                onExit?(code)
            }
        }
    }
}
#endif

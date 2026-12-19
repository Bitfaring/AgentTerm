import AppKit
import Foundation

/// This Mac's service, `agenttermd` (DESIGN section 2, D4): it holds the shells, so closing the
/// app by mistake loses nothing, and it is the host remote devices reach. It starts at login
/// (a LaunchAgent, always on) and launchd starts it again if it stops; the app is one of its
/// clients, through a socket only this user can open.
@MainActor
final class LocalService {
    static let shared = LocalService()

    /// Nil when the service cannot be had (no `agenttermd` beside the app): tabs then run in the
    /// app, as when measuring.
    private(set) var connection: RemoteConnection?

    /// A release build and a development build keep separate folders, ports and agents, so both
    /// can run at once (DESIGN section 9, principle 7).
    private static let identifier = Bundle.main.bundleIdentifier ?? "dev.agentterm.AgentTerm2.unbundled"
    private static let port = Bundle.main.bundleIdentifier != nil ? 7720 : 7721
    private static var label: String { identifier + ".agenttermd" }

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(identifier, isDirectory: true)
    }

    static var socketPath: String { folder.appendingPathComponent("agenttermd.sock").path }

    /// Starts the service if it is not running, and connects to it.
    func start() {
        guard connection == nil, let program = Self.program() else {
            if connection == nil { NSLog("AgentTerm: agenttermd not found; tabs run in the app") }
            return
        }
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            if Bundle.main.bundleIdentifier != nil {
                try Self.installAgent(program: program)
            } else {
                Self.spawn(program: program)
            }
        } catch {
            NSLog("AgentTerm: the service could not be started: \(error)")
            return
        }
        // The client keeps trying until the socket is there.
        connection = RemoteConnection.local(socketPath: Self.socketPath)
    }

    /// `agenttermd`: beside the app's own program in the bundle; for `swift run`, the core's
    /// latest build.
    private static func program() -> URL? {
        let fileManager = FileManager.default
        if let beside = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("agenttermd"),
            fileManager.isExecutableFile(atPath: beside.path)
        {
            return beside
        }
        guard Bundle.main.bundleIdentifier == nil else { return nil }
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return ["release", "debug"]
            .map { repository.appendingPathComponent("core/target/\($0)/agenttermd") }
            .first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    private static func arguments(program: URL) -> [String] {
        [
            program.path, "--folder", folder.path, "--name", Host.current().localizedName ?? "Mac", "--port",
            String(port),
        ]
    }

    /// Writes the LaunchAgent and has launchd run it. An agent already loaded with the same
    /// settings is only asked to run; one whose settings changed (the app moved, was renamed) is
    /// loaded again.
    private static func installAgent(program: URL) throws {
        let agents = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        let plist = agents.appendingPathComponent(label + ".plist")
        let settings: [String: Any] = [
            "Label": label,
            "ProgramArguments": arguments(program: program),
            "RunAtLoad": true,
            // Again after a crash; not after it left on its own (another one already runs).
            "KeepAlive": ["SuccessfulExit": false],
            "ProcessType": "Interactive",
            "StandardErrorPath": folder.appendingPathComponent("agenttermd.log").path,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0)
        let domain = "gui/\(getuid())"
        if (try? Data(contentsOf: plist)) == data {
            // Loaded: runs it if it is not running. Not loaded (after logging out of launchd's
            // view, or removed by hand): loads it.
            if launchctl(["kickstart", "\(domain)/\(label)"]) != 0 {
                launchctl(["bootstrap", domain, plist.path])
            }
            return
        }
        launchctl(["bootout", "\(domain)/\(label)"])
        try data.write(to: plist, options: .atomic)
        let status = launchctl(["bootstrap", domain, plist.path])
        if status != 0 { NSLog("AgentTerm: launchctl bootstrap of \(label) said \(status)") }
    }

    @discardableResult
    private static func launchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            NSLog("AgentTerm: launchctl did not run: \(error)")
            return -1
        }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// A development build without a bundle has no LaunchAgent: its service is started here and
    /// outlives the app until logout. A second one leaves on its own when one already runs.
    private static func spawn(program: URL) {
        let process = Process()
        process.executableURL = program
        process.arguments = Array(arguments(program: program).dropFirst())
        process.standardOutput = FileHandle.nullDevice
        let log = folder.appendingPathComponent("agenttermd.log")
        if !FileManager.default.fileExists(atPath: log.path) {
            FileManager.default.createFile(atPath: log.path, contents: nil)
        }
        if let handle = try? FileHandle(forWritingTo: log) {
            handle.seekToEndOfFile()
            process.standardError = handle
        }
        do {
            try process.run()
        } catch {
            NSLog("AgentTerm: agenttermd did not start: \(error)")
        }
    }
}

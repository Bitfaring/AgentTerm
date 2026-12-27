#if os(macOS)
import AgentTermProtocol
import Foundation

/// What the host keeps for every app: how shells start, keeping awake, Start
/// at Login, the folders and how the tabs are arranged.
extension HostServer {
    var settingsFile: URL? {
        configuration.foldersFile?.deletingLastPathComponent().appendingPathComponent("settings.json")
    }

    /// What the host keeps in `settings.json`. Every field is optional, so
    /// the file of an earlier version still reads.
    struct Settings: Codable {
        var keepAwake: Bool?
        var keepAwakeOptions: KeepAwakeOptions?
        /// The user turned Start at Login on or off once: from then on it
        /// is theirs. Until then it is turned on, the default.
        var startAtLoginChosen: Bool?
        /// How shells are started (Settings > Shell).
        var shell: ShellSettings?
    }

    /// The shells the Mac has, to pick from: those `/etc/shells` names and
    /// those Homebrew put in its folders.
    private static var availableShells: [String] {
        let listed = ((try? String(contentsOfFile: "/etc/shells", encoding: .utf8)) ?? "").split(separator: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { $0.hasPrefix("/") }
        let brewed = ["/opt/homebrew/bin", "/usr/local/bin"].flatMap { folder in ["zsh", "bash", "fish", "nu"].map { "\(folder)/\($0)" } }
        var seen = Set<String>()
        return (listed + brewed).filter { FileManager.default.isExecutableFile(atPath: $0) && seen.insert($0).inserted }
    }

    var shellSettingsMessage: ServerMessage {
        .shellSettings(shellSettings, loginShell: HostEnvironment.shell, shells: Self.availableShells)
    }

    /// Start at Login is on by default: turned on the first time a host
    /// that can be started at login runs, until the user has chosen.
    func startAtLoginByDefault() {
        // Without a settings file the user's choice could not be kept: then
        // it is not turned on by itself either.
        guard let item = configuration.loginItem, settingsFile != nil, !startAtLoginChosen else { return }
        // One that could not be turned on is not the user's choice: the
        // next host tries again.
        if !item.isOn {
            do { try item.turnOn() } catch { return }
        }
        startAtLoginChosen = true
        saveSettings()
    }

    func saveSettings() {
        guard let file = settingsFile else { return }
        let settings = Settings(
            keepAwake: awake.isOn, keepAwakeOptions: awake.options,
            startAtLoginChosen: startAtLoginChosen, shell: shellSettings)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? MessageCoding.encode(settings).write(to: file, options: .atomic)
    }

    func broadcastKeepAwake() {
        for client in clients.values where client.authenticated {
            send(.keepAwake(awake.isOn), to: client)
            send(.keepAwakeOptions(awake.options), to: client)
        }
    }

    var tabLayoutFile: URL? {
        configuration.foldersFile?.deletingLastPathComponent().appendingPathComponent("tabs.json")
    }

    func setShellSettings(_ settings: ShellSettings, for client: Client) {
        if let program = settings.program, !FileManager.default.isExecutableFile(atPath: program) {
            return send(.error("\(program) is not a program that can be run: the shell was not changed."), to: client)
        }
        shellSettings = settings
        saveSettings()
        let message = shellSettingsMessage
        for other in clients.values where other.authenticated { send(message, to: other) }
    }

    func setStartAtLogin(_ wanted: Bool, for client: Client) {
        guard let item = configuration.loginItem else { return }
        startAtLoginChosen = true
        saveSettings()
        do {
            if wanted { try item.turnOn() } else { try item.turnOff() }
        } catch {
            send(.error("Could not \(wanted ? "set the host to start" : "stop the host from starting") at login: \(error.localizedDescription)"), to: client)
        }
        // To everyone, and as it is now: also when it could not be changed.
        startAtLoginSaid = item.isOn
        for other in clients.values where other.authenticated { send(.startAtLogin(item.isOn), to: other) }
    }

    func setTabLayout(_ layout: TabLayout, from client: Client) {
        guard layout != tabLayout else { return }
        tabLayout = layout
        if let file = tabLayoutFile, let data = try? JSONEncoder().encode(layout) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        // The sender has it already.
        for other in clients.values where other.authenticated && other !== client {
            send(.tabLayout(layout), to: other)
        }
    }

    func moveFolder(_ path: String, before: String?) {
        guard path != before, let from = folders.firstIndex(of: path) else { return }
        var moved = folders
        moved.remove(at: from)
        moved.insert(path, at: before.flatMap { moved.firstIndex(of: $0) } ?? moved.count)
        guard moved != folders else { return }
        folders = moved
        foldersChanged()
    }

    func addFolder(_ path: String, for client: Client) {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized, isDirectory: &isDirectory), isDirectory.boolValue else {
            send(.error("not a folder: \(path)"), to: client)
            return
        }
        guard !folders.contains(standardized) else { return }
        folders.append(standardized)
        foldersChanged()
    }

    /// The folders inside `path`, hidden ones left out.
    static func listing(of path: String, home: String) -> DirectoryListing? {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard
            let entries = try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            )
        else { return nil }
        let folders =
            entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .map(\.lastPathComponent)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let parent = url.path == "/" ? nil : url.deletingLastPathComponent().path
        let standardHome = URL(fileURLWithPath: home).standardizedFileURL.path
        return DirectoryListing(path: url.path, parent: parent, folders: folders, isHome: url.path == standardHome)
    }

    func foldersChanged() {
        if let file = configuration.foldersFile, let data = try? JSONEncoder().encode(folders) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        for client in clients.values where client.authenticated {
            send(.folders(folders), to: client)
        }
    }

    /// Start at Login turned on or off outside AgentTerm, in System Settings
    /// or by removing the launch agent: every client is told.
    func checkLoginItem() {
        guard let item = configuration.loginItem else { return }
        let on = item.isOn
        guard on != startAtLoginSaid else { return }
        let first = startAtLoginSaid == nil
        startAtLoginSaid = on
        // The first look only notes it: each client was told at its welcome.
        if first { return }
        for client in clients.values where client.authenticated { send(.startAtLogin(on), to: client) }
    }
}
#endif

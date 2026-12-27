import AgentTermClient
import AgentTermProtocol
import SwiftUI

/// The Mac's settings and folders, from here (#155).
extension PhoneModel {
    func setStartAtLogin(_ on: Bool) {
        startAtLogin = on
        connection?.send(.setStartAtLogin(on))
    }

    func setKeepAwake(_ on: Bool) {
        keepAwake = on
        connection?.send(.setKeepAwake(on))
    }

    func setKeepAwakeOptions(_ options: KeepAwakeOptions) {
        keepAwakeOptions = options
        connection?.send(.setKeepAwakeOptions(options))
    }

    /// The user has seen it: it goes here and on every other device.
    func dismiss(_ failure: PartFailure) {
        failures.removeAll { $0.id == failure.id }
        connection?.send(.dismissFailure(id: failure.id))
    }

    /// Puts a listed folder just before another, or last. The Mac keeps
    /// the list, so its window shows the same order.
    func moveFolder(_ path: String, before target: String?) {
        guard path != target, folders.contains(path) else { return }
        connection?.send(.moveFolder(path: path, before: target))
    }

    /// Moves a listed folder one place up (-1) or down (+1).
    func moveFolder(_ path: String, by offset: Int) {
        guard let index = folders.firstIndex(of: path), folders.indices.contains(index + offset) else { return }
        moveFolder(path, before: offset < 0 ? folders[index - 1] : (folders.indices.contains(index + 2) ? folders[index + 2] : nil))
    }

    func canMoveFolder(_ path: String, by offset: Int) -> Bool {
        guard let index = folders.firstIndex(of: path) else { return false }
        return folders.indices.contains(index + offset)
    }

    /// Asks the agents' services again.
    func refreshAccountUsage() {
        connection?.send(.accountUsage(refresh: true))
    }

    struct MacShellSettings: Equatable {
        var settings: ShellSettings
        var loginShell: String
        var shells: [String]
    }

    func askAgentSetup() { connection?.send(.agentSetupStatus) }

    /// Installs or removes AgentTerm's part in an agent's configuration on
    /// the Mac, or in every installed one's (nil): the host runs it there.
    func runAgentSetup(agent: String?, remove: Bool = false) {
        guard status == .connected else { return }
        connection?.send(.runAgentSetup(agent: agent, remove: remove))
    }

    func setShellSettings(_ settings: ShellSettings) {
        guard status == .connected else { return }
        connection?.send(.setShellSettings(settings))
    }

    /// Shows the folders inside `path`, or inside the home folder.
    func browse(_ path: String?) {
        connection?.send(.listDirectory(path: path))
    }

    func addFolder(_ path: String) {
        connection?.send(.addFolder(path: path))
    }

    /// Takes a folder off the list the Mac and the iPhone share. Its sessions
    /// keep running.
    func removeFolder(_ path: String) {
        connection?.send(.removeFolder(path: path))
    }

    func refreshAgents() {
        agentsLoaded = false
        connection?.send(.agents(refresh: true))
    }
}

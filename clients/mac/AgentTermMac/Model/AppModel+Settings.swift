import AgentTermClient
import AgentTermProtocol
import AppKit
import SwiftUI

/// The settings the host keeps, and setting the agents up (#129).
extension AppModel {
    /// Asks the agents' services again.
    func refreshAccountUsage() {
        connection?.send(.accountUsage(refresh: true))
    }

    func setShellSettings(_ settings: ShellSettings) {
        connection?.send(.setShellSettings(settings))
    }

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

    /// The user asked not to be shown the onboarding again.
    static let onboardingHiddenKey = "onboarding.hidden"

    var onboardingHidden: Bool {
        get { UserDefaults.standard.bool(forKey: Self.onboardingHiddenKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.onboardingHiddenKey) }
    }

    /// Asks the host again what each agent has.
    func refreshAgentSetup() {
        connection?.send(.agentSetupStatus)
    }

    /// Adds AgentTerm's hooks to an agent's configuration,
    /// or every installed one's (nil), or takes them out: on this Mac's host
    /// only, which does it with the agents' own commands.
    /// On this Mac's host, or another Mac's, which runs the same (#155).
    func runAgentSetup(agent: String?, remove: Bool = false) {
        guard status == .connected else { return }
        connection?.send(.runAgentSetup(agent: agent, remove: remove))
    }

    /// The setup the host said: the onboarding is shown, once a run of the
    /// app, when an agent installed on this Mac misses something of
    /// AgentTerm's and the user did not ask not to be shown it.
    func agentSetupSaid(_ report: AgentSetupReport) {
        agentSetup = report
        guard !onboardingChecked, !isRemote, report.busy.isEmpty else { return }
        onboardingChecked = true
        if report.needsSetup, !onboardingHidden, ProcessInfo.processInfo.environment["AGENTTERM_NO_ONBOARDING"] == nil { showOnboarding = true }
    }
}

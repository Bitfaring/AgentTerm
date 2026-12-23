import AgentTermKit
import Foundation
import ServiceManagement

/// Whether the host starts when the user logs in, so that a phone reaches the computer after a
/// restart. macOS then runs this program with `--host`, which starts the host and ends: turning this
/// off so never stops a host that runs, and the sessions in it.
enum Autostart {
    static let onlyHost = "--host"
    /// scripts/bundle-mac.sh writes it into the app.
    private static var service: SMAppService { .agent(plistName: "host.plist") }

    static var isOn: Bool { service.status == .enabled }

    static func set(_ isOn: Bool) throws {
        if isOn {
            try service.register()
            // The user has turned it off in the system's settings before, and only there is it on again.
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } else {
            try service.unregister()
        }
    }
}

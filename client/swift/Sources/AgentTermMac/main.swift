import AgentTermKit
import AppKit

if CommandLine.arguments.contains(Autostart.onlyHost) {
    // Nobody looks yet; what the host itself says is in its log.
    if let problem = Core.startHost() { NSLog("AgentTerm: \(problem)") }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()

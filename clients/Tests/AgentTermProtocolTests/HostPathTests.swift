import AgentTermProtocol
import XCTest

/// REMOTE-52: what a device shows of a host on another system.
final class HostPathTests: XCTestCase {
    func testThePartsOfAPathAreItsSystems() {
        XCTAssertEqual(HostPath.name("/bin/zsh"), "zsh")
        XCTAssertEqual(HostPath.name("/Users/me/odd\\name"), "odd\\name")
        XCTAssertEqual(HostPath.name("C:\\WINDOWS\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"), "powershell.exe")
        XCTAssertEqual(HostPath.name("C:/Users/me/website"), "website")
        XCTAssertEqual(HostPath.name("\\\\server\\share\\website\\"), "website")
        XCTAssertEqual(HostPath.name("C:\\"), "C:")
    }

    func testTheUsualShellIsNamedAlone() {
        XCTAssertEqual(ShellWords.usual("C:\\Program Files\\PowerShell\\7\\pwsh.exe"), "Usual shell (pwsh.exe)")
        XCTAssertEqual(ShellWords.usual("/bin/zsh"), "Usual shell (zsh)")
    }
}

import Foundation
import XCTest

/// HANDOFF-4: what `syspolicy_check` writes of a signed app stops a release
/// only when it is the app's fault.
final class MacSignatureReportTests: XCTestCase {
    private static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let script = repository.appendingPathComponent("scripts/check-mac-signature.sh").path

    /// As GitHub's runner wrote it on 2026-12-27, of an app a Mac had
    /// nothing against.
    private static let xprotect = """
        Internal Xprotect Error
            Severity: Fatal\u{20}
            Full Error: One or more files in your application triggered an Xprotect\u{20}
                error.\u{20}
            Type: Distribution Error\u{20}
            Suggested Fix: Please take a sysdiagnose and file a Feedback using Feedback\u{20}
                Assistant.app.\u{20}
            Documentation:\u{20}

        """

    /// Of an app whose profile does not fit it.
    private static let provisioning = """
        Provisioning Error
            Severity: Fatal\u{20}
            Full Error:\u{20}
            Type: Distribution Error\u{20}
            Suggested Fix: Please manually update the profile\u{20}
                (AgentTerm.app/Contents/embedded.provisionprofile)\u{20}
                at developer.apple.com to add this device or enable Automatic Signing\u{20}
                in Xcode.\u{20}

        """

    /// Of every app that is signed and not notarized yet.
    private static let notary = """
        Codesign Error
            File: AgentTerm.app/Contents/MacOS/AgentTerm\u{20}
            Severity: Fatal\u{20}
            Full Error: Gatekeeper rejected this file.\u{20}
            Type: Notary Error\u{20}
            Suggested Fix:\u{20}

        """

    /// Whether the script lets an app with these errors through, and its words.
    private func judge(_ errors: [String]) throws -> (passes: Bool, words: String) {
        let line = String(repeating: "-", count: 63)
        let report = (["App has failed one or more pre-notarization checks.", line] + errors + [line]).joined(separator: "\n") + "\n"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("signature-report-\(UUID().uuidString).txt")
        try report.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [Self.script, "--report", file.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let words = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus == 0, words)
    }

    func testXProtectFailingOnTheRunnerIsToldAndLetThrough() throws {
        let alone = try judge([Self.xprotect])
        XCTAssertTrue(alone.passes, alone.words)
        XCTAssertTrue(alone.words.contains("warning: "), alone.words)
        let withNotary = try judge([Self.xprotect, Self.notary])
        XCTAssertTrue(withNotary.passes, withNotary.words)
    }

    func testAnAppNotNotarizedYetPasses() throws {
        let result = try judge([Self.notary])
        XCTAssertTrue(result.passes, result.words)
        XCTAssertFalse(result.words.contains("warning: "), result.words)
    }

    func testAProfileThatDoesNotFitStopsTheRelease() throws {
        for errors in [[Self.provisioning], [Self.xprotect, Self.provisioning], [Self.provisioning, Self.notary]] {
            let result = try judge(errors)
            XCTAssertFalse(result.passes, result.words)
            XCTAssertTrue(result.words.contains("Provisioning Error"), result.words)
        }
    }
}

import Foundation
import XCTest

/// SIRI-5: App Store Connect refuses a build whose App Intents are described
/// with "Mac" (ITMS-90626), by e-mail and only once it is uploaded. Apple
/// names no list of such words; its other names are kept out as well.
final class IntentWordsTests: XCTestCase {
    private static let refused = ["mac", "iphone", "ipad", "apple", "siri"]

    /// Every text of an intent the system shows, with the file it is in.
    private func intentTexts() throws -> [(file: String, text: String)] {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("iOS")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        let text = #/(?:IntentDescription\(|static let title: LocalizedStringResource = |shortTitle: )"([^"]*)"/#
        var found: [(file: String, text: String)] = []
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains("import AppIntents") else { continue }
            found += source.matches(of: text).map { (file.lastPathComponent, String($0.output.1)) }
        }
        return found
    }

    func testNoIntentIsDescribedWithAWordAppleRefuses() throws {
        let texts = try intentTexts()
        XCTAssertTrue(texts.contains { $0.file == "AgentShortcuts.swift" }, "the intents' texts were not found")
        XCTAssertTrue(texts.contains { $0.file == "OpenWaitingAgent.swift" }, "the intents' texts were not found")
        for (file, text) in texts {
            for word in Self.refused {
                XCTAssertFalse(text.localizedCaseInsensitiveContains(word), "\(file): “\(text)” has “\(word)”")
            }
        }
    }
}

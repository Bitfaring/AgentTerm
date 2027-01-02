import XCTest

/// IOS-35: the keys over the keyboard, as the user puts them.
@MainActor
final class KeyBarLayoutTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: "key-bar-tests")
        defaults.removePersistentDomain(forName: "key-bar-tests")
    }

    func testTheStandardBar() {
        let layout = KeyBarLayout(defaults: defaults)
        XCTAssertEqual(layout.keys.map(\.label), ["esc", "tab", "⇧tab", "^C", "↑", "↓", "←", "→", "⏎", "^D", "^L", "^R", "^Z"])
        XCTAssertEqual(layout.more.map(\.label), ["^O", "^E"])
        XCTAssertTrue(layout.isStandard)
    }

    func testAnArrangedBarIsKept() throws {
        let layout = KeyBarLayout(defaults: defaults)
        layout.move(from: [8], to: 0)
        layout.remove(at: [1, 2])
        layout.add(try XCTUnwrap(BarKey.combination(.option, "T")))
        layout.add(try XCTUnwrap(BarKey.named("Up")))
        let wanted = ["Return", "Shift Tab", "Control C", "Up", "Down", "Left", "Right", "Control D", "Control L", "Control R", "Control Z", "Option T"]
        XCTAssertEqual(layout.keys.map(\.name), wanted)
        XCTAssertEqual(KeyBarLayout(defaults: defaults).keys.map(\.name), wanted, "the bar is another one after the app was closed")
        XCTAssertEqual(layout.more.map(\.name), ["Escape", "Tab", "Control O", "Control E"])
        layout.reset()
        XCTAssertTrue(KeyBarLayout(defaults: defaults).isStandard)
    }

    func testAKeyThisVersionDoesNotKnowIsLeftOut() {
        defaults.set(["Escape", "Hyper Q", "Control é", "Option"], forKey: "keyBar")
        XCTAssertEqual(KeyBarLayout(defaults: defaults).keys.map(\.name), ["Escape"])
    }

    func testWhatACombinationSends() {
        XCTAssertEqual(BarKey.named("Control C")?.press, .bytes([0x03]))
        XCTAssertEqual(BarKey.named("Control Z")?.press, .bytes([0x1a]))
        XCTAssertEqual(BarKey.named("Option T")?.press, .bytes([0x1b, 0x74]))
    }
}

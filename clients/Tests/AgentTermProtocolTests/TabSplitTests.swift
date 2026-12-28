import XCTest

@testable import AgentTermProtocol

/// A project's tabs shown in up to three parts: SPLIT-2 to SPLIT-10 in
/// docs/TESTING.md.
final class TabSplitTests: XCTestCase {
    /// What each part shows. No tab is ever in two of them.
    private func shown(_ split: TabSplit, _ members: [String], file: StaticString = #filePath, line: UInt = #line) -> [SplitPart: String] {
        var all: [SplitPart: String] = [:]
        for part in split.parts(in: members) { all[part] = split.tab(in: part, members: members) }
        XCTAssertEqual(all.count, Set(all.values).count, "a tab in two parts: \(all)", file: file, line: line)
        return all
    }

    /// SPLIT-2 (#188): the left's tab shown in a part that was off leaves
    /// the left the first tab not on show; picked or not.
    func testTheLeftsTabMovedToAPartThatWasOffLeavesItAnother() {
        for initial in ["a", nil] as [String?] {
            var split = TabSplit(main: initial)
            XCTAssertTrue(split.show("a", in: .right, members: ["a", "b"]))
            XCTAssertEqual(shown(split, ["a", "b"]), [.main: "b", .right: "a"], "picked \(initial ?? "none")")
            XCTAssertEqual(split.focusedTab(members: ["a", "b"]), "a")
        }
        // Below, beside a right that is on: the left takes the third.
        var split = TabSplit(main: "a", right: "b")
        XCTAssertTrue(split.show("a", in: .below, members: ["a", "b", "c"]))
        XCTAssertEqual(shown(split, ["a", "b", "c"]), [.main: "c", .right: "b", .below: "a"])
    }

    /// SPLIT-3 (#188): with no tab free to take its place, the left's is not
    /// moved, and the caller says why.
    func testTheLeftsTabIsNotMovedWhenNoneCanTakeItsPlace() {
        var split = TabSplit(main: "a")
        XCTAssertFalse(split.show("a", in: .right, members: ["a"]))
        XCTAssertEqual(split, TabSplit(main: "a"))
        split = TabSplit(main: "a", right: "b")
        XCTAssertFalse(split.show("a", in: .below, members: ["a", "b"]))
        XCTAssertEqual(split, TabSplit(main: "a", right: "b"))
    }

    /// SPLIT-2 (#188): shown in a part that is on, the two change places;
    /// from below to a right that was off, below closes.
    func testATabMovedBetweenPartsNeverShowsTwice() {
        var split = TabSplit(main: "a", right: "b", below: "c")
        XCTAssertTrue(split.show("a", in: .right, members: ["a", "b", "c"]))
        XCTAssertEqual(shown(split, ["a", "b", "c"]), [.main: "b", .right: "a", .below: "c"])
        split = TabSplit(main: "a", below: "b")
        XCTAssertTrue(split.show("b", in: .right, members: ["a", "b"]))
        XCTAssertEqual(shown(split, ["a", "b"]), [.main: "a", .right: "b"])
    }

    /// SPLIT-8: a tab picked in the strip. On show, its part has the
    /// keyboard and nothing moves; not on show, it takes the place of the
    /// tab the keyboard was in.
    func testATabPickedIsShownWhereTheKeyboardIs() {
        let members = ["a", "b", "c", "d"]
        var split = TabSplit()
        split.place("b", members: members)
        XCTAssertEqual(shown(split, members), [.main: "b"])
        XCTAssertEqual(split.turnOn(.right, members: members, request: 1), .shown("a"))
        XCTAssertEqual(split.focusedPart(members: members), .right)
        XCTAssertEqual(shown(split, members), [.main: "b", .right: "a"])
        split.place("b", members: members)
        XCTAssertEqual(split.focusedPart(members: members), .main)
        XCTAssertEqual(shown(split, members), [.main: "b", .right: "a"])
        split.place("d", members: members)
        XCTAssertEqual(shown(split, members), [.main: "d", .right: "a"])
        split.focus(.right)
        split.place("c", members: members)
        XCTAssertEqual(shown(split, members), [.main: "d", .right: "c"])
        XCTAssertEqual(split.focusedTab(members: members), "c")
    }

    /// SPLIT-9: a part turned off gives the keyboard to the left; its tab
    /// is still one of the project's.
    func testAPartTurnedOffGivesTheKeyboardToTheLeft() {
        let members = ["a", "b"]
        var split = TabSplit(main: "a", right: "b")
        split.focus(.right)
        split.turnOff(.right)
        XCTAssertEqual(shown(split, members), [.main: "a"])
        XCTAssertEqual(split.focusedTab(members: members), "a")
        split.turnOff(.main)
        XCTAssertEqual(shown(split, members), [.main: "a"], "the left was turned off")
    }

    /// SPLIT-9: a tab ends. The left takes the one before it in the strip;
    /// a part whose tab ended closes, and the keyboard goes to the left.
    func testATabThatEndsClosesItsPart() {
        var split = TabSplit(main: "c")
        split.tidy(members: ["a", "b", "d"], next: "b")
        XCTAssertEqual(shown(split, ["a", "b", "d"]), [.main: "b"])
        split = TabSplit(main: "a", right: "b", below: "c")
        split.focus(.below)
        split.tidy(members: ["a", "b"], next: "b")
        XCTAssertEqual(shown(split, ["a", "b"]), [.main: "a", .right: "b"])
        XCTAssertEqual(split.focusedTab(members: ["a", "b"]), "a")
        // The one before it is on the right already: the first not on show.
        split = TabSplit(main: "c", right: "b")
        split.tidy(members: ["a", "b"], next: "b")
        XCTAssertEqual(shown(split, ["a", "b"]), [.main: "a", .right: "b"])
        // None left at all.
        split.tidy(members: [])
        XCTAssertNil(split.focusedTab(members: []))
    }

    /// SPLIT-2 (#188): the left's tab ended while every other one is on
    /// show: the right's moves to the left, rather than be in both.
    func testTheLeftTakesTheRightsTabWhenItsOwnEnded() {
        var split = TabSplit(main: "a", right: "b", below: "c")
        split.tidy(members: ["b", "c"], next: "b")
        XCTAssertEqual(shown(split, ["b", "c"]), [.main: "b", .below: "c"])
    }

    /// SPLIT-4 (#189): the right and then below turned on before the first
    /// new shell came: each gets the shell launched for it.
    func testEachPartWaitsForANewShellOfItsOwn() {
        var split = TabSplit(main: "a")
        XCTAssertEqual(split.turnOn(.right, members: ["a"], request: 1), .waiting)
        XCTAssertEqual(split.turnOn(.below, members: ["a"], request: 2), .waiting)
        XCTAssertTrue(split.launched(request: 1, shell: "b"))
        split.place("b", members: ["a", "b"])
        XCTAssertEqual(split.focusedPart(members: ["a", "b"]), .right)
        // The second comes without being put in front: the strip has it.
        XCTAssertTrue(split.launched(request: 2, shell: "c"))
        split.tidy(members: ["a", "b", "c"])
        XCTAssertEqual(shown(split, ["a", "b", "c"]), [.main: "a", .right: "b", .below: "c"])
        XCTAssertTrue(split.waits.isEmpty)
    }

    /// SPLIT-5 (#189): turned off, the launch refused, the connection gone,
    /// or its shell not in the project: the part waits no more.
    func testAPartStopsWaiting() {
        func waiting() -> TabSplit {
            var split = TabSplit(main: "a")
            XCTAssertEqual(split.turnOn(.right, members: ["a"], request: 1), .waiting)
            return split
        }
        var split = waiting()
        split.turnOff(.right)
        XCTAssertFalse(split.launched(request: 1, shell: "b"))
        split = waiting()
        split.stopWaiting(request: 1)
        XCTAssertFalse(split.launched(request: 1, shell: "b"))
        split = waiting()
        split.stopWaiting()
        XCTAssertFalse(split.launched(request: 1, shell: "b"))
        split = waiting()
        XCTAssertTrue(split.launched(request: 1, shell: "z"))
        split.tidy(members: ["a"])
        XCTAssertTrue(split.waits.isEmpty)
        XCTAssertEqual(shown(split, ["a"]), [.main: "a"])
    }

    /// SPLIT-6 (#189): a session started elsewhere while a part waits is
    /// not taken by it; the part takes the one whose request came back.
    func testAWaitingPartTakesOnlyTheShellLaunchedForIt() {
        var split = TabSplit(main: "a")
        XCTAssertEqual(split.turnOn(.right, members: ["a"], request: 7), .waiting)
        XCTAssertFalse(split.launched(request: 8, shell: "x"))
        split.tidy(members: ["a", "x"])
        XCTAssertEqual(shown(split, ["a", "x"]), [.main: "a"], "took a session launched for no part")
        XCTAssertEqual(split.waits.map(\.part), [.right])
        XCTAssertTrue(split.launched(request: 7, shell: "b"))
        split.place("b", members: ["a", "x", "b"])
        XCTAssertEqual(shown(split, ["a", "x", "b"]), [.main: "a", .right: "b"])
        XCTAssertTrue(split.waits.isEmpty)
    }

    /// SPLIT-7 (#189): the host's error for one part's launch ends that
    /// wait alone.
    func testTheErrorOfAnotherRequestDoesNotEndAWait() {
        var split = TabSplit(main: "a")
        _ = split.turnOn(.right, members: ["a"], request: 1)
        _ = split.turnOn(.below, members: ["a"], request: 2)
        split.stopWaiting(request: 2)
        split.stopWaiting(request: 9)
        XCTAssertEqual(split.waits.map(\.part), [.right])
        XCTAssertTrue(split.launched(request: 1, shell: "b"))
        split.tidy(members: ["a", "b", "c"])
        XCTAssertEqual(shown(split, ["a", "b", "c"]), [.main: "a", .right: "b"])
    }

    /// SPLIT-10: kept when the app quits, but for the parts that wait: the
    /// launch they wait for is over then.
    func testTheSplitSurvivesBeingSaved() throws {
        var split = TabSplit(main: "a", right: "b")
        split.focus(.right)
        split.setShares(across: 0.02, down: 0.7)
        let kept = split
        XCTAssertEqual(kept.across, 0.15)
        _ = split.turnOn(.below, members: ["a", "b"], request: 1)
        let restored = try JSONDecoder().decode(TabSplit.self, from: JSONEncoder().encode(split))
        XCTAssertEqual(restored, kept)
        XCTAssertEqual(restored.focusedTab(members: ["a", "b"]), "b")
    }
}

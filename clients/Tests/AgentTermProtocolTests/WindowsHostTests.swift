import XCTest

@testable import AgentTermProtocol

/// What the host on Windows (`clients/windows/host/PushCenter.cpp`) sends an iPhone through Apple: written in
/// C++, and read here by what the iPhone reads it with. clients/windows/tests/HookTests.cpp makes the same.
final class WindowsHostTests: XCTestCase {
    func testAStateHasTheSameDigest() {
        XCTAssertEqual(PushNotice.digest(.done(said: "Đã sửa a/b \"x\"\n")), "cfb40b5d58a00af923bf012e4d03d4ea")
        let question = PermissionChoice.question(command: "rm -rf build/")
        XCTAssertEqual(PushNotice.digest(.waitingForPermission(question)), "efaeea4c6ae0b557ac77f69579280dc3")
    }

    func testANoticeOpens() throws {
        let sealed =
            "CQkJCQkJCQkJCQkJXKfi+9KUpBOCWOl73MX2rLHCENxZi9ihH95kivcdZVjp1NXvwDxLfRqRnzQCXZv0CDz7tHDhxyIBTS21JXMJ/QUQ5iyzFcCBq5SoANrLvo4/jaR4ziX+xl/MN+87pTdARx669ud/9nQO4+R8CZMpU8JpaAvpt/TKNuDr2ylnd8Lm+yhfR841nSoG/vRLhH+VJO8BWMox5C17WIGDtxR2M9V3yIOS5YWtnn0="
        let notice = try PushSeal.open(sealed, identifier: PushNotice.identifier(mac: "mac-1", notice: 12), key: Data(repeating: 7, count: 32))
        XCTAssertEqual(notice.id, 12)
        XCTAssertEqual(notice.session, 3)
        XCTAssertEqual(notice.state, .done(said: "Done."))
        XCTAssertEqual(notice.stateDigest, PushNotice.digest(.done(said: "Done.")))
        XCTAssertEqual(notice.agentNotice?.name, "Fix the build")
    }
}

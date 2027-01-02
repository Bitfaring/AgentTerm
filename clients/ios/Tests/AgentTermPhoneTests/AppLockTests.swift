import XCTest

/// IOS-36: when the app is locked, and what opens it.
@MainActor
final class AppLockTests: XCTestCase {
    private final class Device {
        var isOn = false
        var missing: String?
        var outcome = AppLock.Outcome.opened
        var asked = 0
        var during: () -> Void = {}
    }
    private let device = Device()

    private func lock(on isOn: Bool) -> AppLock {
        device.isOn = isOn
        let device = device
        return AppLock(
            AppLock.Means(
                missing: { device.missing },
                ask: { _ in
                    device.asked += 1
                    device.during()
                    return device.outcome
                }, isOn: { device.isOn },
                keep: {
                    device.isOn = $0
                    return true
                }))
    }

    /// Lets the app come back, and what it asks be answered.
    private func comeBack(_ lock: AppLock) async {
        lock.cameBack()
        for _ in 0..<10 { await Task.yield() }
    }

    func testOffItNeverAsks() async {
        let lock = lock(on: false)
        lock.resigned()
        XCTAssertFalse(lock.hides)
        lock.left()
        await comeBack(lock)
        XCTAssertFalse(lock.hides)
        XCTAssertEqual(device.asked, 0)
    }

    func testItLocksWhenTheAppIsLeftAndHidesInTheSwitcher() async {
        let lock = lock(on: true)
        XCTAssertTrue(lock.isLocked, "the app starts open")
        await comeBack(lock)
        XCTAssertFalse(lock.hides)
        lock.resigned()
        XCTAssertTrue(lock.hides, "seen in the app switcher")
        XCTAssertFalse(lock.isLocked, "a look at Control Center asks for Face ID")
        await comeBack(lock)
        XCTAssertFalse(lock.hides)
        XCTAssertEqual(device.asked, 1)
        lock.left()
        XCTAssertTrue(lock.isLocked)
        await comeBack(lock)
        XCTAssertFalse(lock.isLocked)
        XCTAssertEqual(device.asked, 2)
    }

    func testRefusedItStaysLockedAndAsksOnlyWhenTold() async {
        let lock = lock(on: true)
        device.outcome = .refused("Too many attempts.")
        await comeBack(lock)
        await comeBack(lock)
        XCTAssertEqual(device.asked, 1, "the question comes back by itself")
        XCTAssertTrue(lock.hides)
        XCTAssertEqual(lock.problem, "Too many attempts.")
        device.outcome = .opened
        await lock.unlock()
        XCTAssertFalse(lock.hides)
        XCTAssertNil(lock.problem)
    }

    func testAnAnswerFromBeforeTheAppWasLeftDoesNotOpenIt() async {
        let lock = lock(on: true)
        device.during = { lock.left() }
        await lock.unlock()
        XCTAssertTrue(lock.isLocked)
    }

    func testWhatWaitsIsDoneOnceOpen() async {
        let lock = lock(on: true)
        var sent = 0
        lock.whenOpen { sent += 1 }
        XCTAssertEqual(sent, 0, "sent while it was locked")
        XCTAssertTrue(lock.holdsSomething)
        await lock.unlock()
        XCTAssertEqual(sent, 1)
        lock.whenOpen { sent += 1 }
        XCTAssertEqual(sent, 2)
    }

    func testTheSwitchAsksFirst() async {
        let lock = lock(on: false)
        device.outcome = .refused(nil)
        await lock.turn(true)
        XCTAssertFalse(lock.isOn)
        device.missing = "No passcode."
        await lock.turn(true)
        XCTAssertEqual(lock.problem, "No passcode.")
        (device.missing, device.outcome) = (nil, .opened)
        await lock.turn(true)
        XCTAssertTrue(lock.isOn && device.isOn)
        XCTAssertFalse(lock.isLocked, "turned on, it locks the user out at once")
        device.outcome = .refused(nil)
        await lock.turn(false)
        XCTAssertTrue(lock.isOn, "anyone can turn it off")
    }
}

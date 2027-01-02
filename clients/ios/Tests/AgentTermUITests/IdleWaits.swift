import ObjectiveC
import XCTest

/// Steps made while a menu of the app is open, without the minute XCUITest
/// would wait before and after each of them (#65).
///
/// XCUITest waits for the app to be idle around every step, for up to 60
/// seconds. A row of the sessions' list can be dragged and has a menu: for
/// as long as that menu is open, iOS keeps the app busy (the row is lifted,
/// ready to be dragged), and every step waits its whole minute, the press
/// that opens the menu and the touch that picks from it. Measured on
/// 2026-11-14 with Xcode's simulator "iPhone Air": 61 seconds each, and 2.5
/// with the row not draggable; where the drag is put, on the row or inside
/// it, with `onDrag` or `draggable`, makes no difference.
///
/// There is no public way to tell XCUITest not to wait. This replaces the
/// wait of the test runner's own process class while `skipped` runs, and
/// puts it back after. It is the test's doing only: nothing of the app
/// changes. Should a later Xcode name the wait otherwise, nothing is
/// replaced and the steps wait as before, which `isAvailable` tells.
enum IdleWaits {
    private static var skipping = false
    /// A wait for the app's animations took its whole minute: iOS counts one
    /// that is over as still running, with nothing drawn and no work done,
    /// until the app ends. Now and then the first keyboard after a launch
    /// does that (iOS 27.3, 2027-01-03). From then on the steps wait for the
    /// app alone and then for as long as iOS's own animations take, rather
    /// than a minute each.
    private static var animationsNeverEnd = false
    private static let wholeWait: TimeInterval = 45
    /// A sheet or the keyboard that comes up is where it stays within this,
    /// also with two simulators at work (0.6 was too short).
    private static let animation: TimeInterval = 1.5
    private static var installed = false
    /// The waits that were found to replace, by their names.
    private(set) static var found: [String] = []

    /// Whether the waits can be skipped with this Xcode.
    static var isAvailable: Bool {
        install()
        return !found.isEmpty
    }

    /// Runs steps without waiting for the app to be idle around them. What
    /// the steps are for has to be waited for by itself, with
    /// `waitForExistence` and the like.
    static func skipped<T>(_ steps: () throws -> T) rethrows -> T {
        install()
        skipping = true
        defer { skipping = false }
        return try steps()
    }

    /// Before the first step of a test.
    static func begin() {
        install()
        animationsNeverEnd = false
    }

    private static func timed(_ animations: Bool, _ wait: (Bool) -> Void) {
        guard !skipping else { return }
        let asks = animations && !animationsNeverEnd, began = Date()
        wait(asks)
        // Touched while it moves, a button is missed.
        if animations, !asks { Thread.sleep(forTimeInterval: animation) }
        guard asks, Date().timeIntervalSince(began) > wholeWait else { return }
        animationsNeverEnd = true
        NSLog("MEASURE idle: the animations were never over; not waited for from here on")
    }

    private static func install() {
        guard !installed else { return }
        installed = true
        guard let process = NSClassFromString("XCUIApplicationProcess") else { return }
        var count: UInt32 = 0
        guard let methods = class_copyMethodList(process, &count) else { return }
        defer { free(methods) }
        for index in 0..<Int(count) {
            let method = methods[index]
            let selector = method_getName(method)
            let name = NSStringFromSelector(selector)
            guard name.hasPrefix("waitForQuiescenceIncludingAnimationsIdle:") else { continue }
            // Only a wait that answers nothing, taking one or two yes-or-no's.
            var returns = [CChar](repeating: 0, count: 8)
            method_getReturnType(method, &returns, returns.count)
            guard String(cString: returns) == "v" else { continue }
            let original = method_getImplementation(method)
            switch method_getNumberOfArguments(method) {
            case 3:
                typealias Wait = @convention(c) (AnyObject, Selector, Bool) -> Void
                let wait = unsafeBitCast(original, to: Wait.self)
                let block: @convention(block) (AnyObject, Bool) -> Void = { process, animations in
                    timed(animations) { wait(process, selector, $0) }
                }
                method_setImplementation(method, imp_implementationWithBlock(block))
            case 4:
                typealias Wait = @convention(c) (AnyObject, Selector, Bool, Bool) -> Void
                let wait = unsafeBitCast(original, to: Wait.self)
                let block: @convention(block) (AnyObject, Bool, Bool) -> Void = { process, animations, before in
                    timed(animations) { wait(process, selector, $0, before) }
                }
                method_setImplementation(method, imp_implementationWithBlock(block))
            default:
                continue
            }
            found.append(name)
        }
    }
}

extension XCTestCase {
    /// Answers iOS's question whether the app may notify, which it asks
    /// once it is paired (#66), when it is asked: the simulator's keychain,
    /// and with it the answer, may have been reset.
    func allowNotifications(timeout: TimeInterval = 15) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: timeout) { allow.tap() }
    }

    /// The first screen asks whether the app may notify (#180), on a
    /// simulator where iOS was not asked yet: allowed, and iOS answered.
    func passNotificationAsk(_ app: XCUIApplication) {
        let allow = app.buttons["notifications-allow"]
        guard allow.waitForExistence(timeout: 4) else { return }
        allow.tap()
        allowNotifications(timeout: 5)
    }
}

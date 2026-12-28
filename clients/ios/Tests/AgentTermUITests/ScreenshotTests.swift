import XCTest

/// Takes the iPhone app's pictures for the App Store and the product page.
/// `scripts/test/screenshots.sh` starts a host with a demo project, stand-in
/// agents and sessions already arranged, and passes its pairing link in.
final class ScreenshotTests: XCTestCase {
    private let environment = ProcessInfo.processInfo.environment

    /// The screen, once no notification covers a part of it.
    private func capture(_ name: String) throws {
        let banner = HomeScreenWidgets.springboard.descendants(matching: .any)["NotificationShortLookView"].firstMatch
        XCTAssertTrue(banner.waitForNonExistence(timeout: 30), "a notification stays on the screen")
        sleep(1)
        let directory = try XCTUnwrap(environment["AGENTTERM_SHOT_DIR"])
        let screenshot = XCUIScreen.main.screenshot()
        let picture = isDuo ? try XCTUnwrap(asTheStoreTakesIt(screenshot.image)) : screenshot.pngRepresentation
        try picture.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }

    private var isDuo: Bool { environment["AGENTTERM_HINGE"] != nil }

    /// The iPhone Duo's inner screen on its side, 2853 x 2007 and with no
    /// alpha channel: XCTest gives it upright and a pixel short, for which
    /// the first row and column are there twice.
    private func asTheStoreTakesIt(_ image: UIImage) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let full = CGRect(x: 0, y: 0, width: 2853, height: 2007)
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let drawn = UIGraphicsImageRenderer(size: full.size, format: format).image { _ in
            for corner in [CGPoint.zero, CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1)] {
                image.draw(in: CGRect(origin: corner, size: size))
            }
        }
        guard let pixels = drawn.cgImage,
            let opaque = CGContext(
                data: nil, width: Int(full.width), height: Int(full.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        opaque.draw(pixels, in: full)
        return opaque.makeImage().flatMap { UIImage(cgImage: $0).pngData() }
    }

    func testThePictures() throws {
        try XCTSkipUnless(environment["AGENTTERM_SCREENSHOTS"] != nil, "run this test through scripts/test/screenshots.sh")
        let link = try XCTUnwrap(environment["AGENTTERM_PAIR_URL"])
        let app = XCUIApplication()
        app.launchEnvironment["AGENTTERM_PICTURED"] = "1"
        app.launchEnvironment["AGENTTERM_PRO"] = "1"
        if isDuo {
            // Opened flat, for its inner screen. By name: `XCUIDevice.hinge`
            // is of Xcode 27.1, and CI builds this with 27.0.
            let device = XCUIDevice.shared
            XCTAssertTrue(device.responds(to: Selector(("hinge"))), "this Xcode knows no hinge")
            let hinge = try XCTUnwrap(device.value(forKey: "hinge") as? NSObject, "not an iPhone Duo")
            hinge.setValue(Double.pi, forKey: "angle")
            sleep(2)
        }
        app.launch()
        passNotificationAsk(app)
        let enterLink = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Enter a pairing link'")).firstMatch
        XCTAssertTrue(enterLink.waitForExistence(timeout: 10))
        app.openPairingLink(try XCTUnwrap(URL(string: link)))
        allowNotifications()

        // The folders and their sessions, pinned and grouped.
        let pinned = app.staticTexts["Fix the flaky parser tests"].firstMatch
        XCTAssertTrue(pinned.waitForExistence(timeout: 30), "the demo sessions are not listed")
        sleep(2)
        try capture("01-sessions")

        // An agent's session, sized to the phone, with the keyboard up.
        pinned.tap()
        let compose = app.descendants(matching: .any)["compose"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 15))
        // The model, then its thinking level (#130).
        let band = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Fable 5.2")).firstMatch
        XCTAssertTrue(band.waitForExistence(timeout: 60), "the session shows no usage")
        sleep(3)
        // On its side the keyboard leaves the terminal hardly a row.
        if !isDuo { compose.tap() }
        // The keyboard leaves the terminal fewer rows, and the agent draws
        // its screen again for them.
        sleep(7)
        try capture("02-terminal")
        if app.buttons["hide-keyboard"].firstMatch.exists { app.buttons["hide-keyboard"].firstMatch.tap() }
        sleep(1)

        // What is left of the context and the limits.
        band.tap()
        XCTAssertTrue(app.staticTexts["Context"].firstMatch.waitForExistence(timeout: 10), "the usage sheet did not open")
        sleep(1)
        try capture("03-usage")
        // The iPhone Duo's end here: its watch's follow, not its widgets.
        if isDuo { return }
        app.swipeDown(velocity: .fast)
        sleep(1)
        if app.staticTexts["THIS SESSION"].exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap() }
        app.navigationBars.buttons.firstMatch.tap()

        // The iPad's home screen has other apps' widgets and icons, which
        // are not taken off for a picture.
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }

        // Both widgets, on the home screen's first page: the second has the
        // icon of the app that runs these tests. The small ones as well: a
        // page they fill has no room left for the map of where one is.
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(1)
        XCUIDevice.shared.press(.home)
        sleep(1)
        HomeScreenWidgets.add("Usage Limits")
        HomeScreenWidgets.add("Agents")
        HomeScreenWidgets.add("Usage Limits", isWide: true)
        HomeScreenWidgets.add("Agents", isWide: true)
        XCTAssertTrue(HomeScreenWidgets.naming("MacBook Pro").waitForExistence(timeout: 15), "the widget does not name the Mac")
        sleep(3)
        try capture("04-widgets")
    }
}

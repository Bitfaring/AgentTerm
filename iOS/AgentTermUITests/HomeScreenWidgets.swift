import XCTest

/// AgentTerm's widgets, put on the home screen as a person does it: from
/// the gallery, found by the app's name.
enum HomeScreenWidgets {
    static let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    /// Adds one to the page of the home screen that shows. `isWide` takes
    /// the medium one, which the gallery has after the small one.
    static func add(_ name: String, isWide: Bool = false, inGallery: (() -> Void)? = nil) {
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).press(forDuration: 2)
        let edit = springboard.buttons["Edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 10), "the home screen is not being edited")
        edit.tap()
        springboard.buttons["Add Widget"].firstMatch.tap()
        let search = springboard.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "no gallery of widgets")
        search.tap()
        search.typeText("AgentTerm")
        let found = springboard.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'AgentTerm'"))
            .matching(NSPredicate(format: "elementType == %d OR elementType == %d", XCUIElement.ElementType.cell.rawValue, XCUIElement.ElementType.button.rawValue)).firstMatch
        XCTAssertTrue(found.waitForExistence(timeout: 10), "AgentTerm has no widgets in the gallery")
        found.tap()
        let title = springboard.staticTexts[name].firstMatch
        for _ in 0..<8 where !(title.waitForExistence(timeout: 1) && title.isHittable) { nextInGallery() }
        XCTAssertTrue(title.isHittable, "no \(name) widget")
        if isWide {
            nextInGallery()
            sleep(1)
        }
        inGallery?()
        springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Add Widget'")).firstMatch.tap()
        let done = springboard.buttons["Done"].firstMatch
        if done.waitForExistence(timeout: 5) { done.tap() }
    }

    /// To the gallery's next widget, from right of its middle: on the iPad
    /// the left of it is the list of apps, where a swipe turns nothing.
    private static func nextInGallery() {
        let from = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)), withVelocity: .fast, thenHoldForDuration: 0)
    }

    /// The first on the home screen that names a Mac.
    static func naming(_ mac: String) -> XCUIElement {
        springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", mac)).firstMatch
    }
}

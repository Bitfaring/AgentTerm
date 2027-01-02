import XCTest

@testable import AgentTermProtocol

final class ProPlanTests: XCTestCase {
    /// PRO-1: two computers are free, one paired already can be paired
    /// again, and only a third takes Pro.
    func testWhichMacsCanBePaired() {
        XCTAssertEqual(ProPlan.freeComputers, 2)
        XCTAssertTrue(ProPlan.mayPair("Studio", with: [], isPro: false))
        XCTAssertTrue(ProPlan.mayPair("Studio", with: ["Studio"], isPro: false))
        XCTAssertTrue(ProPlan.mayPair("Mini", with: ["Studio"], isPro: false))
        XCTAssertTrue(ProPlan.mayPair("Mini", with: ["Studio", "Mini"], isPro: false))
        XCTAssertFalse(ProPlan.mayPair("Air", with: ["Studio", "Mini"], isPro: false))
        XCTAssertTrue(ProPlan.mayPair("Air", with: ["Studio", "Mini"], isPro: true))
        // Three from while Pro was on: all stay, a fourth takes it.
        XCTAssertTrue(ProPlan.mayPair("Air", with: ["Studio", "Mini", "Air"], isPro: false))
        XCTAssertFalse(ProPlan.mayPair("PC", with: ["Studio", "Mini", "Air"], isPro: false))
    }

    /// PRO-1: the names the App Store knows the products by, which can never
    /// be changed once made.
    func testTheProducts() {
        XCTAssertEqual(ProPlan.Offer.allCases.map(\.productID), ["com.manhpham.agentterm.pro.yearly", "com.manhpham.agentterm.pro.monthly", "com.manhpham.agentterm.pro.lifetime"])
        for offer in ProPlan.Offer.allCases { XCTAssertEqual(ProPlan.Offer(productID: offer.productID), offer) }
        XCTAssertNil(ProPlan.Offer(productID: "com.manhpham.agentterm.pro.weekly"))
    }

    /// PRO-5: only what changes something is sold to one who has Pro.
    func testWhatAPlanCanChangeTo() {
        func others(_ holding: ProPlan.Holding) -> [ProPlan.Offer] { ProPlan.Offer.allCases.filter(holding.canBuy) }
        XCTAssertEqual(others(.init()), [.yearly, .monthly, .lifetime])
        XCTAssertEqual(others(.init(subscription: .yearly, renewal: .goesOn(.yearly))), [.monthly, .lifetime])
        XCTAssertEqual(others(.init(subscription: .yearly, renewal: .goesOn(.monthly))), [.lifetime])
        XCTAssertEqual(others(.init(subscription: .monthly, renewal: .stops)), [.yearly, .lifetime])
        XCTAssertEqual(others(.init(hasLifetime: true)), [])
        XCTAssertEqual(others(.init(hasLifetime: true, subscription: .yearly, renewal: .goesOn(.yearly))), [])
    }

    /// PRO-5: the plan it has and what becomes of it, in words.
    func testWhatIsSaidOfThePlan() {
        func said(_ holding: ProPlan.Holding) -> String? { holding.status { _ in "Jan 3" } }
        let day = Date(timeIntervalSince1970: 0)
        XCTAssertNil(said(.init()))
        XCTAssertEqual(said(.init(subscription: .yearly, renewal: .goesOn(.yearly), until: day)), "You have Yearly. It renews on Jan 3.")
        XCTAssertEqual(said(.init(subscription: .yearly, renewal: .goesOn(.monthly), until: day)), "You have Yearly until Jan 3, then Monthly.")
        XCTAssertEqual(said(.init(subscription: .monthly, renewal: .stops, until: day)), "You have Monthly until Jan 3. It was cancelled and does not renew.")
        XCTAssertEqual(said(.init(subscription: .monthly, until: day)), "You have Monthly, paid until Jan 3.")
        let lifetime = "You have Lifetime: paid once, with nothing to renew."
        XCTAssertEqual(said(.init(hasLifetime: true)), lifetime)
        XCTAssertEqual(said(.init(hasLifetime: true, subscription: .yearly, renewal: .stops, until: day)), lifetime)
        XCTAssertEqual(
            said(.init(hasLifetime: true, subscription: .yearly, renewal: .goesOn(.yearly), until: day)),
            "You have Lifetime, and your Yearly subscription is still there. Cancel it under Manage Subscription, or you go on paying for it.")
    }
}

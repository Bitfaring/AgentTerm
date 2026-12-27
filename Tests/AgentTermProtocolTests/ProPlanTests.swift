import XCTest

@testable import AgentTermProtocol

final class ProPlanTests: XCTestCase {
    /// PRO-1: the first Mac is free, one paired already can be paired again,
    /// and only another one takes Pro.
    func testWhichMacsCanBePaired() {
        XCTAssertTrue(ProPlan.mayPair("Studio", with: [], isPro: false))
        XCTAssertTrue(ProPlan.mayPair("Studio", with: ["Studio"], isPro: false))
        XCTAssertFalse(ProPlan.mayPair("Mini", with: ["Studio"], isPro: false))
        XCTAssertTrue(ProPlan.mayPair("Mini", with: ["Studio"], isPro: true))
        // Two from before Pro: both stay, a third takes it.
        XCTAssertTrue(ProPlan.mayPair("Mini", with: ["Studio", "Mini"], isPro: false))
        XCTAssertFalse(ProPlan.mayPair("Air", with: ["Studio", "Mini"], isPro: false))
    }

    /// PRO-1: the names the App Store knows the products by, which can never
    /// be changed once made.
    func testTheProducts() {
        XCTAssertEqual(ProPlan.Offer.allCases.map(\.productID), ["com.manhpham.agentterm.pro.yearly", "com.manhpham.agentterm.pro.monthly", "com.manhpham.agentterm.pro.lifetime"])
    }
}

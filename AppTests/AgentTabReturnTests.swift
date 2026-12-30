@testable import Couli
import XCTest

final class AgentTabReturnTests: XCTestCase {
    func testEntryDisappearingReturnsOnceAfterPresentedPageCloses() {
        var history = AgentTabReturn()
        XCTAssertNil(history.observe(tab: .me, available: true, covered: false))
        XCTAssertNil(history.observe(tab: .agent, available: true, covered: false))
        XCTAssertNil(history.observe(tab: .agent, available: false, covered: true))
        XCTAssertEqual(history.observe(tab: .agent, available: false, covered: false), .me)
        XCTAssertNil(history.observe(tab: .agent, available: false, covered: false))
    }

    func testDeepLinkAndChangedSelectionDoNotGetRedirected() {
        var history = AgentTabReturn()
        XCTAssertNil(history.observe(tab: .agent, available: false, covered: false))
        XCTAssertNil(history.observe(tab: .agent, available: true, covered: true))
        XCTAssertNil(history.observe(tab: .agent, available: false, covered: true))
        XCTAssertNil(history.observe(tab: .orders, available: false, covered: false))
        XCTAssertNil(history.observe(tab: .agent, available: false, covered: false))
    }
}

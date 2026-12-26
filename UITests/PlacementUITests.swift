import XCTest

@MainActor
final class PlacementUITests: XCTestCase, TradeUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    private func me(_ mode: String) -> XCUIApplication {
        let app = launch(["-CouliStartTab", "me", "-CouliFakePlacements", mode])
        XCTAssertTrue(element(app, "me.nickname").waitForExistence(timeout: 12))
        return app
    }

    private func scrollToMore(_ app: XCUIApplication, _ key: String) -> XCUIElement {
        let cell = element(app, key)
        for _ in 0..<4 where !cell.isHittable {
            element(app, "me.scroll").swipeUp()
        }
        XCTAssertTrue(cell.isHittable, app.debugDescription)
        return cell
    }

    func testServicesPreserveFixedGroupsAndDropForbiddenTargets() {
        let app = me("services")
        XCTAssertTrue(element(app, "me.grid.orders").exists)
        let first = element(app, "me.grid.remote.0")
        XCTAssertTrue(first.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(first.label.contains("签到说明"))
        XCTAssertTrue(first.label.contains("有新内容"))
        for index in 2...4 {
            XCTAssertFalse(element(app, "me.grid.remote.\(index)").exists)
        }
        let search = scrollToMore(app, "me.grid.remote.5")
        XCTAssertTrue(element(app, "me.grid.remote.1").label.contains("新"))
        XCTAssertTrue(element(app, "me.settings").exists)
        save(app, "placement-services")
        search.tap()
        XCTAssertTrue(app.textFields["search.field"].waitForExistence(timeout: 8), app.debugDescription)
    }

    func testMissingServicesUseOriginalGrid() {
        let app = me("empty")
        _ = scrollToMore(app, "me.grid.help")
        XCTAssertTrue(element(app, "me.grid.cs").exists)
        XCTAssertFalse(element(app, "me.grid.remote.0").exists)
        save(app, "placement-default")
    }

    func testExpiryRemovesServiceAndBadgeWithoutPull() {
        let app = me("expiry")
        let item = element(app, "me.grid.remote.0")
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        let help = scrollToMore(app, "me.grid.remote.1")
        XCTAssertTrue(help.label.contains("新"))
        XCTAssertTrue(UIWait.until("保留帮助中心，同时撤下到期格子和徽标", ceiling: 19) {
            !item.exists && help.label == "帮助中心"
        })
        save(app, "placement-expired")
    }

    func testBannerDisappearsAtExpiryWithoutChangingOrganicResults() {
        let app = launch(["-CouliFakePlacements", "expiry"])
        search(app, "tea")
        let first = element(app, "search.card.0")
        let original = first.label
        let banner = element(app, "search.placement.banner.0")
        XCTAssertTrue(banner.waitForExistence(timeout: 7), app.debugDescription)
        XCTAssertTrue(banner.label.contains("推广"))
        XCTAssertLessThanOrEqual(banner.frame.maxY, first.frame.minY + 1)
        save(app, "placement-banner")
        XCTAssertTrue(UIWait.until("置顶位到期自动消失", ceiling: 19) { !banner.exists })
        XCTAssertEqual(first.label, original)
        save(app, "placement-organic")
    }

    func testPinnedProductsNarrowScreenRetainsDisclosure() {
        let app = launch(["-CouliFakePlacements", "products", "-CouliDebugLayoutWidth", "320",
                          "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        search(app, "tea")
        let first = element(app, "home.product.scroll.0")
        XCTAssertTrue(first.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(first.label.contains("推广"), first.label)
        save(app, "placement-narrow")
        let row = element(app, "search.placement.products")
        row.swipeLeft()
        let last = element(app, "home.product.scroll.2")
        XCTAssertTrue(last.waitForExistence(timeout: 6))
        XCTAssertTrue(last.label.contains("预估返"), last.label)
        save(app, "placement-narrow-next")
        reveal(app, last, relativeY: 0.98)
        XCTAssertLessThanOrEqual(last.frame.maxY, row.frame.maxY + 1)
        XCTAssertLessThanOrEqual(last.frame.maxY, element(app, "search.disclaimerFooter").frame.minY + 1)
        save(app, "placement-narrow-price")
    }

    func testPinnedProductOpensDetailSeparateFromSearchResults() {
        let app = launch(["-CouliFakePlacements", "products"])
        search(app, "tea")
        let first = element(app, "search.card.0")
        let row = element(app, "search.placement.products")
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(element(app, "search.placement.more").exists)
        XCTAssertLessThanOrEqual(row.frame.maxY, first.frame.minY + 1)
        let card = element(app, "home.product.scroll.0")
        XCTAssertTrue(card.exists, app.debugDescription)
        XCTAssertTrue(card.label.contains("推广"), card.label)
        save(app, "placement-products")
        card.tap()
        XCTAssertTrue(element(app, "product.buy").waitForExistence(timeout: 10), app.debugDescription)
    }
}

import XCTest

extension XCUIApplication {
    /// #24 test-change：系统返回可能朗读上一级标题，要求命中商品详情栏内唯一的返回键。
    var productBack: XCUIElement {
        let bar = navigationBars["商品详情"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 6), "商品详情应提供系统返回")
        XCTAssertEqual(bar.buttons.count, 1, "商品详情导航栏只提供一个返回按钮")
        return bar.buttons.firstMatch
    }

    func swipeFromLeadingEdge() {
        let start = coordinate(withNormalizedOffset: CGVector(dx: 0.003, dy: 0.48))
        let end = coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.48))
        start.press(forDuration: 0.07, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }
}

extension SearchSmokeTests {
    // #24 test-change：同一搜索会话连续两次进详情。首轮侧滑，次轮系统返回，检验会话和有效筛选。
    func testProductSystemBackKeepsQueryPlatformAndCoupon() {
        let app = launch()
        defer { app.terminate() }
        search(app, "milk")
        let coupon = element(app, "search.filter.coupon")
        let card = element(app, "search.card.0")
        SegmentedTab.searchPlatform(app, "jd").tap()
        UIWait.until("切换京东后可加筛选条件") {
            SegmentedTab.searchPlatformSelected(app, "jd") && coupon.isHittable && card.isHittable
        }
        coupon.tap()
        UIWait.until("有券筛选已生效") { coupon.value as? String == "1" && card.isHittable }
        for swipe in [true, false] {
            card.tapCardBody()
            XCTAssertTrue(element(app, "product.buy").waitForExistence(timeout: 10))
            let back = app.productBack
            XCTAssertTrue(back.isHittable)
            if swipe {
                save(app, "Product-system-navigation")
                app.swipeFromLeadingEdge()
            } else {
                back.tap()
            }
            XCTAssertTrue(card.waitForExistence(timeout: 10))
            XCTAssertFalse(app.navigationBars["商品详情"].firstMatch.exists)
            XCTAssertTrue(SegmentedTab.searchPlatformSelected(app, "jd"))
            XCTAssertEqual(coupon.value as? String, "1")
            XCTAssertEqual(app.textFields["search.field"].value as? String, "milk")
            XCTAssertTrue(card.isHittable)
        }
    }

    func testProductFeedbackAndShopClearFixedPurchaseBar() {
        let app = launch()
        defer { app.terminate() }
        search(app, "milk")
        openCard(app, 0)
        let buy = element(app, "product.buy")
        let feedback = element(app, "product.feedback")
        let shop = element(app, "product.shop")
        XCTAssertTrue(buy.waitForExistence(timeout: 10))
        XCTAssertTrue(feedback.waitForExistence(timeout: 5))
        app.swipeUp()
        UIWait.until("显示店铺及反馈入口，未被底栏盖住") {
            shop.exists && feedback.isHittable && feedback.frame.maxY <= buy.frame.minY
        }
        XCTAssertLessThanOrEqual(shop.frame.maxY, feedback.frame.minY)
        XCTAssertGreaterThanOrEqual(shop.frame.minY, app.navigationBars["商品详情"].frame.maxY)
        XCTAssertFalse(shop.label.isEmpty)
        XCTAssertFalse(feedback.label.isEmpty)
        XCTAssertTrue(buy.isHittable)
        save(app, "Product-feedback-visible")
        feedback.tap()
        XCTAssertTrue(element(app, "feedback.submit").waitForExistence(timeout: 6))
    }
}

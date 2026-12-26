import XCTest

extension SearchSmokeTests {
    func testPresetManualEditDiscardAndCouponTogether() {
        let app = launch()
        defer { app.terminate() }
        search(app, "milk")
        let price = element(app, "search.filter.price")
        let coupon = element(app, "search.filter.coupon")
        XCTAssertEqual(coupon.value as? String, "0")
        coupon.tap()
        UIWait.until("有券条件已生效") { coupon.value as? String == "1" && price.isHittable }
        save(app, "filters-coupon")
        price.tap()
        let range = element(app, "search.price.preset.20_50")
        XCTAssertTrue(range.waitForExistence(timeout: 5), app.debugDescription)
        let lower = app.textFields["search.price.min"]
        let upper = app.textFields["search.price.max"]
        XCTAssertEqual(lower.label, "价格下限")
        XCTAssertEqual(upper.label, "价格上限")
        range.tap()
        XCTAssertTrue(range.isSelected)
        XCTAssertEqual(lower.value as? String, "20")
        XCTAssertEqual(upper.value as? String, "50")
        save(app, "filters-preset")
        lower.tap()
        lower.typeText("1")
        XCTAssertFalse(range.isSelected)
        element(app, "search.price.confirm").tap()
        let error = element(app, "search.price.invalid")
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertEqual(error.label, "价格下限不能高于价格上限")
        XCTAssertEqual(lower.value as? String, "201")
        save(app, "filters-reversed")
        element(app, "search.price.preset.under_20").tap()
        XCTAssertFalse(error.exists)
        element(app, "search.price.confirm").tap()
        UIWait.until("只限制价格上限") { price.exists && price.label.contains("20 以下") }
        XCTAssertTrue(price.isSelected)
        XCTAssertEqual(coupon.value as? String, "1")
        save(app, "filters-result")
        checkCloseDiscardsDraft(app, price: price)
    }

    private func checkCloseDiscardsDraft(_ app: XCUIApplication, price: XCUIElement) {
        price.tap()
        let above = element(app, "search.price.preset.over_100")
        XCTAssertTrue(above.waitForExistence(timeout: 5))
        above.tap()
        XCTAssertTrue(above.isSelected)
        app.buttons["关闭"].firstMatch.tap()
        XCTAssertTrue(price.waitForExistence(timeout: 5))
        XCTAssertTrue(price.label.contains("20 以下"))
        price.tap()
        let below = element(app, "search.price.preset.under_20")
        XCTAssertTrue(below.waitForExistence(timeout: 5))
        XCTAssertTrue(below.isSelected)
        XCTAssertFalse(above.isSelected)
        XCTAssertEqual(app.textFields["search.price.max"].value as? String, "20")
        element(app, "search.price.reset").tap()
        XCTAssertFalse(below.isSelected)
        element(app, "search.price.confirm").tap()
        UIWait.until("价格重置后不再标为已选") { price.exists && price.label == "价格" && !price.isSelected }
    }

    func testPriceRangeAtLargeTextAndUpperBoundError() {
        let app = launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        defer { app.terminate() }
        search(app, "milk")
        let price = element(app, "search.filter.price")
        XCTAssertTrue(price.isHittable)
        save(app, "filters-large-list")
        price.tap()
        let lower = app.textFields["search.price.min"]
        XCTAssertTrue(lower.waitForExistence(timeout: 5))
        save(app, "filters-large-sheet")
        for _ in 0..<3 where !lower.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(lower.isHittable, app.debugDescription)
        lower.tap()
        lower.typeText("100001")
        let apply = element(app, "search.price.confirm")
        XCTAssertTrue(apply.isHittable)
        apply.tap()
        let error = element(app, "search.price.invalid")
        XCTAssertTrue(error.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(error.label, "请输入 0.01 到 100000 之间的金额")
        XCTAssertEqual(lower.value as? String, "100001")
        save(app, "filters-large-amount")
    }
}

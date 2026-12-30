import XCTest

extension SearchSmokeTests {
    func testDisclaimerUsesSelectedCardAndCanCloseWithoutLeavingResults() {
        let app = launch()
        search(app, "milk")
        let field = app.searchFields.firstMatch
        let body = app.staticTexts["search.disclaimer.body"].firstMatch
        let bar = app.navigationBars["价格与返利说明"].firstMatch
        for (index, prefix) in ["券后价按单件计算", "价格按单件计算"].enumerated() {
            let card = element(app, "search.card.\(index)")
            let info = card.buttons["价格与返利说明"].firstMatch
            reveal(app, info, firstCard: index == 0)
            let position = info.frame.minY
            info.tap()
            XCTAssertTrue(bar.waitForExistence(timeout: 5))
            XCTAssertTrue(body.waitForExistence(timeout: 5))
            XCTAssertTrue(body.label.hasPrefix(prefix), body.label)
            XCTAssertTrue(body.label.contains("以结算为准"))
            XCTAssertTrue(bar.buttons["search.disclaimer.close"].firstMatch.isHittable)
            let done = app.buttons["search.disclaimer.ok"].firstMatch
            XCTAssertTrue(done.isHittable)
            XCTAssertEqual(done.label, "知道了")
            XCTAssertFalse(field.exists && field.isHittable)
            save(app, "Search-basis-\(index)")
            if index == 0 {
                let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96))
                start.press(forDuration: 0.12, thenDragTo: bottom, withVelocity: .fast, thenHoldForDuration: 0)
            } else {
                done.tap()
            }
            UIWait.until("关闭单卡说明回到同一结果") { !body.exists && info.isHittable }
            XCTAssertEqual(info.frame.minY, position, accuracy: 2)
            XCTAssertEqual(field.value as? String, "milk")
            XCTAssertFalse(element(app, "product.header").exists)
        }
    }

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
        XCTAssertEqual(lower.value as? String, "201")
        XCTAssertFalse(range.isSelected)
        save(app, "filters-preset-edited")
        let apply = element(app, "search.price.confirm")
        XCTAssertLessThanOrEqual(apply.frame.maxY, element(app, "input.keyboard.done").frame.minY)
        apply.tap()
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

    func testPriceDoneKeepsDraftAndDragDismissesWithoutApplying() {
        let app = launch()
        defer { app.terminate() }
        search(app, "milk")
        let price = element(app, "search.filter.price")
        price.tap()
        let lower = app.textFields["search.price.min"]
        XCTAssertTrue(lower.waitForExistence(timeout: 6))
        lower.tap()
        guard app.keyboards.firstMatch.waitForExistence(timeout: 6) else {
            return XCTFail("价格下限没有聚焦")
        }
        lower.typeText("0.01")
        XCTAssertEqual(lower.value as? String, "0.01")
        lower.typeText("7")
        XCTAssertEqual(lower.value as? String, "0.01", "超过两位小数不应改动金额")
        let done = app.buttons["input.keyboard.done"]
        XCTAssertTrue(done.isHittable)
        done.tap()
        UIWait.until("完成只收键盘") { !app.keyboards.firstMatch.exists && !done.exists }
        XCTAssertEqual(lower.value as? String, "0.01")
        save(app, "filters-draft")
        let bar = app.navigationBars["价格"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        // 从导航栏拖到屏底。直接对导航栏 swipeDown 在紧凑栏上只有几十点，不足以触发系统下滑关闭。
        let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96))
        start.press(forDuration: 0.12, thenDragTo: bottom, withVelocity: .fast, thenHoldForDuration: 0)
        UIWait.until("下滑取消面板", ceiling: 6) { !lower.exists && price.isHittable }
        XCTAssertFalse(price.isSelected)
        price.tap()
        XCTAssertTrue(lower.waitForExistence(timeout: 5))
        XCTAssertNotEqual(lower.value as? String, "0.01")
        // #24 test-change：搜索栏同样有关闭按钮，只验价格半屏的原生关闭键。
        XCTAssertTrue(bar.buttons["关闭"].firstMatch.isHittable)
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
        guard app.keyboards.firstMatch.waitForExistence(timeout: 6) else {
            return XCTFail("大字下点价格下限后键盘未显示")
        }
        lower.typeText("100001")
        let done = element(app, "input.keyboard.done")
        XCTAssertTrue(done.waitForExistence(timeout: 4))
        XCTAssertEqual(lower.value as? String, "100001")
        save(app, "filters-large-typing")
        let apply = element(app, "search.price.confirm")
        XCTAssertTrue(apply.isHittable)
        XCTAssertLessThanOrEqual(apply.frame.maxY, done.frame.minY, "完成栏不应遮挡确认键")
        apply.tap()
        let error = element(app, "search.price.invalid")
        XCTAssertTrue(error.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(error.label, "请输入 0.01 到 100000 之间的金额")
        XCTAssertEqual(lower.value as? String, "100001")
        save(app, "filters-large-amount")
    }
}

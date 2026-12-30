import XCTest

@MainActor
final class ProductTrendPurchaseUITests: XCTestCase, ProductVisualUITest {
    func testTrendSelectionSurvivesFoldingAndStopsAtBothEnds() throws {
        let history: [String: Any] = [
            "status": "ok", "start_date": "2026-12-30", "window_days": 30, "source_key": "price_trend.source",
            "mode_price_fen": 3600,
            "points": [
                ["date": "2026-12-30", "final_price_fen": 3600],
                ["date": "2027-01-01", "final_price_fen": 4500],
            ],
        ]
        let app = try launchProduct(visualCard("tb_coupon_range"), priceTrend: history)
        let toggle = node(app, "product.priceTrend.toggle")
        if !toggle.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertFalse(node(app, "product.priceTrend.chart").exists)
        toggle.tap()
        let selected = node(app, "product.priceTrend.selection")
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        let previous = node(app, "product.priceTrend.previous")
        let next = node(app, "product.priceTrend.next")
        if !previous.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(selected.label.contains("45 元"))
        XCTAssertFalse(next.isEnabled)
        XCTAssertGreaterThanOrEqual(previous.frame.width, 44)
        XCTAssertGreaterThanOrEqual(previous.frame.height, 44)
        previous.tap()
        XCTAssertTrue(selected.label.contains("36 元"))
        XCTAssertFalse(previous.isEnabled)
        XCTAssertTrue(next.isEnabled)
        toggle.tap()
        XCTAssertFalse(selected.waitForExistence(timeout: 0.5))
        toggle.tap()
        XCTAssertTrue(selected.waitForExistence(timeout: 3))
        XCTAssertTrue(selected.label.contains("36 元"))
        next.tap()
        XCTAssertTrue(selected.label.contains("45 元"))
    }

    func testClosingAuthorizationAllowsCancellingWithoutBuying() throws {
        let card = try visualCard("tb_coupon_range", overrides: ["link_id": "t-auth"])
        let app = try launchProduct(card)
        let buy = node(app, "product.buy")
        buy.tap()
        let sheet = node(app, "purchase.authSheet")
        XCTAssertTrue(sheet.waitForExistence(timeout: 10))
        sheet.buttons["关闭"].firstMatch.tap()
        let cancel = node(app, "purchase.auth.notNow")
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        XCTAssertTrue(node(app, "purchase.auth.retry").exists)
        XCTAssertTrue(node(app, "purchase.auth.noRebate").exists)
        XCTAssertEqual(cancel.label, "先不买了")
        cancel.tap()
        XCTAssertFalse(cancel.waitForExistence(timeout: 0.5))
        XCTAssertTrue(buy.isHittable)
        XCTAssertFalse(node(app, "purchase.opening").exists)
        XCTAssertFalse(node(app, "purchase.jumpTip").exists)
    }

    func testMissingTaobaoWithoutPasscodeOnlyShowsInstallationNote() throws {
        let card = try visualCard("tb_coupon_range", overrides: ["link_id": "t-noinst"])
        let app = try launchProduct(card, extra: ["-CouliFakeInstalled", "taobao=false"])
        node(app, "product.buy").tap()
        let notice = node(app, "purchase.notInstalled")
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue(notice.label.contains("安装淘宝后下单才有返利"))
        XCTAssertFalse(node(app, "product.buy").exists)
        XCTAssertFalse(app.buttons["复制淘口令"].exists)
        XCTAssertFalse(node(app, "product.share").exists)
    }
}

import XCTest

/// 真实点击 WKWebView 与原生价格、超时弹窗。只使用本机固定页面、假会话和禁止外跳的测试端口。
@MainActor
final class WebTradeFlowTests: XCTestCase, TradeUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    private func web() -> XCUIApplication {
        let app = launch(["-CouliTestWebPurchase", "-CouliStartTab", "me", "-CouliFakeTipsRead"])
        let entry = element(app, "me.grid.help")
        XCTAssertTrue(entry.waitForExistence(timeout: 12))
        entry.tap()
        XCTAssertTrue(app.buttons["变价商品"].waitForExistence(timeout: 15))
        return app
    }

    func testRealWebTapPriceCancelAndIndependentBindingQuery() {
        let app = web()
        app.buttons["变价商品"].tap()
        XCTAssertTrue(element(app, "purchase.priceChanged").waitForExistence(timeout: 12))
        pause(0.4)
        save(app, "web-price")
        element(app, "purchase.dialog.cancel").tap()
        XCTAssertTrue(app.staticTexts["返回码 90004"].waitForExistence(timeout: 10))
        app.buttons["平台授权"].tap()
        XCTAssertTrue(app.staticTexts["授权 active"].waitForExistence(timeout: 15))
        save(app, "web-authorized")
    }

    func testTimeoutRetryGetsResultInSameDocument() {
        let app = web()
        app.buttons["延迟商品"].tap()
        let retry = element(app, "purchase.timeout.retry")
        XCTAssertTrue(retry.waitForExistence(timeout: 18))
        XCTAssertTrue(app.staticTexts["网络不稳定，请重试"].waitForExistence(timeout: 4))
        pause(0.5)
        save(app, "web-timeout")
        retry.tap()
        let result = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "已处理 true")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        save(app, "web-retried")
    }
}

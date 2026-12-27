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

    func testExternalLoadErrorShowsHostRetriesAndReturnsToTrustedPage() {
        let app = web()
        let link = app.links["站外链接"]
        XCTAssertTrue(link.waitForExistence(timeout: 8))
        link.tap()
        let retry = element(app, "web.error.retry")
        let close = element(app, "web.error.close")
        XCTAssertTrue(retry.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["outside.invalid"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'from=sample'")).firstMatch
            .exists)
        XCTAssertGreaterThanOrEqual(retry.frame.height, 44)
        XCTAssertGreaterThanOrEqual(close.frame.height, 44)
        XCTAssertLessThan(retry.frame.maxY, close.frame.minY)
        retry.tap()
        UIWait.until("重试失败仍可关闭外部页面", ceiling: 15) {
            close.exists && close.isHittable && retry.exists && retry.isHittable
        }
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.buttons["变价商品"].waitForExistence(timeout: 8))
    }

    func testRealWebTapPriceCancelAndIndependentBindingQuery() {
        let app = web()
        let price = app.buttons["变价商品"].firstMatch
        let webPoint = price.frame
        price.tap()
        // #24 test-change：只匹配系统改价确认，不把底层商品或别的弹窗算作确认。
        let dialog = app.alerts["价格已变动"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 12))
        pause(0.4)
        // #24 test-change：系统自动化仍能列出部分背景控件。弹窗在场时必须不可点，关闭后恢复。
        XCTAssertFalse(element(app, "web.trusted.close").isHittable, app.debugDescription)
        // WebKit 的 DOM 可能仍报告可点。直接在原按钮上再点一次，以网页收到的实际调用数为准。
        let host = element(app, "web.trusted.webview")
        XCTAssertTrue(host.exists && !host.isEnabled, app.debugDescription)
        XCTAssertLessThan(webPoint.maxY, dialog.frame.minY)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: webPoint.midX, dy: webPoint.midY)).tap()
        XCTAssertTrue(dialog.exists)
        save(app, "web-price")
        element(app, "purchase.dialog.cancel").tap()
        XCTAssertTrue(app.staticTexts["返回码 90004"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["网页操作 1"].waitForExistence(timeout: 5))
        XCTAssertTrue(host.isEnabled)
        XCTAssertTrue(element(app, "web.trusted.close").isHittable)
        app.buttons["平台授权"].tap()
        XCTAssertTrue(app.staticTexts["授权 active"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["网页操作 2"].waitForExistence(timeout: 5))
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

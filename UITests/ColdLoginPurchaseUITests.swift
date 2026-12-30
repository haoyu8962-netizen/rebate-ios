import XCTest

/// AC-S1-04，进程级验证。只用假账号和固定改价卡，禁用真实外跳。精确到毫秒的边界由核心测试覆盖。
@MainActor
final class ColdLoginPurchaseUITests: XCTestCase, TradeUITest {
    private let args = [
        "-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
        "-CouliHideDebugInfo", "1", "-CouliFakeTradeNoExternal", "-CouliFakePlatformStatus", "taobao=on",
    ]

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    private func interrupt(detail: Bool, name: String) {
        let app = XCUIApplication()
        app.launchArguments = args
        app.launch()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 30))
        if detail {
            product(app, "tb:t-price")
            element(app, "product.buy").tap()
        } else {
            search(app, "tb:t-price")
            cardBuy(app, 0).tap()
        }
        XCTAssertTrue(element(app, "login.page").waitForExistence(timeout: 12), "游客点击购买应进入登录页")
        save(app, name + "-Guest")
        UIWait.pressHomeAndWaitForBackgroundSave(app)
        app.terminate()
    }

    private func restart(offset: Int = 0) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = args + [
            "-CouliFakeTradeLoggedIn", "-CouliFakeRestoreClick", "-CLIENT_CLOCK_OFFSET_SEC", String(offset),
        ]
        app.launch()
        return app
    }

    private func priceDialog(_ app: XCUIApplication, scene: String) {
        let prompt = app.alerts["价格已变动"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 25), "未按原报价复核")
        let cancel = prompt.buttons.matching(NSPredicate(format: "label == %@", "取消")).firstMatch
        let next = prompt.buttons.matching(NSPredicate(format: "label == %@", "继续购买")).firstMatch
        UIWait.until("系统提示完整且可操作") { cancel.isHittable && next.isHittable }
        XCTAssertFalse(element(app, "login.page").exists)
        XCTAssertEqual(app.alerts.count, 1)
        save(app, scene)
        cancel.tap()
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 5))
        let price = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "49.9"))
        let refreshed = price.firstMatch.waitForExistence(timeout: 6)
        save(app, scene + "-AfterCancel")
        XCTAssertTrue(refreshed, "取消后仍应显示刚刚核对的新价")
    }

    func testSearchLoginRestoresOnlyOnce() {
        interrupt(detail: false, name: "Search")
        let app = restart()
        priceDialog(app, scene: "Search-Recheck")
        XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 15))
        UIWait.pressHomeAndWaitForBackgroundSave(app)
        app.terminate()
        let again = restart()
        XCTAssertTrue(element(again, "search.card.0").waitForExistence(timeout: 20))
        XCTAssertFalse(again.alerts.firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(element(again, "login.page").exists)
        save(again, "Search-Reopened")
    }

    func testExpiredProductStaysOnDetailUntilTapped() {
        interrupt(detail: true, name: "Product")
        let app = restart(offset: 601)
        let buy = element(app, "product.buy")
        XCTAssertTrue(buy.waitForExistence(timeout: 25))
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(element(app, "login.page").exists)
        save(app, "Product-Expired")
        buy.tap()
        priceDialog(app, scene: "Product-Retapped")
    }
}

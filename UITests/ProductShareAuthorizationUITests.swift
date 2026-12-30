import XCTest

/// 仅用 Debug 的本机假服务和路由覆盖。auth 场景把第一次 30101 存在原键下，原键重放仍会得到 30101。
@MainActor
final class ProductShareAuthorizationUITests: XCTestCase, TradeUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    private func openExplanation(extra: [String] = []) -> XCUIApplication {
        let app = launch([
            "-CouliRouteAvailable", "ProductShare,ShareHub", "-CouliFakeShare", "auth",
            "-CouliFakeTaobaoBinding", "unbound", "-CouliFakeMe", "me=normal",
        ] + extra)
        product(app, "tb:t-ok")
        let share = element(app, "product.share")
        XCTAssertTrue(share.waitForExistence(timeout: 10), "仅本机假服务覆盖未发布路由")
        share.tap()
        let authorize = app.buttons["去授权"].firstMatch
        XCTAssertTrue(authorize.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["返回商品"].firstMatch.exists)
        XCTAssertFalse(app.buttons["重试"].firstMatch.exists)
        XCTAssertFalse(element(app, "share.copyText").exists)
        XCTAssertFalse(element(app, "share.share").exists)
        authorize.tap()
        XCTAssertTrue(app.buttons["关闭"].firstMatch.waitForExistence(timeout: 5), "应在原页打开授权说明")
        XCTAssertFalse(app.navigationBars["授权管理"].exists)
        XCTAssertFalse(element(app, "authManage.authorize.taobao").exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "只用于识别订单"))
            .firstMatch.exists)
        return app
    }

    func testConfirmedAuthorizationResumesTheSameSharePageWithANewKey() {
        let app = openExplanation()
        app.buttons["去授权"].firstMatch.tap()
        let preview = element(app, "share.copy.text")
        XCTAssertTrue(preview.waitForExistence(timeout: 10), "确认绑定后应自动生成，不能等用户再点重试")
        let expected = """
        全脂纯牛奶 250ml × 24 盒 整箱装 早餐奶 学生奶
        券后 ¥46.78 · 12-01 取价
        券前价 ¥56.78
        券面额 ¥10
        复制 ₤DBG1Share₤ 打开淘宝
        券后价按单件计算，不含运费及会员价等优惠，以下单页为准
        """
        XCTAssertEqual(preview.label, expected, "应只生成第一条分享记录，推广收益不得混入好友文案")
        XCTAssertTrue(element(app, "share.share").isEnabled)
        XCTAssertFalse(element(app, "purchase.opening").exists)
        XCTAssertFalse(element(app, "purchase.jumpTip").exists)
        XCTAssertFalse(app.buttons["仍去购买（无返利）"].exists)
    }

    func testFailedAuthorizationReturnsToGuidanceWithoutReplayingOrFallingThroughToPurchase() {
        // 本机下发的 example.invalid 不在授权白名单中，这个分支不会打开真实授权页。
        let app = openExplanation(extra: ["-CouliFakeWebCodeUnavailable"])
        app.buttons["去授权"].firstMatch.tap()
        assertBackAtGuidance(app)
    }

    func testClosingTheExplanationDoesNotActAsAuthorization() {
        let app = openExplanation()
        app.buttons["关闭"].firstMatch.tap()
        assertBackAtGuidance(app)
    }

    private func assertBackAtGuidance(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["关闭"].firstMatch.waitForNonExistence(timeout: 5))
        let back = app.buttons["返回商品"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["去授权"].firstMatch.isHittable)
        XCTAssertFalse(app.buttons["重试"].exists)
        XCTAssertFalse(app.buttons["仍去购买（无返利）"].exists)
        XCTAssertFalse(element(app, "share.copy.text").waitForExistence(timeout: 1.5),
                       "未获确认时用新键重发会错误生成一条分享记录")
        XCTAssertFalse(element(app, "share.share").exists)
        XCTAssertFalse(element(app, "purchase.opening").exists)
        back.tap()
        XCTAssertTrue(element(app, "product.buy").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "share.page").exists)
    }
}

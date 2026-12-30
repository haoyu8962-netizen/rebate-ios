import XCTest

extension LoginSmokeTests {
    // 弹出协议确认时读屏不得穿过遮罩。拒绝后应恢复原表单及原入口。
    func testAgreementOnlyExposesCurrentPromptUntilDismissed() {
        let app = launch()
        openLoginFromOrders(app)
        let provider = element(app, "login.wechat")
        let help = element(app, "login.help")
        XCTAssertTrue(provider.waitForExistence(timeout: 10))
        XCTAssertTrue(help.exists)
        provider.tap()
        let agreement = element(app, "login.confirm.agreement")
        XCTAssertTrue(agreement.waitForExistence(timeout: 8))
        XCTAssertTrue(element(app, "login.confirm.privacy").isHittable)
        XCTAssertTrue(help.waitForNonExistence(timeout: 3), "弹窗下的帮助入口不能被读屏选中")
        for id in ["login.close", "login.title", "login.phone", "login.getCode", "login.wechat", "login.link.privacy"] {
            XCTAssertFalse(element(app, id).exists, id)
        }
        app.buttons["不同意"].tap()
        XCTAssertTrue(agreement.waitForNonExistence(timeout: 5))
        XCTAssertTrue(help.waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "login.close").isHittable)
        XCTAssertTrue(provider.isHittable)
        XCTAssertTrue(element(app, "login.phone").exists)
    }

    func testRiskContactOpensCustomerServiceOnce() {
        let app = launch()
        openLoginFromOrders(app)
        reachCodeStep(app)
        typeCode(app, "444444")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.buttons["知道了"].isHittable)
        alert.buttons["联系客服申诉"].tap()
        XCTAssertTrue(element(app, "cs.title").waitForExistence(timeout: 10))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "cs.title").count, 1)
        XCTAssertFalse(alert.exists)
    }

    func testProcessingCancelRemainsAtLoginAndCannotAuthenticate() {
        let app = launch()
        openLoginFromOrders(app)
        reachCodeStep(app)
        typeCode(app, "100070")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.buttons["联系客服"].isHittable)
        XCTAssertTrue(app.textFields["login.code"].waitForNonExistence(timeout: 3), "系统提醒期间不能读到底层验证码框")
        alert.buttons["知道了"].tap()
        XCTAssertTrue(app.textFields["login.code"].waitForExistence(timeout: 5))
        XCTAssertFalse(alert.exists)
        XCTAssertFalse(element(app, "cs.title").exists)
        XCTAssertFalse(element(app, "orders.findEntry").exists)
    }
}

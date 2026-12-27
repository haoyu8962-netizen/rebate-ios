import XCTest

extension MeShotTests {
    func testUnavailablePhoneContactOpensCustomerService() {
        let app = openPhoneChange("30414_sms")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.buttons["知道了"].isHittable)
        alert.buttons["联系客服"].tap()
        XCTAssertTrue(element(app, "cs.title").waitForExistence(timeout: 10))
        XCTAssertFalse(alert.exists)
        XCTAssertFalse(app.textFields["phoneChange.oldCode"].exists)
    }

    private func submitPhoneChange(_ result: String) -> XCUIApplication {
        let app = verifyOldPhone(result)
        let phone = app.textFields["phoneChange.newPhone"]
        phone.tap()
        phone.typeText("13900001234")
        tap(app, "phoneChange.getCode")
        let code = app.textFields["phoneChange.newCode"]
        code.tap()
        code.typeText("123456")
        let primary = app.buttons["phoneChange.primary"]
        UIWait.until("新号验证码输完等待确认", ceiling: 5) { primary.exists && primary.isEnabled }
        primary.tap()
        return app
    }

    func testBlockedPhoneChangeRemainsEditableOnCancel() {
        let app = submitPhoneChange("44001")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.buttons["联系客服申诉"].isHittable)
        alert.buttons["知道了"].tap()
        XCTAssertTrue(app.textFields["phoneChange.newPhone"].waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "phoneChange.done").exists)
        XCTAssertFalse(element(app, "cs.title").exists)
    }

    func testPendingPhoneChangeCancelAbandonKeepsSubmittedResult() {
        let app = submitPhoneChange("lost")
        tap(app, "phoneChange.pending.abandon")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.buttons["确定放弃"].isHittable)
        alert.buttons["再想想"].tap()
        XCTAssertTrue(app.buttons["phoneChange.pending.abandon"].waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "phoneChange.done").exists)
        tap(app, "phoneChange.pending.confirm")
        XCTAssertTrue(element(app, "phoneChange.done").waitForExistence(timeout: 10))
    }
}

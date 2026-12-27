import XCTest

extension LoginSmokeTests {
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
        alert.buttons["知道了"].tap()
        XCTAssertTrue(app.textFields["login.code"].waitForExistence(timeout: 5))
        XCTAssertFalse(alert.exists)
        XCTAssertFalse(element(app, "cs.title").exists)
        XCTAssertFalse(element(app, "orders.findEntry").exists)
    }
}

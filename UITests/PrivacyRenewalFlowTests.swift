import XCTest

@MainActor
final class PrivacyRenewalFlowTests: XCTestCase, TradeUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    private func present() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
            "-CouliHideDebugInfo", "1", "-CouliFakeTradeLoggedIn", "-CouliFakeTradeNoExternal",
            "-CouliStartTab", "me", "-CouliFakeTipsRead", "-CouliRenewalFixture",
        ]
        app.launch()
        let read = element(app, "privacy.renewal.read")
        XCTAssertTrue(read.waitForExistence(timeout: 20), "受保护接口要求补同意时应打开已核对的正文")
        XCTAssertTrue(app.staticTexts["隐私政策更新说明"].firstMatch.exists)
        XCTAssertTrue(element(app, "agreement.version").label.contains("第 2 版"))
        save(app, "renewal-document")
        read.tap()
        XCTAssertTrue(app.staticTexts["请确认新版隐私政策"].waitForExistence(timeout: 8))
        save(app, "renewal-confirmation")
        return app
    }

    func testReadTermsAndResumeMeAfterAgree() {
        let app = present()
        element(app, "privacy.link.agreement").tap()
        let read = element(app, "privacy.renewal.read")
        XCTAssertTrue(read.waitForExistence(timeout: 8))
        XCTAssertTrue(element(app, "agreement.version").label.contains("第 1 版"))
        read.tap()
        app.buttons["同意"].tap()
        XCTAssertTrue(element(app, "me.grid.help").waitForExistence(timeout: 12))
        XCTAssertFalse(element(app, "basic.notice").exists)
        save(app, "renewal-resumed")
    }

    func testTwoRefusalsReachBasicModeAndCanEnableFullFunction() {
        let app = present()
        app.buttons["不同意"].tap()
        XCTAssertTrue(app.buttons["仍不同意"].waitForExistence(timeout: 8))
        save(app, "renewal-second")
        app.buttons["仍不同意"].tap()
        let basic = element(app, "basic.notice")
        XCTAssertTrue(basic.waitForExistence(timeout: 10))
        save(app, "renewal-basic")
        element(app, "basic.enableFull").tap()
        XCTAssertTrue(app.buttons["同意"].waitForExistence(timeout: 8))
        app.buttons["同意"].tap()
        XCTAssertTrue(basic.waitForNonExistence(timeout: 10))
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 8))
    }
}

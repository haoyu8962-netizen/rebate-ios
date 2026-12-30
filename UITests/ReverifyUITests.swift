import XCTest

/// 完全本地假服务，不调用真实授权或资金接口。
@MainActor
final class ReverifyUITests: XCTestCase, WalletUITest {
    let enabled = ["-CouliRouteAvailable", "Reverify"]

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    func testRulesOffersManualHelpWithNoSecretFields() {
        let app = openWithdraw("challenge=manual,at=rules", enabled)
        tapId(app, "reverify.open")
        XCTAssertTrue(element(app, "reverify.contact").waitForExistence(timeout: 12))
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        XCTAssertFalse(element(app, "reverify.submit").exists)
        save(app, "reverify-manual")
    }

    func testIDPassPreservesInputAndNeverSubmitsWithdrawal() {
        let app = fromSubmission("id")
        let input = element(app, "reverify.number")
        XCTAssertTrue(input.waitForExistence(timeout: 12))
        save(app, "reverify-id")
        submitExample(app)
        expectOriginalForm(app)
        save(app, "reverify-return")
    }

    func testTrustedProviderAuthorizationOnlyVerifies() {
        let app = fromSubmission("oauth")
        XCTAssertTrue(element(app, "reverify.authorize.apple").waitForExistence(timeout: 12))
        XCTAssertTrue(element(app, "reverify.authorize.wechat").exists)
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        save(app, "reverify-providers")
        tapId(app, "reverify.authorize.apple")
        expectOriginalForm(app)
    }

    func testLastFailedComparisonGoesToCustomerServiceWithoutNewRequest() {
        let app = fromSubmission("limit")
        submitExample(app)
        XCTAssertTrue(element(app, "reverify.contact").waitForExistence(timeout: 12))
        XCTAssertFalse(element(app, "reverify.number").exists)
        XCTAssertTrue(element(app, "reverify.notice").label.contains("5"))
        save(app, "reverify-limit")
    }

    func testPayoutReverificationAfterSMSWithoutAutoSaving() {
        let app = openWithdraw("challenge=manual,at=payout", enabled)
        openPayoutStepUp(app)
        let code = element(app, "stepUp.code")
        code.tap()
        code.typeText("123456")
        tapId(app, "stepUp.submit")
        XCTAssertTrue(element(app, "reverify.contact").waitForExistence(timeout: 15))
        XCTAssertFalse(element(app, "stepUp.code").exists)
    }

    func testRealNameRequiresManualVerificationAfterConsent() {
        let app = openWallet("realname=none,challenge=manual,at=realname", enabled)
        tapButton(app, "提现")
        tapId(app, "realname.field.name")
        element(app, "realname.field.name").typeText("测试")
        tapId(app, "realname.field.id_no")
        element(app, "realname.field.id_no").typeText("00000020000101123x")
        dismissKeyboard(app)
        tapId(app, "realname.submit")
        tapId(app, "realname.consent.check")
        tapId(app, "realname.consent.ok")
        XCTAssertTrue(element(app, "reverify.contact").waitForExistence(timeout: 12))
    }

    func testForceUpdateDeletionOnlyOffersManualVerification() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliFakeTradeLoggedIn",
            "-CouliUpdateReset", "1", "-CouliUpdateScenario", "force", "-CouliHideDebugInfo", "1",
            "-CouliFakeWallet", "challenge=id,at=deletion",
        ] + enabled
        app.launch()
        XCTAssertTrue(element(app, "update.force.deleteAccount").waitForExistence(timeout: 30))
        tapId(app, "update.force.deleteAccount")
        tapId(app, "deletion.waiver")
        tapId(app, "deletion.apply")
        let code = element(app, "stepUp.code")
        XCTAssertTrue(code.waitForExistence(timeout: 15))
        code.tap()
        code.typeText("123456")
        tapId(app, "stepUp.submit")
        XCTAssertTrue(element(app, "reverify.contact").waitForExistence(timeout: 15))
        XCTAssertFalse(element(app, "reverify.number").exists)
        XCTAssertFalse(element(app, "reverify.authorize.apple").exists)
        save(app, "reverify-deletion")
    }

    func testRouteUnavailableDoesNotAutoOpenUpgrade() {
        let app = openWithdraw("outcome=10010")
        typeAmount(app, "10")
        XCTAssertTrue(element(app, "withdraw.estimate").waitForExistence(timeout: 12))
        tapId(app, "withdraw.submit")
        XCTAssertTrue(app.staticTexts["需要先核实是你本人"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(element(app, "withdraw.input").exists)
        XCTAssertFalse(element(app, "reverify.open").exists)
        XCTAssertFalse(element(app, "reverify.number").exists)
    }

    private func fromSubmission(_ mode: String) -> XCUIApplication {
        let app = openWithdraw("challenge=" + mode + ",at=submit", enabled)
        typeAmount(app, "10")
        XCTAssertTrue(element(app, "withdraw.estimate").waitForExistence(timeout: 12))
        tapId(app, "withdraw.submit")
        return app
    }

    private func submitExample(_ app: XCUIApplication) {
        let field = element(app, "reverify.number")
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        field.tap()
        field.typeText("000000000000000000")
        tapId(app, "reverify.submit")
    }

    private func expectOriginalForm(_ app: XCUIApplication) {
        let amount = element(app, "withdraw.input")
        XCTAssertTrue(amount.waitForExistence(timeout: 12))
        XCTAssertTrue(element(app, "withdraw.estimate").waitForExistence(timeout: 12))
        XCTAssertTrue((amount.value as? String)?.contains("10") == true)
        XCTAssertFalse(element(app, "records.list").exists)
        XCTAssertFalse(element(app, "stepUp.code").exists)
        XCTAssertFalse(element(app, "reverify.open").exists)
        XCTAssertFalse(element(app, "withdraw.flowError").exists)
        XCTAssertFalse(app.staticTexts["需要先核实是你本人"].firstMatch.exists)
        XCTAssertTrue(element(app, "withdraw.submit").isEnabled)
    }
}

import XCTest

@MainActor
final class LinkLandingUITests: XCTestCase, TradeUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    func testGuestShareUnavailableNeverRequestsBuyersAuthorization() throws {
        let app = try show("t-link-auth", guest: true)
        let button = element(app, "link.buy")
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        XCTAssertEqual(button.label, "购买")
        XCTAssertFalse(element(app, "link.owner").exists)
        XCTAssertTrue(element(app, "link.quoted").label.contains("10-02 09:30"))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "预估返")).firstMatch.exists)
        save(app, "link-guest")
        button.tap()
        XCTAssertTrue(app.staticTexts["分享者的链接已不能使用，请联系分享者重新分享"].waitForExistence(timeout: 10))
        XCTAssertFalse(button.exists)
        XCTAssertFalse(element(app, "login.phone").exists)
        XCTAssertFalse(element(app, "purchase.authSheet").exists)
        save(app, "link-expired-auth")
        app.buttons["去搜索"].tap()
        XCTAssertTrue(app.textFields["search.field"].waitForExistence(timeout: 8))
    }

    func testUnknownLinkShowsSearchOnly() throws {
        let app = try show("t-link-missing")
        XCTAssertTrue(app.staticTexts["没有找到这条链接对应的商品"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["去搜索"].isHittable)
        XCTAssertFalse(element(app, "link.buy").exists)
        XCTAssertFalse(app.buttons["重试"].exists)
        save(app, "link-invalid")
    }

    func testOwnerKeepsOnlyTheOwnerHintAndTheRegularPrice() throws {
        let app = try show("t-link-owner")
        XCTAssertTrue(element(app, "link.owner").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "link.owner").label.contains("自己购买按自购返利计算"))
        XCTAssertEqual(element(app, "link.buy").label, "购买")
        XCTAssertFalse(element(app, "product.favorite").exists)
        XCTAssertFalse(element(app, "product.share").exists)
        save(app, "link-owner")
    }

    func testExpiredOnClickDoesNotReconvertProduct() throws {
        let app = try show("t-expired")
        let buy = element(app, "link.buy")
        XCTAssertTrue(buy.waitForExistence(timeout: 10))
        buy.tap()
        XCTAssertTrue(app.staticTexts["没有找到这条链接对应的商品"].waitForExistence(timeout: 10))
        XCTAssertFalse(buy.exists)
        XCTAssertTrue(app.buttons["去搜索"].isHittable)
    }

    private func show(_ id: String, guest: Bool = false) throws -> XCUIApplication {
        guard #available(iOS 16.4, *) else { throw XCTSkip("需要系统打开链接") }
        let extra = ["-CouliRouteAvailable", "LinkLanding", "-CouliFakeTipsRead"]
        let app: XCUIApplication
        if guest {
            resetFakeSession()
            app = XCUIApplication()
            app.launchArguments = [
                "-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliHideDebugInfo", "1",
                "-CouliUpdateReset", "1", "-CouliFakeTradeNoExternal",
            ] + extra
            app.launch()
            XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 30))
        } else {
            app = launch(extra)
        }
        let url = try XCTUnwrap(URL(string: "couli-debug://r/LinkLanding?link_id=" + id))
        XCUIDevice.shared.system.open(url)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let confirm = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["打开", "Open"])).firstMatch
        if confirm.waitForExistence(timeout: 3) {
            confirm.tap()
        }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        return app
    }
}

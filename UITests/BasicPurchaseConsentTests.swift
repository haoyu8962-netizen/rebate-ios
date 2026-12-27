import XCTest

/// 从基本模式打开的页面仍在导航栈内。必须先补同意，不能越过弹窗登录、跳出或继续旧的购买。
@MainActor
final class BasicPurchaseConsentTests: XCTestCase, TradeUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    private func results(favorites: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CouliPrivacyPreset", "basic", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
            "-CouliHomeTestReset", "1", "-CouliHideDebugInfo", "1", "-CouliFakeTradeNoExternal",
        ]
        if favorites {
            app.launchArguments += ["-CouliRouteAvailable", "Favorites"]
        }
        app.launch()
        let search = element(app, "basic.search")
        XCTAssertTrue(search.waitForExistence(timeout: 25))
        search.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        field.tap()
        field.typeText("milk")
        app.buttons["search.submit"].tap()
        XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 15))
        return app
    }

    private func assertPrompt(_ app: XCUIApplication, scene: String) {
        XCTAssertTrue(app.staticTexts["个人信息保护提示"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["不同意"].isHittable)
        XCTAssertTrue(app.buttons["同意"].isHittable)
        XCTAssertTrue(app.navigationBars.firstMatch.waitForNonExistence(timeout: 3))
        for id in ["login.page", "purchase.jumpTip.go", "product.favorite", "product.buy", "search.card.0"] {
            XCTAssertFalse(element(app, id).exists, id)
        }
        save(app, scene)
    }

    func testRefusedSearchPurchaseIsNotResumedByLaterAgreement() {
        let app = results()
        cardBuy(app, 0).tap()
        assertPrompt(app, scene: "BasicSearchBuy")
        app.buttons["不同意"].tap()
        let decline = app.buttons["仍不同意"]
        XCTAssertTrue(decline.waitForExistence(timeout: 10))
        decline.tap()
        let enable = app.buttons["basic.enableFull"]
        XCTAssertTrue(enable.waitForExistence(timeout: 12))
        enable.tap()
        assertPrompt(app, scene: "BasicEnableAfterBuyRefusal")
        app.buttons["同意"].tap()
        XCTAssertTrue(element(app, "home.search").waitForExistence(timeout: 12))
        XCTAssertFalse(element(app, "login.page").exists)
        XCTAssertFalse(element(app, "purchase.jumpTip.go").exists)
    }

    private func consentOnDetail(_ action: String, scene: String, favorites: Bool) {
        let app = results(favorites: favorites)
        element(app, "search.card.0").tapCardBody()
        let button = element(app, action)
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
        assertPrompt(app, scene: scene)
        XCTAssertTrue(button.waitForNonExistence(timeout: 3), "不能从隐私弹窗点到或读到底下的商品操作")
        app.buttons["同意"].tap()
        let login = app.textFields["login.phone"]
        XCTAssertTrue(login.waitForExistence(timeout: 12), "需要登录的原操作应继续到登录")
        XCTAssertEqual(app.textFields.matching(identifier: "login.phone").count, 1)
        XCTAssertFalse(element(app, "purchase.jumpTip.go").exists)
        element(app, "login.close").tap()
        XCTAssertTrue(login.waitForNonExistence(timeout: 10))
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars.firstMatch.buttons.firstMatch.isHittable)
        XCTAssertFalse(element(app, "purchase.jumpTip.go").exists)
        if favorites {
            XCTAssertFalse(button.isSelected)
            XCTAssertTrue(button.isEnabled)
            button.tap()
            XCTAssertTrue(login.waitForExistence(timeout: 10))
            XCTAssertFalse(app.staticTexts["个人信息保护提示"].exists)
        }
    }

    func testConsentFromDetailPurchaseCanContinueToLoginAndCancel() {
        consentOnDetail("product.buy", scene: "BasicDetailBuy", favorites: false)
    }

    func testExplicitBasicFavoriteReturnsSavedAfterConsentAndLogin() {
        let app = results(favorites: true)
        element(app, "search.card.0").tapCardBody()
        let favorite = element(app, "product.favorite")
        XCTAssertTrue(favorite.waitForExistence(timeout: 10))
        XCTAssertFalse(favorite.isSelected)
        favorite.tap()
        assertPrompt(app, scene: "BasicFavoriteConsent")
        app.buttons["同意"].tap()
        let phone = app.textFields["login.phone"]
        XCTAssertTrue(phone.waitForExistence(timeout: 12))
        phone.tap()
        phone.typeText("13800005678")
        element(app, "login.agreeCheckbox").tap()
        app.buttons["login.getCode"].tap()
        let code = app.textFields["login.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.tap()
        code.typeText("482913")
        UIWait.until("返回原详情且完成所选收藏", ceiling: 15) {
            favorite.exists && favorite.isSelected && favorite.isEnabled
        }
        XCTAssertFalse(element(app, "login.page").exists)
        XCTAssertFalse(element(app, "purchase.jumpTip.go").exists)
        save(app, "BasicFavoriteSaved")
        favorite.tap()
        UIWait.until("下一次点击应取消收藏", ceiling: 10) { !favorite.isSelected && favorite.isEnabled }
    }

    func testUnavailableFavoriteRemainsHiddenInBasicMode() {
        let app = results()
        element(app, "search.card.0").tapCardBody()
        XCTAssertTrue(element(app, "product.buy").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "product.favorite").exists)
        XCTAssertFalse(app.staticTexts["个人信息保护提示"].exists)
        XCTAssertFalse(element(app, "login.page").exists)
    }

    func testConsentFromDetailFavoriteCanContinueToLoginAndCancel() {
        consentOnDetail("product.favorite", scene: "BasicDetailFavorite", favorites: true)
    }
}

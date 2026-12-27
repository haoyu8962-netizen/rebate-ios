import XCTest

@MainActor
final class FavoriteUITests: XCTestCase, TradeUITest {
    let routes = ["-CouliRouteAvailable", "Favorites,ProductShare,HotRankList"]

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    func testAddAndRemoveFromProduct() {
        let app = launch(routes)
        product(app, "milk")
        let favorite = element(app, "product.favorite")
        XCTAssertTrue(favorite.waitForExistence(timeout: 5))
        XCTAssertEqual(favorite.label, "收藏")
        favorite.tap()
        UIWait.until("收藏成功", ceiling: 8) { favorite.isSelected && favorite.isEnabled }
        save(app, "favorite-saved")
        favorite.tap()
        UIWait.until("移除收藏", ceiling: 8) { !favorite.isSelected && favorite.isEnabled }
        XCTAssertTrue(element(app, "product.buy").isHittable)
        save(app, "favorite-removed")
    }

    func testFullDoesNotShowFalseSuccess() {
        let app = launch(routes + ["-CouliFakeDiscovery", "full"])
        product(app, "milk")
        let favorite = element(app, "product.favorite")
        XCTAssertTrue(favorite.waitForExistence(timeout: 6))
        favorite.tap()
        XCTAssertTrue(app.staticTexts["收藏夹已满，请先删除一些"].waitForExistence(timeout: 8))
        XCTAssertFalse(favorite.isSelected)
        save(app, "favorite-full")
    }

    func testClosingLoginLeavesProductUnsavedAndAllowsAnotherExplicitAttempt() {
        let app = guestAttempt()
        let close = element(app, "login.close")
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        close.tap()
        let favorite = element(app, "product.favorite")
        XCTAssertTrue(favorite.waitForExistence(timeout: 8))
        XCTAssertFalse(favorite.isSelected)
        XCTAssertTrue(favorite.isEnabled)
        favorite.tap()
        XCTAssertTrue(app.textFields["login.phone"].waitForExistence(timeout: 8))
    }

    private func guestAttempt() -> XCUIApplication {
        resetFakeSession()
        let app = XCUIApplication()
        app.launchArguments += [
            "-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
            "-CouliHideDebugInfo", "1",
        ] + routes
        app.launch()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 30))
        product(app, "milk")
        let favorite = element(app, "product.favorite")
        XCTAssertTrue(favorite.waitForExistence(timeout: 6))
        favorite.tap()
        return app
    }

    func testGuestLoginResumesOriginalFavorite() {
        let app = guestAttempt()
        let favorite = element(app, "product.favorite")
        let phone = app.textFields["login.phone"]
        XCTAssertTrue(phone.waitForExistence(timeout: 8))
        phone.tap()
        phone.typeText("13800005678")
        element(app, "login.agreeCheckbox").tap()
        app.buttons["login.getCode"].tap()
        let code = app.textFields["login.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.tap()
        code.typeText("482913")
        UIWait.until("回到刚才的商品且收藏已完成", ceiling: 12) { favorite.exists && favorite.isSelected }
        save(app, "favorite-after-login")
    }

    private func list(_ mode: String) -> XCUIApplication {
        let app = launch(routes + ["-CouliFakeDiscovery", mode])
        ShellTabBar.tap(app, "我的")
        let button = element(app, "me.grid.favorites")
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        for _ in 0..<3 where !button.isHittable {
            app.swipeUp()
        }
        button.tap()
        return app
    }

    func testManageClearAndCancel() {
        let app = list("managed")
        let clear = element(app, "favorites.clear")
        XCTAssertTrue(clear.waitForExistence(timeout: 8))
        XCTAssertEqual(element(app, "favorites.unavailable").label, "有 2 件收藏的商品暂时看不到")
        save(app, "favorites-list")
        clear.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        XCTAssertTrue(alert.staticTexts["从收藏夹删除选中的 2 件商品？"].exists)
        alert.buttons["取消"].tap()
        XCTAssertTrue(clear.exists)
        clear.tap()
        alert.buttons["删除"].tap()
        UIWait.until("清除后只有可见商品", ceiling: 8) { !clear.exists }
        element(app, "favorites.manage").tap()
        let delete = element(app, "favorites.delete")
        XCTAssertTrue(delete.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertFalse(delete.isEnabled)
        element(app, "favorites.all").tap()
        XCTAssertEqual(delete.label, "删除（1）")
        save(app, "favorites-manage")
        delete.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        save(app, "favorites-confirm")
        alert.buttons["取消"].tap()
        XCTAssertTrue(delete.isEnabled)
        delete.tap()
        alert.buttons["删除"].tap()
        UIWait.until("已选行已删除", ceiling: 8) { !element(app, "favorites.select.0").exists }
    }

    func testEmptyGoesHome() {
        let app = list("empty")
        let home = element(app, "favorites.home")
        XCTAssertTrue(home.waitForExistence(timeout: 8))
        save(app, "favorites-empty")
        home.tap()
        XCTAssertTrue(element(app, "home.search").waitForExistence(timeout: 10))
    }
}

extension FavoriteUITests {
    func testListReconfirmsChangedPurchaseBeforeLeaving() {
        let app = list("reprice")
        let row = element(app, "discovery.row.0")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let buy = row.buttons.matching(NSPredicate(format: "label CONTAINS %@", "购买")).firstMatch
        XCTAssertTrue(buy.waitForExistence(timeout: 6), row.debugDescription)
        buy.tap()
        // #24 test-change：只匹配系统改价确认，不把底层商品或别的弹窗算作确认。
        let prompt = app.alerts["价格已变动"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10), app.debugDescription)
        save(app, "favorites-compare")
        element(app, "purchase.dialog.cancel").tap()
        XCTAssertTrue(app.staticTexts["已取消购买，价格已更新为最新"].waitForExistence(timeout: 6))
        XCTAssertFalse(element(app, "product.buy").exists)
        XCTAssertTrue(row.exists)
    }

    func testCardOpensProductAndReturnsToUpdatedList() {
        let app = list("managed")
        let row = element(app, "discovery.row.0")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tapCardBody()
        let saved = element(app, "product.favorite")
        XCTAssertTrue(saved.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(saved.isSelected)
        saved.tap()
        UIWait.until("详情取消收藏", ceiling: 8) { !saved.isSelected && saved.isEnabled }
        app.buttons["返回"].firstMatch.tap()
        XCTAssertTrue(element(app, "favorites.clear").waitForExistence(timeout: 10))
        UIWait.until("列表不再显示已移除商品", ceiling: 8) { !row.exists }
    }

    private func rank(_ mode: String) -> XCUIApplication {
        let app = launch(routes + ["-CouliFakeDiscovery", mode, "-CouliFakeHome", "rank_entry",
                                   "-CouliHomeTestReset", "1"])
        let hot = HomeUILaunch.labeled(app, "热销榜").firstMatch
        XCTAssertTrue(hot.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(element(app, "home.hotRank").exists)
        hot.tap()
        return app
    }

    func testRankHidesUnavailablePlatformButCanSwitch() {
        let app = rank("unavailable")
        XCTAssertTrue(app.staticTexts["淘宝热销榜暂不可用"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(element(app, "discovery.platform.taobao").exists)
        XCTAssertFalse(app.buttons["重试"].exists)
        XCTAssertFalse(app.buttons["重新加载"].exists)
        save(app, "hot-hidden")
        element(app, "discovery.platform.jd").tap()
        XCTAssertTrue(element(app, "discovery.row.0").waitForExistence(timeout: 8))
        XCTAssertFalse(element(app, "discovery.platform.taobao").exists)
    }

    func testRankWithoutCachedContentOffersRetryAndDoesNotInventResults() {
        let app = rank("outage")
        XCTAssertTrue(app.staticTexts["淘宝热销榜暂不可用"].waitForExistence(timeout: 8))
        XCTAssertTrue(element(app, "discovery.platform.taobao").exists)
        XCTAssertTrue(app.buttons["重试"].exists)
        XCTAssertFalse(element(app, "discovery.row.0").exists)
        save(app, "hot-outage")
    }

    func testHotRankKeepsPositionsAndHandlesCategoryWithoutResults() {
        let app = rank("category")
        XCTAssertTrue(element(app, "discovery.row.0").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["#1"].exists)
        XCTAssertFalse(app.staticTexts["#2"].exists)
        XCTAssertTrue(app.staticTexts["#3"].exists)
        XCTAssertTrue(app.staticTexts["近 30 天销量 432"].exists)
        XCTAssertTrue(HomeUILaunch.labeled(app, "推广").firstMatch.exists, app.debugDescription)
        save(app, "hot-rank")
        app.buttons["日常好物"].tap()
        let back = app.buttons["看全部类目"]
        XCTAssertTrue(back.waitForExistence(timeout: 6))
        save(app, "hot-category")
        back.tap()
        XCTAssertTrue(element(app, "discovery.row.0").waitForExistence(timeout: 8))
        element(app, "discovery.platform.jd").tap()
        XCTAssertTrue(app.staticTexts["销量（以平台返回为准）432"].waitForExistence(timeout: 6))
    }
}

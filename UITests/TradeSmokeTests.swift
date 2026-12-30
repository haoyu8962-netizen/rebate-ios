import XCTest

/// 冒烟（APP-06b）：Debug 包 + 本机假服务（`-CouliFakeLoginServer`，购买场景见 DebugFakeTrade；`-CouliFakeTradeLoggedIn` 冷启动即已登录，
/// `-CouliFakeTradeNoExternal` 不真的拉起外部 App / 浏览器）。详情改价确认 → 取消；列表卡购买 8 秒超时 → 同键重试；「我的」→ 授权管理。
/// 设置环境变量 TEST_RUNNER_COULI_SHOT_DIR 时另跑设计稿比对的截图用例（NATIVE/APP-06b/shots/ios/）。全部假数据。
@MainActor
final class TradeSmokeTests: XCTestCase, TradeUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    // MARK: - 冒烟（verify.sh 每次都跑）

    func testPurchasePanelSeparatesBackgroundAndRestoresPurchaseOnCancel() {
        let app = launch(["-CouliFakeTipsRead"])
        product(app, "tb:t-price")
        let buy = element(app, "product.buy")
        buy.tap()
        let cancel = element(app, "purchase.dialog.cancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        UIWait.until("改价弹窗只保留当前操作", ceiling: 4) {
            cancel.isHittable && (!buy.exists || !buy.isHittable)
        }
        cancel.tap()
        UIWait.until("改价弹窗关闭后重新提供购买入口", ceiling: 6) {
            !cancel.exists && buy.exists && buy.isHittable && buy.isEnabled
        }
        // #24 test-change：取消后仍可侧滑并回到原列表，不能再发一次购买。
        XCTAssertTrue(app.productBack.isHittable)
        app.swipeFromLeadingEdge()
        XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 8))
        XCTAssertFalse(element(app, "purchase.opening").exists)
    }

    func testAuthorizationBlocksBackgroundUntilExplicitChoice() {
        let app = launch(["-CouliFakeTipsRead"])
        product(app, "tb:t-auth")
        let buy = element(app, "product.buy")
        buy.tap()
        let go = element(app, "purchase.auth.go")
        XCTAssertTrue(go.waitForExistence(timeout: 10))
        UIWait.until("授权弹层挡住详情购买按钮", ceiling: 4) {
            go.isHittable && (!buy.exists || !buy.isHittable)
        }
        let close = app.buttons["purchase.auth.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        close.tap()
        let retry = element(app, "purchase.auth.retry")
        let plain = element(app, "purchase.auth.noRebate")
        XCTAssertTrue(retry.waitForExistence(timeout: 6))
        UIWait.until("未授权的选择框继续挡住商品详情", ceiling: 6) {
            !go.exists && retry.isHittable && plain.exists && plain.isHittable && (!buy.exists || !buy.isHittable)
        }
        // #24 test-change：授权选择仍在前台时，侧滑不可返回列表、打开授权或触发无返利购买。
        app.swipeFromLeadingEdge()
        XCTAssertTrue(retry.isHittable && plain.isHittable)
        let notNow = app.alerts.buttons["先不买了"].firstMatch
        XCTAssertTrue(notNow.isHittable)
        XCTAssertFalse(go.exists)
        XCTAssertFalse(element(app, "purchase.opening").exists)
        XCTAssertFalse(element(app, "search.card.0").exists)
        notNow.tap()
        XCTAssertTrue(buy.waitForExistence(timeout: 8))
        XCTAssertTrue(buy.isHittable)
        XCTAssertFalse(element(app, "purchase.opening").exists)
    }

    // #24 test-change：停用状态不能发起授权。系统侧滑和返回键都要能退出并保留「我的」。
    func testBlockedAuthManageEdgeSwipeReopenAndBack() {
        let app = launch(["-CouliFakeTaobaoBinding", "blocked"])
        ShellTabBar.tap(app, "我的")
        let entry = element(app, "me.authManage")
        let bar = app.navigationBars["授权管理"].firstMatch
        for swipe in [true, false] {
            XCTAssertTrue(entry.waitForExistence(timeout: 10))
            entry.tap()
            XCTAssertTrue(bar.waitForExistence(timeout: 10))
            XCTAssertTrue(element(app, "authManage.blocked.taobao").waitForExistence(timeout: 10))
            XCTAssertTrue(element(app, "authManage.contact.taobao").exists)
            XCTAssertFalse(element(app, "authManage.authorize.taobao").exists)
            if swipe {
                save(app, "AuthManage-blocked-before-swipe")
                let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.003, dy: 0.5))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
                edge.press(forDuration: 0.08, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
            } else {
                XCTAssertEqual(bar.buttons.count, 1)
                bar.buttons.firstMatch.tap()
            }
            XCTAssertTrue(bar.waitForNonExistence(timeout: 6))
            XCTAssertTrue(entry.waitForExistence(timeout: 10))
            XCTAssertTrue(entry.isHittable)
        }
    }

    func testSmokePriceChangedCancelAndAuthManageEntry() {
        let app = launch(["-CouliFakeTipsRead"])
        product(app, "tb:t-price")
        element(app, "product.buy").tap()
        // #24 test-change：只匹配系统改价确认，不把底层商品或别的弹窗算作确认。
        XCTAssertTrue(app.alerts["价格已变动"].waitForExistence(timeout: 10), "改价没有先确认")
        element(app, "purchase.dialog.cancel").tap()
        XCTAssertTrue(app.staticTexts["已取消购买，价格已更新为最新"].waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "product.buy").isEnabled, "新券后价已知：照常可买（共性第 34 条）")
        app.terminate()

        let me = launch()
        ShellTabBar.tap(me, "我的")
        element(me, "me.authManage").tap()
        XCTAssertTrue(element(me, "authManage.status.taobao").waitForExistence(timeout: 10), "授权管理没有打开")
        XCTAssertTrue(element(me, "authManage.authorize.pdd").exists, "未授权给【去授权】")
    }
}

extension TradeSmokeTests: SearchResultsScrolling {
    // #24 test-change：在列表内直接购买时，系统搜索栏不能抢授权或盖住后续选择。
    func testSearchAuthorizationCanCancelAndKeepResults() {
        let app = launch(["-CouliFakeTipsRead"])
        let query = "tb:t-auth"
        search(app, query)
        let card = element(app, "search.card.0")
        let buy = card.buttons["领券购买"].firstMatch
        reveal(app, buy)
        buy.tap()
        let authorize = element(app, "purchase.auth.go")
        XCTAssertTrue(authorize.waitForExistence(timeout: 8))
        let close = app.buttons["purchase.auth.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(close.label, "关闭")
        save(app, "Search-authorization")
        close.tap()
        let retry = element(app, "purchase.auth.retry")
        let cancel = element(app, "purchase.auth.cancel")
        XCTAssertTrue(retry.waitForExistence(timeout: 8))
        app.swipeFromLeadingEdge()
        XCTAssertTrue(retry.isHittable && cancel.isHittable)
        XCTAssertFalse(app.searchFields.firstMatch.exists && app.searchFields.firstMatch.isHittable)
        XCTAssertFalse(element(app, "purchase.opening").exists)
        save(app, "Search-auth-decision")
        cancel.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, query)
        XCTAssertFalse(authorize.exists)
        XCTAssertFalse(retry.exists)
        app.swipeFromLeadingEdge()
        XCTAssertTrue(element(app, "home.search").waitForExistence(timeout: 8))
    }
}

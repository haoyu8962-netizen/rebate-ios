import XCTest

/// APP-06v-b 测试 b v2：独立评审 r1 的用例缺口（S1-1、S1-2、S2-1、S2-2、S2-4、S2-5、S2-8）。真实 App + DebugFakeTrade 场景，
/// 请求 / 路由 / 播报读 `debug.purchase.log`（见 PurchaseVisualLog）。先真点，再看记录；判据只加不放。
@MainActor
final class PurchaseVisualReviewR1UITests: XCTestCase, ProductVisualUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func launch(_ link: String, _ id: String = "tb_coupon_range", extra: [String] = []) throws
        -> XCUIApplication {
        try launchProduct(
            visualCard(id, overrides: ["link_id": link]),
            extra: extra
        )
    }

    private func buy(_ app: XCUIApplication) {
        node(app, "product.buy").tap()
    }

    private func waitLog(_ app: XCUIApplication, seconds: TimeInterval = 5,
                         until done: (PurchaseVisualLog) -> Bool) throws -> PurchaseVisualLog {
        let end = Date().addingTimeInterval(seconds)
        var log = try PurchaseVisualLog.read(app)
        while !done(log), Date() < end {
            Thread.sleep(forTimeInterval: 0.2)
            log = try PurchaseVisualLog.read(app)
        }
        return log
    }

    // MARK: - S1-2 资金按钮：【仍去购买（无返利）】必须发 no_rebate=true 的新 open

    func testNoRebateButtonsSendNoRebateOpen() throws {
        for scenario in ["t-blocked", "t-norebate", "t-rebind", "t-503"] {
            let app = try launch(scenario)
            buy(app)
            let notice = scenario == "t-503" ? node(app, "purchase.notice") : app.purchaseBlockedAlert
            XCTAssertTrue(notice.waitForExistence(timeout: 10), "\(scenario) 没有弹窗")
            var log = try PurchaseVisualLog.read(app)
            XCTAssertEqual(log.opens.count, 1, "\(scenario)：首次 open 一次")
            XCTAssertEqual(log.opens.first?.noRebate, false, "\(scenario)：首次 open 不带 no_rebate")
            notice.buttons["仍去购买（无返利）"].firstMatch.tap()
            log = try waitLog(app) { $0.opens.count >= 2 }
            XCTAssertEqual(log.opens.count, 2, "\(scenario)：无返利按钮恰好再发一次 open")
            XCTAssertEqual(log.opens.last?.noRebate, true, "\(scenario)：第二次 open 必须带 no_rebate=true（不是有返利重试）")
            XCTAssertFalse(log.routes.contains("Help"), "\(scenario)：无返利按钮不进客服")
            app.terminate()
        }
    }

    // #24 test-change：BR-PRICE-13 D-30。旧比价原因不再产生第二次选择。按原方案仅跳一次。
    func testLegacyCompareUsesExistingAttemptOnly() throws {
        let app = try launch("t-compare", "pdd_coupon", extra: ["-CouliFakePlatformStatus", "pdd=on"])
        buy(app)
        let log = try waitLog(app, seconds: 12) { !$0.jumps.isEmpty }
        XCTAssertEqual(log.opens.count, 1)
        XCTAssertEqual(log.opens.first?.noRebate, false)
        XCTAssertEqual(log.jumps, ["h5"])
        XCTAssertFalse(log.routes.contains("Search"))
        XCTAssertFalse(log.routes.contains("Help"))
        XCTAssertFalse(node(app, "purchase.compare").exists)
        XCTAssertFalse(node(app, "product.compareReason").exists)
    }

    /// 未读下单须知仍须确认，不能跳过须知，不能另发无返利请求。
    func testLegacyCompareKeepsFirstJumpTip() throws {
        let app = try launch("t-compare", "pdd_coupon", extra: ["-CouliFakePlatformStatus", "pdd=on", Self.tipsUnread])
        buy(app)
        let go = node(app, "purchase.jumpTip.go")
        XCTAssertTrue(go.waitForExistence(timeout: 10), app.debugDescription)
        let before = try PurchaseVisualLog.read(app)
        XCTAssertTrue(before.jumps.isEmpty)
        XCTAssertEqual(before.opens.count, 1)
        XCTAssertFalse(node(app, "purchase.compare").exists)
        go.tap()
        let after = try waitLog(app, seconds: 10) { !$0.jumps.isEmpty }
        XCTAssertEqual(after.jumps, ["h5"])
        XCTAssertEqual(after.opens.count, 1)
        XCTAssertFalse(after.routes.contains("Help"))
        XCTAssertFalse(after.routes.contains("Search"))
    }

    /// 【联系客服】：进客服（Help），不发 open、不外跳。
    func testContactServiceOpensHelpOnly() throws {
        for scenario in ["t-blocked", "t-norebate", "t-rebind"] {
            let app = try launch(scenario)
            buy(app)
            let notice = app.purchaseBlockedAlert
            XCTAssertTrue(notice.waitForExistence(timeout: 10), "\(scenario) 没有弹窗")
            notice.buttons["联系客服"].firstMatch.tap()
            let log = try waitLog(app) { !$0.routes.isEmpty }
            XCTAssertEqual(log.routes, ["Help"], "\(scenario)：【联系客服】只进客服")
            XCTAssertEqual(log.opens.count, 1, "\(scenario)：不发新 open")
            XCTAssertTrue(log.jumps.isEmpty, "\(scenario)：不外跳")
            XCTAssertFalse(notice.exists, "\(scenario)：弹窗已关")
            app.terminate()
        }
    }

    // MARK: - S1-1 搜索页没有常驻说明行：未安装淘宝时仍要给合并句

    func testSearchListTaobaoNotInstalledKeepsMergedHint() throws {
        let app = try launch("visual-link", extra: ["-CouliFakeInstalled", "taobao=false"])
        app.productBack.tap()
        let card = node(app, "search.card.0")
        XCTAssertTrue(card.waitForExistence(timeout: 10), "回到搜索结果")
        let buttons = card.buttons.matching(NSPredicate(format: "NOT (label CONTAINS %@)", "说明"))
        buttons.element(boundBy: max(0, buttons.count - 1)).tap()
        let merged = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "安装淘宝后下单才有返利，口令已复制"))
        XCTAssertTrue(merged.firstMatch.waitForExistence(timeout: 10),
                      "搜索页没有常驻说明行：提示仍是合并句「安装淘宝后下单才有返利，口令已复制」")
    }

    // MARK: - S2-4 G-I01 两个方向

    func testCancelButtonG_I01BothDirections() throws {
        for (scenario, hasCancel) in [("t-503", false), ("t-blocked", true), ("t-norebate", true), ("t-rebind", true)] {
            let app = try launch(scenario)
            buy(app)
            let notice = scenario == "t-503" ? node(app, "purchase.notice") : app.purchaseBlockedAlert
            XCTAssertTrue(notice.waitForExistence(timeout: 10), "\(scenario) 没有弹窗")
            // #24 test-change：D-09 要求停用、无返利和重绑均可明确退出，且不产生第二笔请求。
            let notNow = notice.buttons["先不买了"].firstMatch
            XCTAssertEqual(notNow.exists, hasCancel, "\(scenario)：只有 50303 用稍后再试关闭")
            XCTAssertFalse(notice.buttons["取消"].exists)
            if hasCancel {
                notNow.tap()
                XCTAssertTrue(notice.waitForNonExistence(timeout: 6))
                XCTAssertTrue(node(app, "product.buy").isHittable)
                let log = try PurchaseVisualLog.read(app)
                XCTAssertEqual(log.opens.count, 1)
                XCTAssertTrue(log.jumps.isEmpty && log.routes.isEmpty)
            }
            app.terminate()
        }
    }

    // MARK: - S2-1 轻提示在导航栏之下

    func testToastSitsBelowNavigationBar() throws {
        let app = try launch("t-price")
        buy(app)
        // #24 test-change：只匹配系统改价确认，不把底层商品或别的弹窗算作确认。
        XCTAssertTrue(app.alerts["价格已变动"].waitForExistence(timeout: 10), "没有改价确认")
        node(app, "purchase.dialog.cancel").tap()
        let toast = app.staticTexts["已取消购买，价格已更新为最新"].firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "取消后轻提示")
        // #24 test-change：先测限时提示，再检查返回键、标题和系统导航栏的完整下边界。
        let toastTop = toast.frame.minY
        let back = app.productBack
        let title = app.staticTexts["商品详情"].firstMatch
        let navBottom = max(back.frame.maxY, title.frame.maxY, app.navigationBars["商品详情"].frame.maxY)
        XCTAssertGreaterThanOrEqual(toastTop, navBottom, "轻提示的框不得与导航栏重叠（画板：导航栏下约 8）")
    }

    // MARK: - S2-2 下单须知没有右上关闭

    func testJumpTipHasNoCloseButton() throws {
        let app = try launch("visual-link", extra: [Self.tipsUnread])
        buy(app)
        let tip = node(app, "purchase.jumpTip")
        XCTAssertTrue(tip.waitForExistence(timeout: 10), "没有下单须知")
        XCTAssertFalse(tip.buttons["关闭"].exists, "下单须知不再有右上关闭（画板 / Android 同；关闭方式为遮罩、下滑、读屏擦除）")
        XCTAssertTrue(tip.buttons["知道了，去淘宝"].exists, "通栏【知道了，去淘宝】")
    }

    func testDraggingJumpTipDownDoesNotLaunchOrMarkAsRead() throws {
        let app = try launch("visual-link", extra: [Self.tipsUnread])
        buy(app)
        let tip = node(app, "purchase.jumpTip")
        try dragAway(tip, in: app)
        let log = try PurchaseVisualLog.read(app)
        XCTAssertTrue(log.jumps.isEmpty)
        XCTAssertEqual(log.opens.count, 1)
        buy(app)
        XCTAssertTrue(tip.waitForExistence(timeout: 10), "下滑不是确认，再点购买仍须展示须知")
        XCTAssertTrue(try PurchaseVisualLog.read(app).jumps.isEmpty)
    }

    func testDraggingAuthDownShowsExplicitChoicesWithoutJump() throws {
        let app = try launch("t-auth")
        buy(app)
        try dragAway(node(app, "purchase.authSheet"), in: app)
        XCTAssertTrue(app.alerts["未授权将无法获得返利"].waitForExistence(timeout: 10))
        XCTAssertTrue(node(app, "purchase.auth.retry").isHittable)
        XCTAssertTrue(app.buttons["仍去购买（无返利）"].firstMatch.isHittable)
        let log = try PurchaseVisualLog.read(app)
        XCTAssertTrue(log.jumps.isEmpty)
        XCTAssertEqual(log.opens.count, 1)
    }

    private func dragAway(_ sheet: XCUIElement, in app: XCUIApplication) throws {
        XCTAssertTrue(sheet.waitForExistence(timeout: 10))
        let top = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.985))
        top.press(forDuration: 0.1, thenDragTo: bottom, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
    }

    // #24 test-change：D-35 c 搜索卡收起，礼貌播报只一次，状态读在搜相似之前。

    func testSearchOffShelfStatusIsReadBeforeBuyAndAnnouncedOnce() throws {
        try assertSearchOffShelfOrder(extra: [])
    }

    // #24 test-change：横排和竖排都先朗读下架原因，再提供相似搜索和关闭操作。
    func testSearchOffShelfOrderAtNarrowLargeText() throws {
        try assertSearchOffShelfOrder(extra: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            "-CouliDebugLayoutWidth", "320",
        ])
    }

    private func assertSearchOffShelfOrder(extra: [String]) throws {
        let app = try launch("t-offshelf", extra: extra)
        app.productBack.tap()
        let card = node(app, "search.card.0")
        XCTAssertTrue(card.waitForExistence(timeout: 10), "回到搜索结果")
        let buy = card.buttons["领券购买"].firstMatch
        XCTAssertTrue(buy.waitForExistence(timeout: 5), "操作必须是领券购买")
        reveal(app, buy)
        XCTAssertTrue(buy.isHittable)
        buy.tap()
        let status = app.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS %@", "商品已下架"))
        XCTAssertTrue(status.firstMatch.waitForExistence(timeout: 10), "列表卡下架后可读「商品已下架」")
        let items = try readingOrder(app)
        keep(items, "search-off-shelf-order")
        let statusIndex = try XCTUnwrap(items.firstIndex { $0.label.contains("商品已下架") })
        let similarIndex = try XCTUnwrap(items.firstIndex { $0.id == "product.stop.similar" })
        XCTAssertLessThan(statusIndex, similarIndex,
                          "下架原因 \(items[statusIndex].frame)，相似入口 \(items[similarIndex].frame)")
        let reason = try XCTUnwrap(items.firstIndex { $0.id == "product.stop.reason" })
        let close = try XCTUnwrap(items.firstIndex { $0.id == "product.stop.close" })
        XCTAssertTrue(items[reason].label.contains("商品已下架"))
        XCTAssertLessThan(reason, similarIndex)
        XCTAssertLessThan(similarIndex, close)
        XCTAssertFalse(card.exists)
        XCTAssertFalse(items.contains { $0.label.hasPrefix("领券购买") })
        Thread.sleep(forTimeInterval: 2)
        let log = try PurchaseVisualLog.read(app)
        XCTAssertEqual(log.announcements.filter { $0.contains("商品已下架") }.count, 1, "下架礼貌播报只播一次")
    }

    func testDetailOffShelfAnnouncedOnce() throws {
        let app = try launch("t-offshelf")
        buy(app)
        let capsule = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "商品已下架"))
        XCTAssertTrue(capsule.firstMatch.waitForExistence(timeout: 10), "详情显示下架提示")
        Thread.sleep(forTimeInterval: 2)
        var log = try PurchaseVisualLog.read(app)
        XCTAssertEqual(log.announcements.filter { $0.contains("商品已下架") }.count, 1, "变成下架时礼貌播报恰好一次")
        XCTAssertFalse(node(app, "product.buy").exists)
        node(app, "product.stopped.reason").tap()
        Thread.sleep(forTimeInterval: 1.5)
        log = try PurchaseVisualLog.read(app)
        XCTAssertEqual(log.announcements.filter { $0.contains("商品已下架") }.count, 1, "已是下架时不再播")
        XCTAssertEqual(log.opens.count, 1, "下架卡再点不发 open")
    }
}

extension PurchaseVisualReviewR1UITests {
    /// #24 test-change 读取整个 App 的辅助功能快照，系统授权半屏与取消警告都要隔离背景导航。
    func testSystemPurchaseModalsHideNavigationThenRestoreIt() throws {
        let app = try launch("t-auth")
        XCTAssertTrue(app.productBack.isHittable)
        buy(app)
        let authorize = node(app, "purchase.auth.go")
        XCTAssertTrue(authorize.waitForExistence(timeout: 10))
        try assertNavigationHidden(app)
        try dragAway(node(app, "purchase.authSheet"), in: app)
        XCTAssertTrue(app.alerts["未授权将无法获得返利"].waitForExistence(timeout: 10))
        try assertNavigationHidden(app)
        let cancel = app.buttons["先不买了"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(UIWait.until("取消后恢复商品操作", ceiling: 7) { self.node(app, "product.buy").isHittable })
        XCTAssertTrue(app.productBack.isHittable)
        XCTAssertTrue(try PurchaseVisualLog.read(app).jumps.isEmpty)
    }

    private func assertNavigationHidden(_ app: XCUIApplication) throws {
        let items = try readingOrder(app)
        let background = items.filter {
            $0.id.hasPrefix("product.") || $0.id == "BackButton" || ["商品详情", "返回"].contains($0.label)
        }
        XCTAssertTrue(background.isEmpty, "\(background)")
        let bar = app.navigationBars["商品详情"].firstMatch
        XCTAssertFalse(bar.exists && bar.buttons.firstMatch.isHittable)
    }

    /// #24 test-change：系统改价确认只放行这次购买，不能吃掉随后出现的未读下单须知。
    func testSystemPriceConfirmationThenUnreadTipUsesSamePurchase() throws {
        for (scenario, title, amount) in [
            ("t-price", "价格已变动", "49.9 元"),
            ("t-couponzero", "优惠券已失效，价格已变动", "56.78 元"),
        ] {
            let app = try launch(scenario, extra: [Self.tipsUnread])
            buy(app)
            let alert = app.alerts[title]
            XCTAssertTrue(alert.waitForExistence(timeout: 10), app.debugDescription)
            try assertNavigationHidden(app)
            let message = alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
            XCTAssertTrue(message.contains("46.78 元") && message.contains(amount), message)
            XCTAssertTrue(message.contains("继续购买？最终价格以下单页为准"), message)
            XCTAssertFalse(message.contains("无返利"), message)
            // 系统会把同一个按钮及其辅助功能容器都列出来，核对可选动作、实际命中和两次用户操作。
            let labels = Set(alert.buttons.allElementsBoundByIndex.map(\.label))
            XCTAssertEqual(labels, ["取消", "继续购买"], alert.debugDescription)
            let cancel = alert.buttons["purchase.dialog.cancel"].firstMatch
            let next = alert.buttons["purchase.dialog.continue"].firstMatch
            XCTAssertTrue(cancel.isHittable && cancel.label == "取消")
            XCTAssertTrue(next.isHittable && next.label == "继续购买")
            next.tap()
            let go = node(app, "purchase.jumpTip.go")
            XCTAssertTrue(go.waitForExistence(timeout: 10), app.debugDescription)
            UIWait.until("变价确认关闭，首次购买须知接手") { !alert.exists && go.isHittable }
            let before = try PurchaseVisualLog.read(app)
            XCTAssertTrue(before.jumps.isEmpty)
            XCTAssertEqual(before.opens.count, 1)
            go.tap()
            let after = try waitLog(app, seconds: 10) { !$0.jumps.isEmpty }
            XCTAssertEqual(after.opens.count, 1)
            XCTAssertFalse(after.opens.contains { $0.noRebate })
            // 测试包没有百川，SDK 初始化失败后，按本次方案走第一条可用的 Universal Link。
            XCTAssertEqual(after.jumps.first, "universal_link")
            XCTAssertFalse(alert.exists)
            app.terminate()
        }
    }
}

extension PurchaseVisualReviewR1UITests: SearchResultsScrolling {
    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        node(app, id)
    }
}

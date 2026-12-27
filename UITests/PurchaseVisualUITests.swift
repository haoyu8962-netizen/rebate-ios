import XCTest

/// APP-06v-b 购买浮层（资金 / 归属页）：真实 App + DebugFakeTrade 既有场景（注入 visualCards 卡、把 link_id 换成场景名）。
/// 每条先真点、看回调效果（是否发新 open = 加载层是否出现、是否外跳 / 去搜索），再看主次外观；外观像素取按钮内左缘一点。
/// Android 评审抓过的：50303「稍后再试」只关弹窗、再点购买才发 open；去掉下架 toast 后搜索入口也要有可读的「商品已下架」；
/// 30153 类主【联系客服】次【仍去购买（无返利）】；比价改居中弹窗、主【看看相似商品】。
@MainActor
final class PurchaseVisualUITests: XCTestCase, ProductVisualUITest {
    private func card(_ link: String, _ id: String = "tb_coupon_range") throws -> [String: Any] {
        try visualCard(id, overrides: ["link_id": link])
    }

    private func buy(_ app: XCUIApplication) {
        node(app, "product.buy").tap()
    }

    /// b v2（T1）：等弹窗完全不透明（按钮可点 + 连续两帧颜色一致）再取色，判据见 PurchaseVisualButtonPixels。
    private func isBrand(_ app: XCUIApplication, _ element: XCUIElement, file: StaticString = #filePath,
                         line: UInt = #line) -> Bool {
        PurchaseVisualButtonPixels.isBrand(PurchaseVisualButtonPixels.stableFill(app, element, file: file, line: line))
    }

    /// 等待期内某元素始终不出现。
    private func stays(absent element: XCUIElement, for seconds: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if element.exists {
                return false
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return true
    }

    // MARK: - G-D09（50303）

    func test50303RetryLaterOnlyClosesAndNextBuySendsNewOpen() throws {
        let app = try launchProduct(card("t-503"))
        buy(app)
        let notice = node(app, "purchase.notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 10), "50303 没有弹窗")
        let later = notice.buttons["稍后再试"]
        XCTAssertTrue(later.exists, "主按钮文字「稍后再试」（card.retry_later）")
        XCTAssertFalse(notice.buttons["重试"].exists, "不再是「重试」")
        let noRebate = notice.buttons["仍去购买（无返利）"]
        XCTAssertTrue(noRebate.exists, "次按钮【仍去购买（无返利）】")
        XCTAssertLessThan(later.frame.minY, noRebate.frame.minY, "纵排：主在上")
        XCTAssertTrue(isBrand(app, later), "「稍后再试」是主按钮（品牌色底）")
        XCTAssertFalse(isBrand(app, noRebate), "【仍去购买（无返利）】是次按钮")
        later.tap()
        XCTAssertTrue(stays(absent: node(app, "purchase.opening"), for: 2.5), "「稍后再试」不能立即重发 open（不出加载层）")
        XCTAssertFalse(notice.exists, "弹窗已关、留在详情页")
        buy(app)
        XCTAssertTrue(node(app, "purchase.opening").waitForExistence(timeout: 5), "再点购买才发新一次 open")
        XCTAssertTrue(notice.waitForExistence(timeout: 10), "新一次 open 仍回 50303")
        notice.buttons["仍去购买（无返利）"].tap()
        XCTAssertTrue(node(app, "purchase.opening").waitForExistence(timeout: 5), "无返利购买发 open")
    }

    // MARK: - G-D08（30153 / 30103 / 30151；b v2 T3 补 30151 = 假服务 t-rebind）

    func testBlockedNoticePrimaryContactSecondaryNoRebate() throws {
        for scenario in ["t-blocked", "t-norebate", "t-rebind"] {
            let app = try launchProduct(card(scenario))
            buy(app)
            let notice = app.purchaseBlockedAlert
            XCTAssertTrue(notice.waitForExistence(timeout: 10), "\(scenario) 没有弹窗")
            let contact = notice.buttons["联系客服"].firstMatch
            let noRebate = notice.buttons["仍去购买（无返利）"].firstMatch
            XCTAssertTrue(contact.exists && noRebate.exists, "\(scenario)：两个按钮都在")
            XCTAssertLessThan(contact.frame.minY, noRebate.frame.minY, "\(scenario)：纵排，【联系客服】在上")
            // #24 test-change：系统警告框有三项，顺序与文案均取 D-09 定稿，最后一项只取消。
            let cancel = notice.buttons["先不买了"].firstMatch
            XCTAssertEqual(Set(notice.buttons.allElementsBoundByIndex.map(\.label)), ["联系客服", "仍去购买（无返利）", "先不买了"])
            XCTAssertTrue(cancel.isHittable)
            XCTAssertLessThan(noRebate.frame.minY, cancel.frame.minY, "\(scenario)：退出放在最后")
            XCTAssertFalse(notice.buttons["关闭"].exists, "无右上关闭")
            noRebate.tap()
            XCTAssertTrue(node(app, "purchase.opening").waitForExistence(timeout: 5), "\(scenario)：次按钮回调不变（无返利 open）")
            app.terminate()
        }
    }

    // #24 test-change：D-30。旧版比价对话框和无返利降级退出购买链路，价格变化仍须单独确认。
    func testSuccessfulZeroRetainsRebateAndOnlyPromptsForPriceChange() throws {
        let app = try launchProduct(card("t-pricegone"))
        buy(app)
        // #24 test-change：只匹配系统改价确认，不把底层商品或别的弹窗算作确认。
        let dialog = app.alerts["价格已变动"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 10), app.debugDescription)
        // #24 test-change：弹窗挡住下层两项操作。旁白可达性由 PurchaseModalAccessibilityTests 单独遍历。
        UIWait.until("变价弹窗先获得前景") { self.node(app, "purchase.dialog.cancel").isHittable }
        XCTAssertFalse(node(app, "product.askAI").isHittable, app.debugDescription)
        XCTAssertFalse(node(app, "product.buy").isHittable)
        XCTAssertFalse(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "无返利")).firstMatch.exists)
        XCTAssertFalse(dialog.buttons["仍去购买（无返利）"].exists)
        XCTAssertEqual(app.alerts.count, 1)
        XCTAssertFalse(app.alerts["该商品当前暂无返利，继续购买？"].exists)
        XCTAssertFalse(node(app, "purchase.compare").exists)
        let before = try PurchaseVisualLog.read(app)
        XCTAssertTrue(before.jumps.isEmpty)
        node(app, "purchase.dialog.cancel").tap()
        XCTAssertTrue(app.staticTexts["已取消购买，价格已更新为最新"].firstMatch.waitForExistence(timeout: 5))
        let after = try PurchaseVisualLog.read(app)
        XCTAssertEqual(after.opens.count, 1)
        XCTAssertTrue(after.jumps.isEmpty)
        UIWait.until("取消后恢复详情入口") { self.node(app, "product.askAI").isHittable }
        XCTAssertTrue(node(app, "product.buy").label.contains("1.23"))
        XCTAssertTrue(node(app, "product.info").label.contains("2.34"))
        XCTAssertFalse(node(app, "product.compareReason").exists)
    }

    // #24 test-change：D-35 c。详情保留标题，搜索移除下架卡，提示与搜相似只出现一次。

    func testOffShelfAfterOpenReplacesDetailAndRemovesSearchResult() throws {
        var app = try launchProduct(card("t-offshelf"))
        buy(app)
        let capsule = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "商品已下架"))
        XCTAssertTrue(capsule.firstMatch.waitForExistence(timeout: 10), "详情可读「商品已下架」")
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertEqual(capsule.count, 1, "只有卡上的状态，没有另一条「商品已下架」轻提示")
        XCTAssertFalse(node(app, "product.buy").exists)
        XCTAssertTrue(node(app, "product.stopped.title").label.contains("全脂纯牛奶"))
        XCTAssertTrue(node(app, "product.stopped.similar").isHittable)
        XCTAssertFalse(node(app, "product.header").exists)
        app.productBack.tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(node(app, "search.card.0").exists)
        app.terminate()

        app = try launchProduct(card("t-offshelf"))
        app.productBack.tap()
        let listCard = node(app, "search.card.0")
        XCTAssertTrue(listCard.waitForExistence(timeout: 10))
        let listBuy = listCard.buttons.matching(NSPredicate(format: "NOT (label CONTAINS %@)", "说明"))
        listBuy.element(boundBy: max(0, listBuy.count - 1)).tap()
        let state = app.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS %@", "商品已下架"))
        XCTAssertTrue(state.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(listCard.exists)
        XCTAssertFalse(node(app, "purchase.opening").exists)
        XCTAssertTrue(node(app, "product.stop.similar").isHittable)
        node(app, "product.stop.similar").tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(UIWait.until("搜索框使用原商品名", ceiling: 7) {
            (field.value as? String)?.contains("全脂纯牛奶") == true
        })
        XCTAssertFalse(node(app, "product.stop.banner").exists)
    }

    // MARK: - G-D11（未安装淘宝）

    func testTaobaoNotInstalledShowsBannerCopyButtonAndCopiedToast() throws {
        var app = try launchProduct(card("visual-link"), extra: ["-CouliFakeInstalled", "taobao=false"])
        buy(app)
        // #24 test-change：先看仅停留两秒的提示，再查常驻行。不能让两次串行等待把提示耗完。
        let copied = app.staticTexts["已复制淘口令"].firstMatch
        UIWait.until("复制成功轻提示「已复制淘口令」", ceiling: 10) { copied.exists }
        let banner = node(app, "purchase.notInstalled")
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "底栏上方常驻说明行")
        XCTAssertTrue(banner.label.contains("安装淘宝后下单才有返利"), "说明行文字：\(banner.label)")
        let buyButton = node(app, "product.buy")
        XCTAssertTrue(buyButton.label.hasPrefix("复制淘口令"), "主按钮【复制淘口令】：\(buyButton.label)")
        XCTAssertLessThan(banner.frame.maxY, buyButton.frame.minY + 1, "说明行在主按钮上方")
        XCTAssertTrue(copied.waitForNonExistence(timeout: 2.5), "复制成功提示应自行消失")
        XCTAssertTrue(banner.exists, "轻提示消失后说明行仍在（常驻）")
        app.terminate()

        app = try launchProduct(card("t-noinst"), extra: ["-CouliFakeInstalled", "taobao=false"])
        buy(app)
        // 仅 scheme 的方案执行完后才出现安装提示。固定等两秒只看到了请求前的「领券购买」。
        let install = node(app, "product.buy")
        let unexpected = app.staticTexts["已复制淘口令"].firstMatch
        UIWait.until("无口令方案执行完显示安装提示", ceiling: 10) {
            XCTAssertFalse(unexpected.exists, "没有复制步骤不得出现成功提示")
            return install.exists && install.label.contains("安装淘宝后下单才有返利")
        }
        XCTAssertFalse(install.label.hasPrefix("复制淘口令"), "没有口令步骤：不能出【复制淘口令】")
        XCTAssertFalse(node(app, "purchase.notInstalled").exists, "只有口令已复制才有常驻行")
        XCTAssertFalse(app.staticTexts["已复制淘口令"].exists, "没复制不能说已复制")
    }
}

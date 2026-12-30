import XCTest

/// APP-08v-b 订单详情真点（真实 App + 假服务 + `debug.order.log`）：所有资金 / 写动作按钮与查看类入口从真实控件点击出发，
/// 断言精确路由、参数与次数（brief §4.4；G-O06 挪位置后落点与次数不变）；G-O08 未知状态；读屏顺序（规格 §6「状态 → 金额 → 原因 →
/// 按钮」）；Android b r1 S2-2（申诉进度与按钮边缘错投）、S2-3（页底安全区；第 4 批新稿整页无底栏）。
@MainActor
final class OrderDetailVisualUITests: XCTestCase, OrderVisualUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// 列表只放这一单（报文取详情本身的列表字段），真点进详情。
    private func launchDetail(_ detail: [String: Any], extra: [String] = []) throws -> XCUIApplication {
        let id = try XCTUnwrap(detail["order_id"] as? String)
        let page: [String: Any] = ["items": [detail], "next_cursor": NSNull(), "earliest_visible_date": NSNull()]
        let app = try launchOrders(list: ["self": page], details: [id: detail], expect: id, extra: extra)
        try requireLog(app)
        openDetail(app, id)
        return app
    }

    private func launchDetail(_ name: String, change: [String: Any] = [:]) throws -> XCUIApplication {
        try launchDetail(detail(name).merging(change) { $1 })
    }

    /// 真点一个元素，返回这次点击新增的记录。
    private func press(_ app: XCUIApplication, _ element: XCUIElement, edge: UIRectEdge? = nil) -> [String] {
        let before = log(app).count
        if let edge {
            tapEdge(element, edge)
        } else {
            element.tap()
        }
        waitLog(app, beyond: before)
        return Array(log(app).dropFirst(before))
    }

    /// 【刷新】的固定观察窗口（秒）。点击后不看「记录一变就截取」，而是固定等满这么久再数 `request:` 条数，把迟到的重发也收进来。
    /// 上限推算：假服务回答延迟 0.3 秒（DebugOrderVisual）；产品侧刷新没有防抖，网络层读接口只在超时 / 断连时自动重试 1 次、退避 0.5 秒
    /// （RetryPolicy.readBackoffMillis），一次刷新最晚约 0.3 + 0.5 + 0.3 = 1.1 秒内发完全部请求。取 3 秒（≥ 2.5 秒且明显大于该上限）。
    private static let refreshWindow: TimeInterval = 3.0

    /// 真点之后固定等满 `window` 秒，返回这段时间新增的全部记录（不因记录先变化而提前截取）。
    /// `taps` > 1：一次手势里连点多下（相邻两下约 0.1 秒，第二下起落在首个请求在途期间）。
    private func pressAndHold(_ app: XCUIApplication, _ element: XCUIElement, window: TimeInterval,
                              taps: Int = 1) -> [String] {
        let before = log(app).count
        let start = Date()
        if taps > 1 {
            element.tap(withNumberOfTaps: taps, numberOfTouches: 1)
        } else {
            element.tap()
        }
        let rest = window - Date().timeIntervalSince(start)
        if rest > 0 {
            Thread.sleep(forTimeInterval: rest)
        }
        return Array(log(app).dropFirst(before))
    }

    private func button(_ app: XCUIApplication, _ action: String) -> XCUIElement {
        node(app, "orderDetail.action.\(action)")
    }

    // MARK: - 资金 / 写动作按钮（逐个真点）

    /// 第 4 批新稿：【去提现】改为状态卡入口行「查看余额与提现」，去向与次数不变。
    func testWalletEntryRowOpensWithdrawOnce() throws {
        let app = try launchDetail("detail_settled")
        let row = button(app, "withdraw")
        XCTAssertEqual(row.label, "查看余额与提现", "入口行文案（草稿键 order_detail.wallet_entry）")
        let added = press(app, row)
        XCTAssertEqual(added.filter { $0.hasPrefix("route:") }, ["route:Withdraw"], "提现入口行 → Withdraw {}，一次")
    }

    func testAppealInCardOpensAppealOnce() throws {
        let app = try launchDetail("detail_blacklist")
        let added = press(app, button(app, "appeal"))
        XCTAssertEqual(added.filter { $0.hasPrefix("route:") }, ["route:Appeal"], "【去申诉】→ Appeal {}")
    }

    /// 扣回 PUNISH：【联系客服】走统一客服出口一次；【查看流水】→ Ledger；两者都在卡内、各一次。
    func testContactServiceAndLedgerInCard() throws {
        let app = try launchDetail("detail_clawed_two")
        var added = press(app, button(app, "contact_cs"))
        XCTAssertEqual(added.filter { $0.hasPrefix("cs:") || $0.hasPrefix("route:") }, ["cs:OrderDetail"],
                       "【联系客服】→ 统一客服出口一次")
        app.terminate()
        let again = try launchDetail("detail_clawed_two")
        added = press(again, button(again, "ledger"))
        XCTAssertEqual(added.filter { $0.hasPrefix("route:") }, ["route:Ledger"], "【查看流水】→ Ledger {}")
    }

    /// reason.action 的 CLAIM / REAUTH（测试内派生：失效单下发两个动作）：负责人 2026-12-18 不做找回订单，CLAIM 和不认识的动作一样忽略——
    /// 卡内没有 claim 按钮，【去授权】补位为唯一按钮 → AuthManage；页尾「订单帮助」行（orderDetail.help，UI-r3 statement.js orderPage
    /// 底部 row('issues', '订单帮助')）照旧，是订单帮助的唯一入口。
    func testClaimIgnoredAndReauthRoutes() throws {
        let app = try launchDetail("detail_no_rebate", change: ["reason_action": ["CLAIM", "REAUTH"]])
        let reauth = button(app, "reauth")
        XCTAssertTrue(reauth.waitForExistence(timeout: 10), "【去授权】卡内按钮存在")
        XCTAssertFalse(button(app, "claim").exists, "CLAIM 不出按钮")
        XCTAssertTrue(node(app, "orderDetail.help").exists, "页尾订单帮助行仍在")
        let added = press(app, reauth)
        XCTAssertEqual(added.filter { $0.hasPrefix("route:") }, ["route:AuthManage"], "【去授权】")
        XCTAssertFalse(added.contains("route:FindOrder"), "不打开 FindOrder")
        app.terminate()
    }

    // MARK: - 未知状态（G-O08）

    /// 下发了 CLAIM / REAUTH / APPEAL / CONTACT_CS 的未知状态：一个写动作都没有；【刷新】复用 getOrder 同一路径、一次点击一次请求；
    /// 在途置灰期间再点不产生新请求；「查看流水」→ Ledger。
    /// 测试 b v2（实现交回 T1）：点击后固定观察 `refreshWindow` 秒再数请求（原先记录一变再等 0.3 秒就截取，1 秒后的重发落在窗口外）。
    func testUnknownStatusOnlyRefreshAndLedgerLink() throws {
        let app = try launchDetail("detail_unknown")
        for action in ["claim", "reauth", "appeal", "contact_cs", "withdraw", "ledger"] {
            XCTAssertFalse(button(app, action).exists, "未知状态不显示 \(action)")
        }
        let refresh = node(app, "orderDetail.refresh")
        XCTAssertTrue(refresh.exists, "【刷新】存在")
        // 进详情时的首次加载可能还没落记录：先等它静下来，免得算进刷新这一次
        Thread.sleep(forTimeInterval: Self.refreshWindow)
        let added = pressAndHold(app, refresh, window: Self.refreshWindow)
        XCTAssertEqual(added.filter { $0.hasPrefix("request:") }, ["request:GET /v1/orders/M"],
                       "刷新一次 = getOrder 恰好一次（点击后固定观察 \(Self.refreshWindow) 秒）：\(added)")
        XCTAssertTrue(added.filter { $0.hasPrefix("route:") }.isEmpty, "刷新不跳转")
        // 在途置灰：一次连点三下（后两下落在首个请求在途、按钮置灰期间），整个窗口内仍只有一次 getOrder
        XCTAssertTrue(refresh.isEnabled, "上一次刷新结束后【刷新】恢复可点")
        let twice = pressAndHold(app, refresh, window: Self.refreshWindow, taps: 3)
        XCTAssertEqual(twice.filter { $0.hasPrefix("request:") }, ["request:GET /v1/orders/M"],
                       "在途置灰期间再点不产生新请求（连点三下 = getOrder 恰好一次）：\(twice)")
        XCTAssertTrue(twice.filter { $0.hasPrefix("route:") }.isEmpty, "刷新不跳转")
        let link = press(app, node(app, "orderDetail.ledgerLink"))
        XCTAssertEqual(link.filter { $0.hasPrefix("route:") }, ["route:Ledger"], "「查看流水」→ Ledger {}")
        XCTAssertTrue(link.filter { $0.hasPrefix("request:") }.isEmpty, "「查看流水」不发 getOrder")
    }

    // MARK: - 查看类入口

    /// 页尾「订单帮助」（UI-r3 statement.js orderPage 末尾 row('issues', '订单帮助')；负责人 2026-12-18 不做找回订单）：
    /// 普通状态与未知状态都有；真点一次 → 只发一次 Help 路由、不带参数（契约 Help 只收 article_id），不发请求、不走客服。
    func testHelpCardOpensHelpOnceWithoutParams() throws {
        for name in ["detail_estimated", "detail_unknown"] {
            let app = try launchDetail(name)
            let help = node(app, "orderDetail.help")
            XCTAssertTrue(help.waitForExistence(timeout: 10), "\(name) 页尾有订单帮助")
            XCTAssertEqual(help.label, "订单帮助", "\(name) 读屏名称")
            let added = press(app, help)
            XCTAssertEqual(added.filter { $0.hasPrefix("route:") }, ["route:Help"], "\(name) 订单帮助 → Help {}，一次")
            XCTAssertTrue(added.filter { $0.hasPrefix("cs:") || $0.hasPrefix("request:") }.isEmpty,
                          "\(name) 不走客服、不发请求：\(added)")
            app.terminate()
        }
    }

}

extension OrderDetailVisualUITests {
    /// BR-TEXT-03「比价说明入口」：「查看说明」先出系统中等高度半屏摘要；关闭不导航、可再次打开；【查看完整说明】才打开配置的文章，一次。
    /// 半屏盖着时底层的 `debug.order.log` 可能读不到：基线在打开前取，半屏收起后再读；记录只增不减，期间误发的路由收起后仍能查到。
    func testViewHelpOpensConfiguredArticle() throws {
        let app = try launchDetail("detail_settled")
        let before = routes(app)
        XCTAssertEqual(before, ["route:OrderDetail?order_id=H"], "前提：只从列表进了这笔订单")

        try openCompareSummary(app)
        try saveCompareSummary(app, name: "OrderCompareSummary")
        node(app, "orderDetail.compare.close").tap()
        try waitCompareSummaryClosed(app)
        XCTAssertEqual(routes(app), before, "点「查看说明」只出摘要，关闭也不导航")
        XCTAssertFalse(node(app, "h5.container").exists, "关闭后没有打开文章")
        XCTAssertTrue(node(app, "orderDetail.product").exists, "关闭后仍在这笔订单")

        try openCompareSummary(app)
        let article = node(app, "orderDetail.compare.article")
        XCTAssertEqual(article.label, "查看完整说明")
        article.tap()
        XCTAssertTrue(node(app, "h5.container").waitForExistence(timeout: 10), "【查看完整说明】打开帮助文章页")
        try waitCompareSummaryClosed(app)
        let added = Array(routes(app).dropFirst(before.count))
        XCTAssertEqual(added, ["route:Help?article_id=example-article-one"], "两次打开摘要、一次点文章，总共只跳转一次")
    }

    func testOnlyTagAndSummaryRemainUsableAtLargeText() throws {
        let order = try detail("detail_price_compare_risk").merging(["is_price_compare": true]) { $1 }
        let app = try launchDetail(order, extra: ["-CouliDebugLayoutWidth", "320",
                                                  "-UIPreferredContentSizeCategoryName",
                                                  "UICTContentSizeCategoryAccessibilityL"])
        let tag = node(app, "orderDetail.compareTag")
        XCTAssertTrue(tag.waitForExistence(timeout: 5))
        XCTAssertEqual(tag.label, "比价订单")
        let help = node(app, "orderDetail.viewHelp")
        XCTAssertTrue(help.isHittable)
        XCTAssertGreaterThanOrEqual(help.frame.height, 43.5)
        XCTAssertFalse(help.frame.intersects(tag.frame))
        help.tap()
        let close = node(app, "orderDetail.compare.close")
        let article = node(app, "orderDetail.compare.article")
        XCTAssertTrue(UIWait.until("大字下摘要的关闭和文章都能操作", ceiling: 5) {
            close.exists && close.isHittable && article.exists && article.isHittable
        })
        XCTAssertTrue(app.staticTexts["什么是比价订单"].firstMatch.exists)
        XCTAssertEqual(article.label, "查看完整说明")
        try saveCompareSummary(app, name: "OrderCompareSummary-Large")
        close.tap()
        try waitCompareSummaryClosed(app)
        XCTAssertTrue(help.isHittable)
        XCTAssertEqual(routes(app).count, 1)
    }

    private func saveCompareSummary(_ app: XCUIApplication, name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["COULI_SHOT_DIR"], !dir.isEmpty else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
        try app.screenshot().pngRepresentation.write(to: url)
    }

    /// 点「查看说明」并核对摘要：标题、正文（BR-TEXT-14 表 C `order_detail.price_compare.*`）、两个按钮，且不是整屏。
    private func openCompareSummary(_ app: XCUIApplication) throws {
        let entry = node(app, "orderDetail.viewHelp")
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "没有「查看说明」")
        entry.tap()
        XCTAssertTrue(node(app, "orderDetail.compare.summary").waitForExistence(timeout: 5), "点「查看说明」先出摘要")
        let title = app.staticTexts["什么是比价订单"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 3), "摘要标题")
        let body = "当平台判定这笔订单属于比价订单时，返利会按平台规则降低或不予返利，是否构成比价以平台判定为准。"
        XCTAssertTrue(app.staticTexts[body].firstMatch.exists, "摘要正文")
        for id in ["orderDetail.compare.close", "orderDetail.compare.article"] {
            XCTAssertTrue(UIWait.until("摘要里的 \(id) 不可点", ceiling: 5) {
                self.node(app, id).exists && self.node(app, id).isHittable
            })
        }
        XCTAssertGreaterThan(title.frame.minY, app.frame.height * 0.3, "摘要是中等高度半屏，不是整屏")
    }

    /// 等摘要收起、记录重新可读，再留 1 秒收进迟到或重复的跳转。
    private func waitCompareSummaryClosed(_ app: XCUIApplication) throws {
        XCTAssertTrue(node(app, "orderDetail.compare.summary").waitForNonExistence(timeout: 5), "摘要没有收起")
        try requireLog(app)
        Thread.sleep(forTimeInterval: 1)
    }

    func testViewProductOpensProductDetailWithPlatformAndKeyOnly() throws {
        let app = try launchDetail("detail_estimated")
        let added = press(app, node(app, "orderDetail.viewProduct"))
        XCTAssertEqual(
            added.filter { $0.hasPrefix("route:") },
            ["route:ProductDetail?platform=jd&product_key=fixture:C"]
        )
    }

    func testAskAIOpensAgentChatWithOrderContext() throws {
        let app = try launchDetail("detail_estimated")
        let ask = node(app, "orderDetail.askAI")
        XCTAssertTrue(ask.waitForExistence(timeout: 5), "「问 AI 这笔订单」是状态卡入口行（第 4 批新稿）")
        let added = press(app, ask)
        XCTAssertEqual(added.filter { $0.hasPrefix("route:") }, ["route:AgentChat?context.order_id=C"],
                       "AgentChat 带订单 context，不自动发送")
        // 评审 r1 S2-4：上面的记录在 Router 判定之前写下；这里看判定之后的落地——Tab 切到「AI 助手」、详情出栈。
        // 参数里的 order_id 界面上看不到（AgentChat 消费 context 属 APP-10），由进程内 OrderDetailVisualReviewR1Tests 读 Router.tabRoot 断言。
        let agentTab = ShellTabBar.button(app, "AI 助手")
        let landed = NSPredicate(format: "isSelected == true")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: landed, evaluatedWith: agentTab)], timeout: 5), .completed,
                       "Router 放行：Tab 切到「AI 助手」")
        XCTAssertFalse(node(app, "orderDetail.product").exists, "详情已出栈")
    }

    func testCopyWritesOrderNumberOnceWithoutNavigation() throws {
        let app = try launchDetail("detail_estimated")
        let added = press(app, node(app, "orderDetail.product").descendants(matching: .any)["order.copy"].firstMatch)
        XCTAssertEqual(added.filter { $0.hasPrefix("copy:") }, ["copy:305678901234"])
        XCTAssertTrue(added.filter { $0.hasPrefix("route:") }.isEmpty)
    }

    /// Android b r1 S2-2：申诉中 + 服务端下发 CONTACT_CS——进度链接下缘、按钮上缘各自真点只落到自己的出口。
    func testAppealProgressAndButtonEdgesHitTheirOwnExit() throws {
        let app = try launchDetail("detail_appeal_pending", change: ["reason_action": ["CONTACT_CS"]])
        let progress = node(app, "orderDetail.appealProgress")
        let contact = button(app, "contact_cs")
        XCTAssertGreaterThanOrEqual(progress.frame.height, 43.5)
        XCTAssertGreaterThanOrEqual(contact.frame.height, 43.5)
        XCTAssertLessThanOrEqual(progress.frame.maxY, contact.frame.minY + 0.5, "两个命中区不重叠")
        let first = press(app, progress, edge: .bottom)
        XCTAssertEqual(first.filter { $0.hasPrefix("route:") || $0.hasPrefix("cs:") }, ["route:Appeal"],
                       "进度链接下缘 → Appeal")
        app.terminate()
        let again = try launchDetail("detail_appeal_pending", change: ["reason_action": ["CONTACT_CS"]])
        let second = press(again, button(again, "contact_cs"), edge: .top)
        XCTAssertEqual(second.filter { $0.hasPrefix("route:") || $0.hasPrefix("cs:") }, ["cs:OrderDetail"],
                       "按钮上缘 → 客服")
    }

    // MARK: - 读屏 / 安全区

    /// 读屏顺序（第 4 批新稿）：返回 → 标题 → 眼睛（首行「订单状态」小字读屏隐藏，眼睛在其行尾、位于状态标题之上）→ 状态标题 →
    /// 返利大金额 → 实付小字 → 原因区 heading → 卡内按钮 → 问 AI 入口行（状态卡底部）→ 商品卡 → 页尾「订单帮助」（UI-r3 orderPage 末行）。
    func testReadingOrderStatusAmountReasonButton() throws {
        let app = try launchDetail("detail_blacklist")
        let items = try readingOrder(app)
        keep(items, "detail-reading-order")
        let title = index(items, "页面标题") { $0.label == "订单详情" }
        let status = index(items, "状态标题") { $0.id == "orderDetail.status" }
        let eye = index(items, "眼睛") { $0.id == "order.mask" }
        let rebate = index(items, "返利金额") { $0.label.contains("返利") && $0.label.contains("¥0") }
        let paid = index(items, "实付") { $0.label.contains("¥129") }
        let heading = index(items, "为什么没返利？") { $0.label == "为什么没返利？" }
        let appeal = index(items, "【去申诉】") { $0.id == "orderDetail.action.appeal" }
        let product = index(items, "商品") { $0.label.contains("剃须刀") }
        let ask = index(items, "问问 AI") { $0.id == "orderDetail.askAI" }
        let help = index(items, "订单帮助") { $0.id == "orderDetail.help" }
        let order = [title, eye, status, rebate, paid, heading, appeal, ask, product, help]
        XCTAssertEqual(order, order.sorted(), "读屏顺序：眼睛 → 状态 → 金额 → 原因 → 按钮 → 问 AI → 商品 → 页尾订单帮助")
        XCTAssertTrue(items[heading].type == .staticText || items[heading].type == .other)
    }

    /// Android b r1 S2-3：页面滚到底，最后一张卡（第 4 批新稿：订单进度卡之后的页尾「订单帮助」卡，UI-r3 statement.js orderPage
    /// 末尾）完整在主屏指示条之上；订单进度卡在它之上。
    func testLastCardStaysAboveHomeIndicatorWithoutBottomBar() throws {
        let app = try launchDetail("detail_reviewing")
        XCTAssertFalse(node(app, "orderDetail.action.withdraw").exists, "前提：审核中没有提现入口行")
        for _ in 0..<4 {
            app.swipeUp()
        }
        Thread.sleep(forTimeInterval: 0.8)
        let timeline = node(app, "orderDetail.timeline")
        let help = node(app, "orderDetail.help")
        XCTAssertTrue(timeline.exists, "订单进度卡存在")
        XCTAssertTrue(help.exists, "页尾订单帮助卡是末卡")
        XCTAssertLessThanOrEqual(timeline.frame.maxY, help.frame.minY + 0.5, "订单进度卡在订单帮助之上")
        let window = app.windows.firstMatch.frame
        let insetBottom = window.maxY - 34
        XCTAssertLessThanOrEqual(help.frame.maxY, insetBottom + 0.5,
                                 "末卡底边在安全区之上（\(help.frame) / \(window)）")
    }
}

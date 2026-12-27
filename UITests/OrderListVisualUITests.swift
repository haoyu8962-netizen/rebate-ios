import XCTest

/// APP-08v-a 订单列表真机行为（真实 App + 假服务 + `debug.order.log`）：读屏顺序与读名（brief §4.2）、
/// 所有入口从真实控件点击出发断言精确路由与参数（§4.4，APP-08 共性第 12、18 条）、命中区上下缘真点（§4.3）、金额隐藏读法（G21）；
/// 第 4 批新稿：右上搜索 / 订单帮助、状态系统下拉、长按复制。
@MainActor
final class OrderListVisualUITests: XCTestCase, OrderVisualUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func list(_ selfPage: String = "list_self") throws -> [String: Any] {
        try ["self": listPage(selfPage), "share": listPage("list_share"),
             "cursor:visual-next-2": listPage("list_self_empty")]
    }

    /// 子 Tab「自购订单」在读屏树里的项：已换系统分段，段文字上的标识 orders.tab.self 能否传到系统段按钮未验证——
    /// 先认标识，认不到就认分段里名为「自购订单」的段按钮（SegmentedTab 同一读法）。
    static func isSelfScopeTab(_ item: ProductVisualA11yItem) -> Bool {
        item.id == "orders.tab.self" || (item.type == .button && item.label == "自购订单")
    }

    /// 读屏（第 4 批新稿）：标题「我的订单」→ 右上 搜索 → 眼睛 → 订单帮助 → 子 Tab（选中）→ 状态 / 平台 / 月份下拉 → 卡片整卡一项
    /// （平台、商品名、件数、完整单号、实付与返利、状态；平台只读一次）。卡上没有【复制】停留点（复制是整卡项的自定义动作 + 长按菜单）；
    /// 默认没有搜索框。
    func testReadingOrderAndCardIsOneItem() throws {
        let app = try launchOrders(list: list(), expect: "A")
        let items = try readingOrder(app)
        keep(items, "orders-reading-order")
        let title = index(items, "标题「我的订单」") { $0.label == "我的订单" }
        let search = index(items, "右上搜索") { $0.id == "orders.searchToggle" }
        let eye = index(items, "眼睛") { $0.id == "order.mask" }
        let help = index(items, "订单帮助") { $0.id == "orders.findEntry" }
        let tab = index(items, "子 Tab 自购") { Self.isSelfScopeTab($0) }
        let status = index(items, "状态下拉") { $0.id == "orders.filter.status" }
        let platform = index(items, "平台筛选") { $0.id == "orders.filter.platform" }
        let month = index(items, "月份筛选") { $0.id == "orders.filter.month" }
        let card = index(items, "卡片 A") { $0.label.contains("纯牛奶") }
        let order = [title, search, eye, help, tab, status, platform, month, card]
        XCTAssertEqual(order.sorted(), order, "读屏顺序")
        XCTAssertFalse(items.contains { $0.id == "orders.search" }, "默认没有搜索框（点右上搜索才展开）")
        XCTAssertFalse(items.contains { $0.id == "order.copy" }, "卡上没有【复制】停留点")
        let cardLabel = items[card].label
        for part in ["淘宝", "纯牛奶", "件数 2", "3741234567890123456", "¥45.6", "¥1.23", "已付款"] {
            XCTAssertTrue(cardLabel.contains(part), "整卡一项读出「\(part)」：\(cardLabel)")
        }
        XCTAssertEqual(occurrences("淘宝", in: cardLabel), 1, "平台图标不重复播报：\(cardLabel)")
        XCTAssertEqual(node(app, "orders.filter.platform").value as? String, "已收起", "筛选读出展开状态")
        XCTAssertEqual(node(app, "orders.searchToggle").value as? String, "已收起", "右上搜索读出展开状态")
    }

    /// 置顶帮助行（G-O04）：读屏里在标题之后、子 Tab 之前；右上订单帮助不存在；整行左右两端真点都到 `Help {}`，各一次、不多发订单请求
    /// （第 4 批新稿：UI-r3 pages.csv「新稿无找回入口，保留历史链接兼容」，入口改为订单帮助）。
    func testPinnedRowBothEdgesOpenHelpOnly() throws {
        for edge in [UIRectEdge.left, .right] {
            let app = try launchOrders(list: list("list_self_pinned"), expect: "A")
            try requireLog(app)
            XCTAssertFalse(node(app, "orders.findEntry").exists, "置顶时右上入口不在")
            let row = node(app, "orders.findPinned")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "置顶行存在")
            let items = try readingOrder(app)
            let pinned = index(items, "置顶行") { $0.id == "orders.findPinned" }
            let tab = index(items, "子 Tab") { Self.isSelfScopeTab($0) }
            XCTAssertLessThan(pinned, tab, "读屏：置顶行在子 Tab 前")
            let before = log(app)
            tapEdge(row, edge)
            waitLog(app, beyond: before.count)
            let added = Array(log(app).dropFirst(before.count))
            XCTAssertEqual(added.filter { $0.hasPrefix("route:") }, ["route:Help"], "置顶行 \(edge) 端 → Help {}")
            XCTAssertTrue(added.filter { $0.hasPrefix("request:") }.isEmpty, "点订单帮助不多发订单请求")
            app.terminate()
        }
    }

    /// 不置顶：右上「订单帮助」图标（命中 ≥ 44）→ `Help {}`（同一去向、无参数）。
    func testTopRightHelpEntryOpensHelp() throws {
        let app = try launchOrders(list: list(), expect: "A")
        try requireLog(app)
        XCTAssertFalse(node(app, "orders.findPinned").exists, "不置顶时没有置顶行")
        let entry = node(app, "orders.findEntry")
        XCTAssertGreaterThanOrEqual(entry.frame.width, 43.5, "订单帮助命中宽 ≥ 44")
        XCTAssertGreaterThanOrEqual(entry.frame.height, 43.5, "订单帮助命中高 ≥ 44")
        let before = log(app).count
        entry.tap()
        waitLog(app, beyond: before)
        XCTAssertEqual(routes(app), ["route:Help"])
    }

    /// 整卡 → `OrderDetail {order_id}`；复制在长按菜单：长按 A 出「复制订单号 {完整单号}」，真点只写一次剪贴板、不打开详情。
    func testCardOpensDetailAndLongPressCopyDoesNotPassThrough() throws {
        let app = try launchOrders(list: list(), expect: "A")
        try requireLog(app)
        let card = node(app, "order.card.A")
        XCTAssertFalse(card.descendants(matching: .any)["order.copy"].firstMatch.exists, "卡上没有【复制】按钮")
        var before = log(app).count
        card.press(forDuration: 1.2)
        let copy = copyMenuItem(app)
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "长按出复制菜单")
        XCTAssertTrue(copy.label.contains("3741234567890123456"), "菜单读出本行完整单号：\(copy.label)")
        copy.tap()
        waitLog(app, beyond: before)
        XCTAssertEqual(log(app).filter { $0.hasPrefix("copy:") }, ["copy:3741234567890123456"], "复制原文一次")
        XCTAssertTrue(routes(app).isEmpty, "复制不穿透到整卡（不打开详情）")

        before = log(app).count
        card.tapCardBody()
        waitLog(app, beyond: before)
        XCTAssertEqual(routes(app), ["route:OrderDetail?order_id=A"], "整卡 → OrderDetail {order_id}")
    }

    /// 状态改为系统下拉：真点状态下拉下缘打开菜单、选「预估中」→ 按 status_group=estimating 请求，不错投到平台半屏；
    /// 平台下拉上缘真点打开平台半屏（§9 风险 1：相邻目标各自生效）。
    func testStatusPickerAndFilterEdgesHitTheirOwnTarget() throws {
        let app = try launchOrders(list: list(), expect: "A")
        try requireLog(app)
        restoreDefaultsAtTeardown(app)
        let status = node(app, "orders.filter.status")
        let filter = node(app, "orders.filter.platform")
        XCTAssertGreaterThanOrEqual(status.frame.height, 43.5, "状态下拉命中区 ≥ 44")
        XCTAssertGreaterThanOrEqual(filter.frame.height, 43.5, "平台筛选命中区 ≥ 44")
        XCTAssertTrue(status.frame.intersection(filter.frame).width < 1, "状态与平台命中区不重叠")
        let before = log(app).count
        tapEdge(status, .bottom)
        let option = statusOption(app, "estimating")
        XCTAssertTrue(option.waitForExistence(timeout: 5), "状态下拉下缘 → 打开系统菜单")
        XCTAssertFalse(node(app, "orders.option.taobao").exists, "没有错投到平台筛选")
        option.tap()
        waitLog(app, beyond: before)
        XCTAssertTrue(requests(app).last?.contains("status_group=estimating") == true, "选预估中 → \(requests(app))")
        tapEdge(filter, .top)
        XCTAssertTrue(node(app, "orders.option.taobao").waitForExistence(timeout: 5), "平台筛选上缘 → 打开平台半屏")
    }

    /// 右上搜索（新稿没有常驻搜索框）：默认没有框；点开才出现并弹键盘；没有搜索词时再点收起、键盘收回；
    /// 收起后滚动列表、进详情再返回都不弹键盘、不自己展开（OrdersScreen.searchToggle：只在点击时聚焦）。
    func testSearchToggleOpensOnlyOnTapAndNeverPopsKeyboardAfterScrollOrBack() throws {
        // 补 A 的详情报文：只给列表时详情页是「内容不存在」，等不到 orderDetail.product。取与列表卡 A 同单（同标题、同单号）的
        // detail_price_compare_risk；这条用例只看键盘与搜索框，详情内容不参与断言。
        let app = try launchOrders(list: list(), details: ["A": detail("detail_price_compare_risk")], expect: "A")
        let toggle = node(app, "orders.searchToggle")
        let field = app.textFields["orders.search"]
        XCTAssertFalse(field.exists, "默认没有搜索框")
        XCTAssertGreaterThanOrEqual(toggle.frame.height, 43.5, "右上搜索命中 ≥ 44")
        XCTAssertGreaterThanOrEqual(toggle.frame.width, 43.5, "右上搜索命中 ≥ 44")
        toggle.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "点右上搜索展开搜索框")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "展开即聚焦、弹键盘")
        XCTAssertEqual(toggle.value as? String, "已展开", "右上搜索读出已展开")
        toggle.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "没有搜索词时再点收起")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "收起后键盘收回")
        app.swipeUp()
        app.swipeDown()
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertFalse(keyboardShown(app), "收起后滚动不弹键盘")
        XCTAssertFalse(field.exists, "收起后滚动不自己展开")
        openDetail(app, "A")
        // #24 test-change：按系统导航栏查返回键，英文系统也能执行，不能误点页面里的其他按钮。
        let bar = app.navigationBars["订单详情"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertEqual(bar.buttons.count, 1)
        let back = bar.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "详情页头有返回")
        back.tap()
        XCTAssertTrue(node(app, "order.card.A").waitForExistence(timeout: 10), "返回列表")
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertFalse(keyboardShown(app), "从详情返回不弹键盘")
        XCTAssertFalse(field.exists, "从详情返回搜索框仍收起")
    }

    // #24 test-change：经系统返回订单列表，保留选中的订单状态，避免切回全部订单。
    func testDetailSystemBackKeepsActiveFilter() throws {
        let app = try launchOrders(list: list(), details: ["A": detail("detail_price_compare_risk")], expect: "A")
        try requireLog(app)
        restoreDefaultsAtTeardown(app)
        let before = log(app).count
        XCTAssertTrue(pickStatus(app, "estimating"))
        waitLog(app, beyond: before)
        let status = node(app, "orders.filter.status")
        UIWait.until("状态筛选生效") { status.label.contains("预估中") }
        openDetail(app, "A")
        let bar = app.navigationBars["订单详情"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.buttons.firstMatch.tap()
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        XCTAssertTrue(status.label.contains("预估中"), status.label)
        // 详情的 GET /v1/orders/A 是独立请求，只查最后一次列表条件。
        let lastList = requests(app).last { $0.hasPrefix("request:GET /v1/orders?") }
        XCTAssertTrue(lastList?.contains("status_group=estimating") == true, "\(requests(app))")
    }

    /// 金额隐藏：读屏读「金额已隐藏」，不读返利原数；实付照读（G21）。先正后反。
    func testHiddenAmountsAreReadAsHidden() throws {
        let app = try launchOrders(list: list(), expect: "A")
        let card = node(app, "order.card.A")
        XCTAssertTrue(try readingOrder(app).contains { $0.label.contains("¥1.23") }, "前提：未隐藏时读出返利")
        restoreDefaultsAtTeardown(app, maskLabel: node(app, "order.mask").label)
        node(app, "order.mask").tap()
        Thread.sleep(forTimeInterval: 0.8)
        let items = try readingOrder(app)
        keep(items, "orders-hidden")
        XCTAssertFalse(items.contains { $0.label.contains("¥1.23") }, "隐藏后不读返利原数")
        XCTAssertTrue(items.contains { $0.label.contains("金额已隐藏") }, "读「金额已隐藏」")
        XCTAssertTrue(items.contains { $0.label.contains("¥45.6") }, "实付不隐藏")
        XCTAssertTrue(card.exists)
    }

    /// v3（评审 r1 S2-3）：系统字号 AX3（UICTContentSizeCategoryAccessibilityExtraLarge）、14 个月（独立 fixture month_options_long）——
    /// 月份半屏放不下：最后一项起初不在屏内，在半屏里真拖动到完整在屏内、命中 ≥ 44，真点选中 → 第一页请求只发一次且按 paid_month=2025-09、半屏关。
    func testMonthSheetAtAX3ScrollsToLastMonthAndSelects() throws {
        let app = try launchOrders(
            list: ["self": listPage("month_options_long"), "share": listPage("list_share"),
                   "cursor:visual-next-2": listPage("list_self_empty")], expect: "A",
            extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityExtraLarge"]
        )
        try selectLastOption(app, filter: "month", last: "2025-09", query: "paid_month=2025-09", mustScroll: true)
    }

    /// v3（评审 r1 S2-3）：AX3 下平台半屏最后一项（拼多多）——平台选项固定 4 项，竖屏手机放得下（放不下的滚动由进程内
    /// `testPlatformSheetOnShortWindowScrollsToLast` 用矮窗口证明）；需要时拖到屏内，真点选中 → 第一页请求只发一次且按 platform=pdd、半屏关。
    func testPlatformSheetAtAX3LastOptionSelects() throws {
        let app = try launchOrders(
            list: list(), expect: "A",
            extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityExtraLarge"]
        )
        try selectLastOption(app, filter: "platform", last: "pdd", query: "platform=pdd", mustScroll: false)
    }

    /// 打开半屏，必要时在半屏区域里真拖动（坐标拖动，不依赖会滚出屏的元素）直到最后一项完整在屏内，再真点。
    /// 请求断言只看第一页（不带 cursor）：选中后生产执行器自动翻页属正常行为；上一用例留下的恢复条件（如分组）不影响判断。
    private func selectLastOption(_ app: XCUIApplication, filter: String, last id: String, query: String,
                                  mustScroll: Bool) throws {
        try requireLog(app)
        restoreDefaultsAtTeardown(app)
        node(app, "orders.filter.\(filter)").tap()
        XCTAssertTrue(node(app, "orders.option.all").waitForExistence(timeout: 5), "半屏打开")
        let last = node(app, "orders.option.\(id)")
        let screen = app.windows.firstMatch.frame
        func onScreen() -> Bool {
            last.exists && last.frame.minY >= screen.minY && last.frame.maxY <= screen.maxY
        }
        if mustScroll {
            XCTAssertFalse(onScreen(), "前提：AX3 下放不下，最后一项起初不完整在屏内")
        }
        for _ in 0..<10 where !onScreen() {
            let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
            start.press(forDuration: 0.05, thenDragTo: app.windows.firstMatch
                .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)))
            Thread.sleep(forTimeInterval: 0.4)
        }
        XCTAssertTrue(onScreen(), "最后一项完整在屏内：\(last.frame)")
        XCTAssertGreaterThanOrEqual(last.frame.height, 43.5, "命中 ≥ 44")
        let before = log(app).count
        last.tap()
        waitLog(app, beyond: before)
        let firstPages = Array(log(app).dropFirst(before))
            .filter { $0.hasPrefix("request:") && !$0.contains("cursor=") }
        XCTAssertEqual(firstPages.count, 1, "选中只发一次第一页请求：\(firstPages)")
        XCTAssertTrue(firstPages.first?.contains(query) == true, "按所选值请求：\(firstPages)")
        XCTAssertFalse(node(app, "orders.option.all").waitForExistence(timeout: 2), "选中后半屏关闭")
    }

    // MARK: - v4：不把筛选留进恢复记录

    /// v4（完整 verify 互扰）：订单页条件（状态分组 / 平台 / 月份）与金额隐藏会写进恢复记录与设备偏好，跨进程保留；之后带
    /// `-CouliFakeOrdersKeepState` 冷启动的 OrdersProcessRestoreTests 会被筛空。改了条件的用例在结束时（无论成败）把条件还原为
    /// 「全部」、眼睛还原为原状态，并等后台保存完成再结束进程——还原走的是生产的同一入口，恢复用例本身不改、不弱化。
    private func restoreDefaultsAtTeardown(_ app: XCUIApplication, maskLabel: String? = nil) {
        addTeardownBlock { @MainActor in
            guard app.state == .runningForeground else { return }
            // 半屏若还开着（用例中途失败），先选「全部」关掉它
            let open = app.descendants(matching: .any)["orders.option.all"].firstMatch
            if open.exists {
                open.tap()
                Thread.sleep(forTimeInterval: 0.6)
            }
            // 状态是系统下拉：打开菜单选「全部」
            if self.node(app, "orders.filter.status").waitForExistence(timeout: 3), self.pickStatus(app, "all") {
                Thread.sleep(forTimeInterval: 0.6)
            }
            for filter in ["platform", "month"] {
                let button = app.descendants(matching: .any)["orders.filter.\(filter)"].firstMatch
                guard button.waitForExistence(timeout: 3) else { continue }
                button.tap()
                let option = app.descendants(matching: .any)["orders.option.all"].firstMatch
                if option.waitForExistence(timeout: 3) {
                    option.tap()
                    Thread.sleep(forTimeInterval: 0.6)
                }
            }
            if let maskLabel {
                let eye = app.descendants(matching: .any)["order.mask"].firstMatch
                if eye.exists, eye.label != maskLabel {
                    eye.tap()
                    Thread.sleep(forTimeInterval: 0.4)
                }
            }
            _ = UIWait.pressHomeAndWaitForBackgroundSave(app)
            app.terminate()
        }
    }
}

extension OrderListVisualUITests {
    /// 关闭和系统下滑都不提交条件，重开后仍能选平台。
    func testFilterDismissalsDoNotSubmit() throws {
        let app = try launchOrders(list: list(), expect: "A")
        try requireLog(app)
        let start = requests(app).filter { !$0.contains("cursor=") }
        let close = node(app, "orders.filter.close")
        let option = node(app, "orders.option.all")
        node(app, "orders.filter.month").tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        let gone = NSPredicate(format: "exists == false")
        let closed = XCTNSPredicateExpectation(predicate: gone, object: close)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed)
        node(app, "orders.filter.platform").tap()
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        let top = close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96))
        top.press(forDuration: 0.1, thenDragTo: bottom, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(UIWait.until("下滑关闭平台筛选", ceiling: 6) {
            !option.exists && node(app, "orders.filter.platform").isHittable
        })
        XCTAssertEqual(requests(app).filter { !$0.contains("cursor=") }, start)
        node(app, "orders.filter.platform").tap()
        XCTAssertTrue(node(app, "orders.option.pdd").waitForExistence(timeout: 5))
        close.tap()
    }
}

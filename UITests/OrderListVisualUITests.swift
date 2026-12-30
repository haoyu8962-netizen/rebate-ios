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

    /// 真点状态下缘与平台上缘，各自打开正确菜单。保留状态后叠加平台，第一屏查询不能发重。
    func testStatusPickerAndFilterEdgesHitTheirOwnTarget() throws {
        let app = try launchOrders(list: list(), expect: "A")
        try requireLog(app)
        restoreDefaultsAtTeardown(app)
        let status = node(app, "orders.filter.status")
        let filter = OrderFilterMenu.platform.trigger(app)
        XCTAssertGreaterThanOrEqual(status.frame.height, 43.5, "状态下拉命中区 ≥ 44")
        XCTAssertGreaterThanOrEqual(filter.frame.height, 43.5, "平台筛选命中区 ≥ 44")
        XCTAssertTrue(status.frame.intersection(filter.frame).width < 1, "状态与平台命中区不重叠")
        let before = log(app)
        tapEdge(status, .bottom)
        let option = statusOption(app, "estimating")
        XCTAssertTrue(option.waitForExistence(timeout: 5), "状态下拉下缘 → 打开系统菜单")
        XCTAssertEqual(option.label, "预估中", "状态选项读屏名称")
        XCTAssertFalse(node(app, "orders.option.all").exists, "没有错投到平台或月份筛选")
        XCTAssertFalse(OrderFilterMenu.platform.option(app, id: "taobao", title: "淘宝").exists, "未展开平台选项")
        option.tap()
        assertOnePage(app, since: before, parameters: ["status_group=estimating"])
        let afterStatus = log(app)
        tapEdge(filter, .top)
        try OrderFilterMenu.platform.select(app, id: "taobao", title: "淘宝")
        assertOnePage(app, since: afterStatus, parameters: ["status_group=estimating", "platform=taobao"])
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
        // 系统返回按钮沿用来源页标题。在详情导航栏内定位，避免误点卡片上的按钮。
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

    /// AX3 长月份菜单：末项在菜单视口外，须真实滚动后点中。原测试名保留以兼容现有测试计划。
    func testMonthSheetAtAX3ScrollsToLastMonthAndSelects() throws {
        let app = try launchOrders(
            list: ["self": listPage("month_options_long"), "share": listPage("list_share"),
                   "cursor:visual-next-2": listPage("list_self_empty")], expect: "A",
            extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        )
        try selectLastOption(app, filter: .month, last: "2025-09", title: "2025 年 9 月",
                             query: "paid_month=2025-09")
    }

    /// 平台四项在竖屏通常能放下。末项仍必须完整可点，且用读屏名和请求参数确认命中的是拼多多。
    func testPlatformSheetAtAX3LastOptionSelects() throws {
        let app = try launchOrders(
            list: list(), expect: "A",
            extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        )
        try selectLastOption(app, filter: .platform, last: "pdd", title: "拼多多",
                             query: "platform=pdd")
    }

    private func selectLastOption(_ app: XCUIApplication, filter: OrderFilterMenu, last id: String, title: String,
                                  query: String) throws {
        try requireLog(app)
        restoreDefaultsAtTeardown(app)
        let button = filter.trigger(app)
        XCTAssertTrue(button.exists && button.isHittable, "筛选按钮可直接命中")
        XCTAssertEqual(button.label, filter.allTitle, "初始筛选读屏名")
        XCTAssertGreaterThanOrEqual(button.frame.height, 43.5, "筛选入口高 ≥ 44 pt")
        XCTAssertGreaterThanOrEqual(button.frame.width, 43.5, "筛选入口宽 ≥ 44 pt")
        // 系统菜单可能暂时隐藏底层 debug.order.log。打开前留基线，统计整个操作期间的请求。
        let before = log(app)
        button.tap()
        try filter.select(app, id: id, title: title, mustScroll: filter == .month)
        assertOnePage(app, since: before, parameters: [query])
    }

    private func assertOnePage(_ app: XCUIApplication, since before: [String], parameters: [String]) {
        XCTAssertFalse(before.isEmpty, "读取了首次列表请求")
        waitLog(app, beyond: before.count)
        // 菜单动画和假服务第一帧完成后继续观察，纳入重复提交。生产自动加载的 cursor 页不计作第一页。
        Thread.sleep(forTimeInterval: 0.8)
        let after = log(app)
        XCTAssertTrue(after.starts(with: before), "请求记录连续")
        let firstPages = after.dropFirst(before.count).filter { $0.hasPrefix("request:") && !$0.contains("cursor=") }
        XCTAssertEqual(firstPages.count, 1, "选中只发一次第一页请求：\(firstPages)")
        guard let request = firstPages.first else { return }
        XCTAssertTrue(request.hasPrefix("request:GET /v1/orders?"), "准确命中订单列表：\(request)")
        let query = request.split(separator: "?").last?.split(separator: "&").map(String.init) ?? []
        for parameter in parameters {
            let key = String(parameter.prefix { $0 != "=" }) + "="
            XCTAssertEqual(query.filter { $0.hasPrefix(key) }, [parameter], "按所选值请求：\(request)")
        }
    }

    // MARK: - v4：不把筛选留进恢复记录

    /// v4（完整 verify 互扰）：订单页条件（状态分组 / 平台 / 月份）与金额隐藏会写进恢复记录与设备偏好，跨进程保留；之后带
    /// `-CouliFakeOrdersKeepState` 冷启动的 OrdersProcessRestoreTests 会被筛空。改了条件的用例在结束时（无论成败）把条件还原为
    /// 「全部」、眼睛还原为原状态，并等后台保存完成再结束进程——还原走的是生产的同一入口，恢复用例本身不改、不弱化。
    private func restoreDefaultsAtTeardown(_ app: XCUIApplication, maskLabel: String? = nil) {
        addTeardownBlock { @MainActor in
            guard app.state == .runningForeground else { return }
            // 菜单若还开着（用例中途失败），先选「全部」关掉它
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

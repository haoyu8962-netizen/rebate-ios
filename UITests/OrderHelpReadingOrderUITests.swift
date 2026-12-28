import XCTest

/// APP-08v-a §4.2、G-O04 与 app-order-list §2。按实际树的顺序取索引，不按屏幕坐标重排。
/// 同一份快照另验可操作的帮助按钮与列表内容的物理位置。两端点击和精确路由由原用例继续验收。
@MainActor
final class OrderHelpReadingOrderUITests: XCTestCase, OrderVisualUITest {
    private let pinnedID = "orders.findPinned"
    private let titleID = "orders.findEntry"
    private let filters = ["orders.filter.status", "orders.filter.platform", "orders.filter.month"]

    func testPinnedHelpIsReadBeforeTabsButDrawnBelowFilters() throws {
        try verifyHelp(pinned: true)
    }

    func testUnpinnedHelpRemainsInTitleBeforeTabs() throws {
        try verifyHelp(pinned: false)
    }

    /// 保持同一窗口。分享单只显示右上角入口，再回自购后置顶行重新挂载。
    func testPinnedHelpKeepsReadingOrderAndPlacementAfterSwitchingToShareAndBack() throws {
        let (own, number) = try ownPage(pinned: true)
        var visible = own
        visible["next_cursor"] = NSNull()
        var share = try listPage("list_share")
        XCTAssertEqual(share["claim_entry_pinned"] as? Bool, false)
        var rows = try XCTUnwrap(share["items"] as? [[String: Any]])
        XCTAssertEqual(rows.first?["order_id"] as? String, "E")
        let masked = try XCTUnwrap(rows.first?["masked_order_no"] as? String)
        XCTAssertTrue(masked.contains("*"))
        let spoken = masked.replacingOccurrences(of: "*", with: "星号")
        for index in rows.indices {
            rows[index]["image_url"] = NSNull()
        }
        share["items"] = rows
        let app = try launchOrders(list: ["self": visible, "share": share], expect: "A")
        defer { app.terminate() }
        try requireLog(app)
        let ownRequest = "request:GET /v1/orders?scope=self"
        let shareRequest = "request:GET /v1/orders?scope=share"
        try verifyPage(app, pinned: true, number: number, evidence: "orders-own")
        XCTAssertEqual(requests(app), [ownRequest])

        SegmentedTab.orderScope(app, "share").tap()
        XCTAssertTrue(node(app, "order.card.E").waitForExistence(timeout: 8))
        XCTAssertFalse(node(app, "order.card.A").exists)
        try verifyPage(app, pinned: false, number: spoken, evidence: "orders-share", shared: true)
        XCTAssertEqual(requests(app), [ownRequest, shareRequest])

        SegmentedTab.orderScope(app, "self").tap()
        XCTAssertTrue(node(app, "order.card.A").waitForExistence(timeout: 8))
        XCTAssertFalse(node(app, "order.card.E").exists)
        try verifyPage(app, pinned: true, number: number, evidence: "orders-return")
        XCTAssertEqual(requests(app), [ownRequest, shareRequest, ownRequest])
        XCTAssertTrue(routes(app).isEmpty)
        XCTAssertFalse(log(app).contains { $0.hasPrefix("copy:") })
    }

    private func ownPage(pinned: Bool) throws -> ([String: Any], String) {
        var page = try listPage(pinned ? "list_self_pinned" : "list_self")
        XCTAssertEqual(page["claim_entry_pinned"] as? Bool, pinned)
        var rows = try XCTUnwrap(page["items"] as? [[String: Any]])
        XCTAssertEqual(rows.first?["order_id"] as? String, "A")
        let number = try XCTUnwrap(rows.first?["order_no"] as? String)
        XCTAssertFalse(number.isEmpty)
        for index in rows.indices {
            rows[index]["image_url"] = NSNull()
        }
        page["items"] = rows
        return (page, number)
    }

    private func verifyHelp(pinned: Bool) throws {
        let (page, number) = try ownPage(pinned: pinned)
        let app = try launchOrders(list: ["self": page, "cursor:visual-next-2": listPage("list_self_empty")],
                                   expect: "A")
        defer { app.terminate() }
        try verifyPage(app, pinned: pinned, number: number, evidence: pinned ? "orders-pinned" : "orders-title")
    }

    private func verifyPage(_ app: XCUIApplication, pinned: Bool, number: String, evidence: String,
                            shared: Bool = false) throws {
        let expected = pinned ? pinnedID : titleID
        let help = node(app, expected)
        XCTAssertTrue(help.waitForExistence(timeout: 5))
        XCTAssertTrue(node(app, "orders.syncNote").waitForExistence(timeout: 5))
        let items = try readingOrder(app)
        keep(items, evidence + "-reading")
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = evidence + "-screen"
        image.lifetime = .keepAlways
        add(image)
        XCTAssertTrue(help.isEnabled && help.isHittable)
        XCTAssertFalse(node(app, pinned ? titleID : pinnedID).exists)
        XCTAssertFalse(node(app, "pendingTrack.claim").exists)
        XCTAssertFalse(node(app, "orders.search").exists)
        // 系统按钮可包含同名的静态文字或图标子项，只有按钮本身才是帮助入口。
        let buttons = items.filter { $0.type == .button }
        XCTAssertEqual(buttons.filter { $0.label == "订单帮助" }.map(\.id), [expected])
        let ids = [titleID, pinnedID, "pendingTrack.claim"]
        XCTAssertEqual(buttons.filter { ids.contains($0.id) }.map(\.id), [expected])
        try verifyPositions(items, expected: expected, number: number, shared: shared)
    }

    private func verifyPositions(_ items: [ProductVisualA11yItem], expected: String, number: String,
                                 shared: Bool) throws {
        func position(_ id: String) throws -> Int {
            try XCTUnwrap(items.firstIndex { $0.id == id }, "读屏树缺少 \(id)")
        }
        let title = try XCTUnwrap(items.firstIndex { $0.label == "我的订单" })
        let search = try position("orders.searchToggle")
        let eye = try position("order.mask")
        let help = try XCTUnwrap(items.firstIndex { $0.type == .button && $0.id == expected })
        let own = try XCTUnwrap(items.firstIndex { OrderListVisualUITests.isSelfScopeTab($0) })
        let share = try XCTUnwrap(items.firstIndex {
            $0.id == "orders.tab.share" || ($0.type == .button && $0.label == "分享订单")
        })
        let controls = try filters.map { try position($0) }
        let note = try position("orders.syncNote")
        XCTAssertEqual(items.filter { $0.id == "orders.syncNote" }.count, 1)
        XCTAssertTrue(items[note].label.contains("同步"))
        // 首卡外层只负责分组。自购核对 A 的完整单号，分享核对 E 的脱敏单号读法。
        let card = try position(shared ? "order.maskedNumber" : "order.number")
        XCTAssertFalse(items.contains { $0.id == (shared ? "order.number" : "order.maskedNumber") })
        XCTAssertTrue(items[card].label.contains(number))
        let row = items[help].frame
        let notice = items[note].frame
        XCTAssertFalse(row.isEmpty || notice.isEmpty || items[card].frame.isEmpty)
        XCTAssertGreaterThanOrEqual(row.height, 43.5)
        for control in controls {
            let box = items[control].frame
            XCTAssertFalse(box.isEmpty)
            XCTAssertLessThanOrEqual(max(items[own].frame.maxY, items[share].frame.maxY), box.minY)
            XCTAssertLessThanOrEqual(box.maxY, expected == pinnedID ? row.minY : notice.minY, items[control].id)
        }
        if expected == pinnedID {
            XCTAssertLessThanOrEqual(row.maxY, notice.minY, "整行帮助仍在筛选下、同步说明上")
        } else {
            XCTAssertGreaterThan(row.midX, items[eye].frame.midX)
            XCTAssertTrue(row.minY <= items[eye].frame.midY && items[eye].frame.midY <= row.maxY)
            XCTAssertLessThanOrEqual(row.maxY, items[own].frame.minY)
        }
        XCTAssertLessThanOrEqual(notice.maxY, items[card].frame.minY)
        let order = [title, search, eye, help, own, share] + controls + [note, card]
        for (before, after) in zip(order, order.dropFirst()) {
            XCTAssertLessThan(before, after, "朗读顺序应为 \(items[before].label) → \(items[after].label)")
        }
    }
}

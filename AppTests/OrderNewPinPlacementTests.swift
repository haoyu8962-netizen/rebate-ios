@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import Router
import SwiftUI
import UIKit
import XCTest

/// app-order-list §1、§2。用同一窗口、同一份查询前后两次回包，只改变 claim_entry_pinned。
/// 头部固定指几何位置不随入口出现而改变，仍可随列表自然滚动。
@MainActor
final class OrderNewPinPlacementTests: OrderVisualTestCase {
    private let pinned = "orders.findPinned"
    private let title = "orders.findEntry"
    private let cardHelp = "pendingTrack.claim"
    private let firstCard = "order.card.A"
    private let keyword = "保温杯"
    private let filters = ["orders.filter.status.hit", "orders.filter.platform.hit", "orders.filter.month.hit"]

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    func testPinAndUnpinLeaveTabsDraftAndFiltersAtTheSamePosition() async throws {
        let (page, list) = try await open()
        list.updateSearchText("未提交的条件")
        try await stable(page, .content)
        let plain = try controls(search: true)
        try await changePin(true, page: page, search: true)
        try sameControls(plain)
        XCTAssertNil(list.snapshot.query.keyword)
        XCTAssertEqual(list.snapshot.searchText, "未提交的条件")
        XCTAssertTrue(try nodes(page).contains { $0.id == "orders.syncNote" })
        try await changePin(false, page: page, search: true)
        try sameControls(plain)
        XCTAssertEqual(OrderVisualStub.orderRequests.map(\.query), Array(repeating: ["scope": "self"], count: 3))
    }

    func testNarrowLargeTextPinFollowsEveryWrappedFilterAndOpensHelp() async throws {
        let (page, list) = try await open(.init(width: 320, height: 1500, size: .accessibility3))
        list.updateSearchText(keyword)
        try await stable(page, .content)
        let button = try await changePin(true, page: page, search: true)
        let label = try record(pinned + ".label")
        XCTAssertGreaterThan(label.fontSize, label.baseFontSize)
        try openHelp(button, page: page)
    }

    func testWidePinSharesTheCenteredListColumnWithTheFirstOrder() async throws {
        let (page, _) = try await open(.init(width: 840, height: 1100))
        try await changePin(true, page: page, search: false)
        let bounds = try rect("orders.content")
        assertNear(bounds.width, 600, 1, "宽屏内容列")
        assertNear(bounds.midX, 420, 1, "内容列居中")
        assertNear(try rect(pinned).width, 568, 1, "置顶入口与订单同宽")
    }

    func testPinAboveDefaultEmptyStateWithoutMovingCollapsedSearchControls() async throws {
        let (page, _) = try await open(empty: true)
        let button = try await changePin(true, page: page, search: false)
        XCTAssertTrue(try nodes(page).contains { $0.isHeader && $0.label == "还没有自购订单" })
        try openHelp(button, page: page)
    }

    func testPinRemainsBetweenExpandedControlsAndEmptySearchAndFilterActions() async throws {
        let (page, list) = try await open(.init(height: 1180), empty: true)
        XCTAssertTrue(list.setPlatform("jd"))
        try await stable(page, .empty)
        list.updateSearchText(keyword)
        XCTAssertTrue(list.submitSearch())
        try await stable(page, .empty)
        XCTAssertEqual(list.snapshot.query.keyword, keyword)
        XCTAssertEqual(list.snapshot.query.platform, "jd")
        try await changePin(true, page: page, search: true)
        let expected = ["scope": "self", "platform": "jd", "q": keyword]
        XCTAssertEqual(OrderVisualStub.orderRequests.last?.query, expected)
        let actions = try nodes(page).filter {
            $0.isButton && ["orders.empty.clearFilters", "orders.empty.clearSearch"].contains($0.id)
        }
        XCTAssertEqual(Set(actions.map(\.id)), ["orders.empty.clearFilters", "orders.empty.clearSearch"])
        let row = try rect(pinned)
        for action in actions {
            XCTAssertLessThanOrEqual(row.maxY, action.frame.minY + 0.5)
            XCTAssertFalse(action.traits.contains(.notEnabled))
        }
    }

    func testShareIgnoresPinnedFlagAndReturningToSelfRestoresTheListEntry() async throws {
        let (page, list) = try await open()
        let window = try XCTUnwrap(page.window)
        let plain = try controls(search: false)
        try await changePin(true, page: page, search: false)
        XCTAssertTrue(list.setScope("share"))
        try await stable(page, .empty)
        XCTAssertFalse(list.snapshot.claimPinned)
        XCTAssertEqual(list.snapshot.query.scope, "share")
        XCTAssertTrue(try nodes(page).contains { $0.isHeader && $0.label == "还没有分享订单" })
        try uniqueEntry(title, page: page)
        try sameControls(plain)
        XCTAssertTrue(list.setScope("self"))
        try await stable(page, .content)
        XCTAssertTrue(page.window === window)
        try sameControls(plain)
        let entry = try checkPin(page, search: false, below: firstCard)
        try openHelp(entry, page: page)
    }

    func testClosingAnOfferingSyncCardRestoresPinAfterFiltersWithoutAnotherOrderRead() async throws {
        let (page, _) = try await open(.init(height: 1240))
        try await changePin(true, page: page, search: false)
        let plain = try controls(search: false)
        let before = OrderVisualStub.orderRequests
        let service = try XCTUnwrap(page.orders.listConfig?.pendingTrack)
        OrderVisualStub.update {
            $0.pendingTracks = [[
                "link_id": "lnk-jd", "attempt_id": "att-jd-01", "platform": "jd",
                "jumped_at": "2026-10-12T09:00:00+08:00", "show_claim_entry": true, "dismissed": false,
            ]]
        }
        service.refresh()
        await waitUntil("同步卡未出现") { service.inFlight == 0 && service.state.cards.count == 1 }
        try await stable(page, .content)
        let offered = try uniqueEntry(cardHelp, page: page)
        XCTAssertTrue(offered.inside("pendingTrack.card.jd"))
        try sameControls(plain)
        let close = try XCTUnwrap(nodes(page).first { $0.isButton && $0.id == "pendingTrack.close" })
        XCTAssertTrue(A11yTree.activate(close))
        await waitUntil("本次京东同步卡未移除") { service.inFlight == 0 && service.state.cards.isEmpty }
        try await stable(page, .content)
        try sameControls(plain)
        try checkPin(page, search: false, below: firstCard)
        XCTAssertEqual(OrderVisualStub.orderRequests, before)
    }

    private func data(empty: Bool, pin: Bool) throws -> [String: Any] {
        var data = OrderVisualStub.emptyPage
        if !empty {
            let sample = try XCTUnwrap(OrderVisualData.items(OrderVisualData.page("list_self")).first {
                $0["order_id"] as? String == "A"
            })
            data["items"] = [OrderVisualData.change(sample, ["image_url": NSNull()])]
        }
        data["claim_entry_pinned"] = pin
        return data
    }

    private func open(_ canvas: OrderVisualHost.Canvas = .init(), empty: Bool = false) async throws
        -> (OrderVisualHost, OrderListController) {
        let initial = try data(empty: empty, pin: false)
        let share = try data(empty: true, pin: true)
        let page = try fresh(.init(pages: [
            "self": .data(initial), "share": .data(share), "q:" + keyword: .data(initial),
        ]))
        await page.showList(canvas)
        try await stable(page, empty ? .empty : .content)
        try uniqueEntry(title, page: page)
        return try (page, XCTUnwrap(page.orders.listConfig?.controller))
    }

    private func stable(_ page: OrderVisualHost, _ phase: OrderListPhase) async throws {
        let config = try XCTUnwrap(page.orders.listConfig)
        let list = config.controller
        let result = await page.stable { _, _ in
            list.snapshot.phase == phase && list.inFlight == 0 && !list.snapshot.refreshing &&
                (config.pendingTrack?.inFlight ?? 0) == 0
        }
        XCTAssertNotNil(result)
        XCTAssertEqual(list.snapshot.phase, phase)
    }

    @discardableResult
    private func changePin(_ pin: Bool, page: OrderVisualHost, search: Bool) async throws -> A11yNode {
        let list = try XCTUnwrap(page.orders.listConfig?.controller)
        let window = try XCTUnwrap(page.window)
        let before = list.snapshot
        let header = try controls(search: search)
        let count = OrderVisualStub.orderRequests.count
        let key = before.query.keyword.map { "q:" + $0 } ?? "self"
        let replacement = try data(empty: before.phase == .empty, pin: pin)
        OrderVisualStub.update { $0.pages[key] = .data(replacement) }
        await list.refreshAndWait()
        try await stable(page, before.phase)
        XCTAssertTrue(page.window === window)
        XCTAssertTrue(page.orders.listConfig?.controller === list)
        XCTAssertEqual(list.snapshot.claimPinned, pin)
        XCTAssertEqual(list.snapshot.items, before.items)
        XCTAssertEqual(list.snapshot.searchText, before.searchText)
        XCTAssertEqual(list.snapshot.query.round, before.query.round + 1)
        XCTAssertEqual(OrderVisualStub.orderRequests.count, count + 1)
        try sameControls(header)
        if pin {
            return try checkPin(page, search: search, below: before.phase == .empty ? "orders.empty" : firstCard)
        }
        return try uniqueEntry(title, page: page)
    }

    private func controls(search: Bool) throws -> [String: CGRect] {
        XCTAssertEqual(host?.probes["orders.searchBox"] != nil, search)
        let ids = ["orders.tabs"] + filters + (search ? ["orders.searchBox"] : [])
        var frames: [String: CGRect] = [:]
        for id in ids {
            frames[id] = try rect(id)
        }
        return frames
    }

    private func sameControls(_ reference: [String: CGRect]) throws {
        for (id, old) in reference {
            let current = try rect(id)
            assertNear(current.minY, old.minY, 0.5, "\(id) 上缘不随帮助移动")
            assertNear(current.maxY, old.maxY, 0.5, "\(id) 下缘不随帮助移动")
            assertNear(current.minX, old.minX, 0.5, "\(id) 左缘")
            assertNear(current.maxX, old.maxX, 0.5, "\(id) 右缘")
        }
    }

    @discardableResult
    private func checkPin(_ page: OrderVisualHost, search: Bool, below contentID: String) throws -> A11yNode {
        let entry = try uniqueEntry(pinned, page: page)
        let row = try rect(pinned)
        let content = try rect("orders.content")
        let below = try rect(contentID)
        let label = try record(pinned + ".label")
        let icon = try rect(pinned + ".icon")
        XCTAssertEqual(label.text, "订单帮助")
        try assertFont(pinned + ".label", base: 17, "置顶帮助文字")
        if page.canvas.size == .large {
            assertNear(icon.width, 20, 1, "图标宽 20")
            assertNear(icon.height, 20, 1, "图标高 20")
        }
        assertHit(row, covers: label.rect, "整行命中")
        assertHit(entry.frame, covers: label.rect, "读屏可操作范围")
        assertInside(icon, row, "图标在置顶帮助内")
        assertInside(row, try XCTUnwrap(page.window).bounds, "首屏不靠滚动才能找到帮助")
        assertNear(row.minX, content.minX + 16, 1, "左边距")
        assertNear(row.maxX, content.maxX - 16, 1, "右边距")
        XCTAssertGreaterThanOrEqual(row.minY, try rect("orders.titleRow").maxY - 0.5)
        for (id, box) in try controls(search: search) {
            XCTAssertGreaterThanOrEqual(row.minY, box.maxY - 0.5, "帮助必须在 \(id) 下方")
        }
        XCTAssertLessThanOrEqual(row.maxY, below.minY + 0.5, "帮助在 \(contentID) 上方")
        if contentID == firstCard {
            assertNear(row.minX, below.minX, 1, "与首单左对齐")
            assertNear(row.maxX, below.maxX, 1, "与首单右对齐")
        }
        return entry
    }

    private func nodes(_ page: OrderVisualHost) throws -> [A11yNode] {
        try A11yTree.elements(XCTUnwrap(page.window))
    }

    @discardableResult
    private func uniqueEntry(_ id: String, page: OrderVisualHost) throws -> A11yNode {
        let buttons = try nodes(page).filter(\.isButton)
        let help = buttons.filter { $0.label == "订单帮助" }
        XCTAssertEqual(help.map(\.id), [id])
        XCTAssertEqual(buttons.filter { [title, pinned, cardHelp].contains($0.id) }.map(\.id), [id])
        XCTAssertEqual(page.probes[title] != nil, id == title)
        XCTAssertEqual(page.probes[pinned] != nil, id == pinned)
        let entry = try XCTUnwrap(help.first)
        XCTAssertFalse(entry.traits.contains(.notEnabled))
        return entry
    }

    private func openHelp(_ entry: A11yNode, page: OrderVisualHost) throws {
        let router = page.fixture.routing.router
        let old = router.path.count
        XCTAssertEqual(AppOrderRoutes.help, "Help")
        XCTAssertTrue(A11yTree.activate(entry))
        XCTAssertEqual(router.path.count, old + 1)
        let top = try XCTUnwrap(router.path.last)
        XCTAssertEqual(top.route, "Help")
        XCTAssertTrue(top.params.isEmpty)
        XCTAssertFalse(OrderVisualStub.requests.contains { $0.path.hasPrefix("/v1/orders/claims") })
    }
}

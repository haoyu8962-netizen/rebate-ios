@testable import Couli
import DesignSystem
import OrderCore
import SwiftUI
import UIKit
import XCTest

/// UI-r4。真实订单页和本机应答，验证重置只去掉三个筛选条件，不改变查询所属的订单类型。
@MainActor
final class OrderFilterResetPageTests: OrderVisualTestCase {
    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    private func elements(_ page: OrderVisualHost) throws -> [A11yNode] {
        A11yTree.elements(try XCTUnwrap(page.window))
    }

    private func resetButton(_ page: OrderVisualHost) throws -> A11yNode {
        let buttons = try elements(page).filter { $0.isButton && $0.label == "清除筛选" }
        XCTAssertEqual(buttons.count, 1, "组合筛选只留一个清除入口")
        let button = try XCTUnwrap(buttons.first)
        XCTAssertGreaterThanOrEqual(button.frame.width, CouliHitTarget.minimum - 0.5)
        XCTAssertGreaterThanOrEqual(button.frame.height, CouliHitTarget.minimum - 0.5)
        return button
    }

    func testEmptyShareFiltersExplainChoicesAndResetInOneRoundPreservingSearch() async throws {
        let page = try fresh(OrderVisualStub.Script())
        await page.showList(scope: "share")
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        _ = await page.stable { _, _ in controller.snapshot.phase == .empty }
        controller.setGroup("estimating")
        controller.setPlatform("jd")
        controller.setMonth("2026-10")
        controller.updateSearchText("纸巾")
        controller.submitSearch()
        _ = await page.stable { _, _ in controller.snapshot.phase == .empty }
        let labels = try elements(page).map(\.label)
        XCTAssertTrue(labels.contains { $0.contains("预估中") && $0.contains("京东") && $0.contains("10 月") },
                      "无结果时用一条说明列出本次筛选")
        XCTAssertTrue(labels.contains { $0.contains("分享订单只按商品名搜索") })
        let before = OrderVisualStub.orderRequests.count
        let round = controller.snapshot.query.round
        let button = try resetButton(page)
        XCTAssertTrue(A11yTree.activate(button))
        _ = await page.stable { _, _ in controller.snapshot.phase == .empty }
        let after = OrderVisualStub.orderRequests.dropFirst(before)
        XCTAssertEqual(after.map(\.query), [["scope": "share", "q": "纸巾"]], "只发一次第一页，不夹带旧条件和游标")
        XCTAssertEqual(controller.snapshot.query.round, round + 1)
        XCTAssertEqual(controller.snapshot.searchText, "纸巾")
        XCTAssertFalse(try elements(page).contains { $0.label == "清除筛选" }, "单独搜索使用搜索框内的清除入口")
    }

    func testLoadedSelectionHasOneReachableResetAtNarrowLargeTextAndRespectsWait() async throws {
        let script = try listScript(self: "stress")
        let canvas = OrderVisualHost.Canvas(width: 320, height: 1600, size: .accessibility3)
        let (page, _) = try await openList(script, canvas: canvas, waitFor: "order.card.STRESS", images: [])
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        XCTAssertFalse(try elements(page).contains { $0.label == "清除筛选" })
        controller.setPlatform("pdd")
        controller.setMonth("2026-10")
        _ = await page.stable { _, _ in controller.snapshot.phase == .content }
        let button = try resetButton(page)
        XCTAssertFalse(button.traits.contains(.notEnabled))
        XCTAssertGreaterThanOrEqual(button.frame.minX, -0.5)
        XCTAssertLessThanOrEqual(button.frame.maxX, canvas.width + 0.5)
        controller.gate.start(60000)
        _ = await page.stable { _, _ in controller.snapshot.blocked }
        XCTAssertTrue(try resetButton(page).traits.contains(.notEnabled), "限流时保留筛选且不可操作")
        let before = OrderVisualStub.orderRequests.count
        _ = A11yTree.activate(button)
        await Task.yield()
        XCTAssertEqual(controller.snapshot.query.platform, "pdd", "过期事件不得越过限流")
        XCTAssertEqual(OrderVisualStub.orderRequests.count, before)
    }

    func testFilterOnlyEmptyStateUsesOwnTitleAndRestoresDefaultList() async throws {
        let page = try fresh(OrderVisualStub.Script())
        await page.showList()
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        _ = await page.stable { _, _ in controller.snapshot.phase == .empty }
        controller.setPlatform("jd")
        _ = await page.stable { _, _ in controller.snapshot.phase == .empty }
        XCTAssertTrue(try elements(page).contains { $0.label.contains("没有符合条件的订单") })
        let button = try resetButton(page)
        XCTAssertTrue(A11yTree.activate(button))
        _ = await page.stable { _, _ in controller.snapshot.phase == .empty }
        XCTAssertEqual(OrderVisualStub.orderRequests.last?.query, ["scope": "self"])
        XCTAssertTrue(controller.snapshot.query.isDefaultView)
    }
}

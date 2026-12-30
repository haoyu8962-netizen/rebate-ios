@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import OrderCore
import Orders
import Router
import UIKit
import XCTest

/// 同一页、同一轮次、同一组订单和相同的金额，只有第一页实际重读过。
@MainActor
final class OrderRetryGenerationTests: OrderAmountRetryCase {
    func testOldRenderedTicketCannotReadAfterAnIdenticalFirstPageReload() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order, filtered: true)
        let window = try XCTUnwrap(canvas.window)
        let row = try XCTUnwrap(list.snapshot.items.first)
        _ = try retry(in: order.card)
        // SwiftUI 可以把同一个读屏对象改绑到新动作。按真实按钮的公开入口冻结渲染时的旧票据。
        let old = try XCTUnwrap(list.amountTicket(row))
        try await reloadIdenticalPage(list)
        XCTAssertTrue(canvas.window === window)
        XCTAssertFalse(window.isHidden)
        XCTAssertNotNil(window.rootViewController)
        try await waitForRetry(order.card)
        let baseline = calls.count
        let route = routeIDs
        script.ok("GET " + order.path, try RetryOrder.json(order.missing))
        A11yPostTap.clear()
        list.retryAmount(old, visible: {
            !window.isHidden && window.rootViewController != nil
        }, success: {
            XCTFail("旧按钮不能回报成功")
        })
        await canvas.pump()
        await waitUntil("旧按钮不能遗留请求") { list.inFlight == 0 }
        XCTAssertEqual(calls.count, baseline, "整页已重新取得，旧按钮不能读同值订单")
        XCTAssertEqual(list.snapshot.items.first, row)
        XCTAssertEqual(routeIDs, route)
        XCTAssertEqual(copies, 0)
        XCTAssertTrue(A11yPostTap.announcements.isEmpty)
        try await confirmCurrentButton(order, on: list)
    }

    func testPendingDetailCannotOverwriteAnIdenticalListReloadInTheSameRound() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let detail = try await mountDetail(order)
        let tap = try await begin(order, detail: true)
        try await reloadIdenticalPage(list)
        let fresh = list.snapshot
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(tap.request.id))
        XCTAssertEqual(detail.snapshot.detail?.summary, fresh.items.first)
        XCTAssertFalse(detail.isLeft)
        XCTAssertEqual(routeIDs, tap.path)
        let baseline = calls.count
        finish(tap, with: try order.repair())
        await waitForAmount("orderDetail.amount.rebate", value: OrderVisualData.money(450), in: "order.amounts")
        await canvas.pump()
        XCTAssertEqual(detail.snapshot.detail, order.wanted, "仍在原详情页，详情自己的补取继续有效")
        XCTAssertEqual(list.snapshot.items, fresh.items, "旧详情回包不得覆盖重新取得的列表行")
        XCTAssertEqual(list.snapshot.query, fresh.query)
        XCTAssertEqual(routeIDs, tap.path)
        XCTAssertEqual(calls.count, baseline)
        XCTAssertEqual(copies, 0)
        fixture.routing.router.path.removeAll()
        mount(OrderListRouteView(destination: RouteDestination(route: "OrderList")))
        await waitForCard(order)
        XCTAssertTrue(fixture.orders.listConfig?.controller === list)
        XCTAssertEqual(list.snapshot.items, fresh.items)
        try await confirmCurrentButton(order, on: list)
    }

    /// FU-IOS-0712 规定，身份暂时不可读时请求刷新，确认后在同一轮补取第一页。
    /// 保持列表脚本原样，同时核对真实请求、响应结算和查询前后全部结果。
    private func reloadIdenticalPage(_ list: OrderListController) async throws {
        let before = list.snapshot
        let sequence = list.readSequence
        let initial = try XCTUnwrap(calls.last { $0.path == "/v1/orders" })
        let baseline = calls.count
        XCTAssertEqual(before.phase, .content)
        XCTAssertFalse(before.identityPending)
        fixture.store.failReads(fromNth: 1)
        defer { fixture.store.stopFailing() }
        XCTAssertFalse(list.refresh())
        XCTAssertEqual(list.ownerCheck, .unknown)
        XCTAssertTrue(list.snapshot.identityPending)
        XCTAssertEqual(list.snapshot.query, before.query)
        XCTAssertEqual(calls.count, baseline)
        fixture.store.stopFailing()
        fixture.orders.checkSession()
        await waitUntil("身份核实后应在原轮次重读原列表") {
            list.readSequence > sequence && list.inFlight == 0 && !list.snapshot.refreshing &&
                !list.snapshot.identityPending && self.calls.count > baseline
        }
        await canvas.pump()
        let reads = calls.dropFirst(baseline)
        XCTAssertEqual(reads.map(\.path), ["/v1/orders"])
        let reread = try XCTUnwrap(reads.first)
        XCTAssertEqual(reread.method, "GET")
        XCTAssertEqual(reread.query, initial.query)
        XCTAssertTrue(reread.body.isEmpty)
        XCTAssertNotEqual(reread.id, initial.id)
        XCTAssertTrue(fixture.orders.listConfig?.controller === list)
        XCTAssertEqual(list.ownerCheck, .current)
        XCTAssertGreaterThan(list.readSequence, sequence)
        XCTAssertEqual(list.snapshot.phase, .content)
        XCTAssertEqual(list.snapshot.query, before.query)
        XCTAssertEqual(list.snapshot.query.round, before.query.round)
        XCTAssertEqual(list.snapshot.items, before.items)
        XCTAssertEqual(list.snapshot.searchText, before.searchText)
        XCTAssertNil(list.snapshot.toast)
    }

    private func confirmCurrentButton(_ order: RetryOrder, on list: OrderListController) async throws {
        let before = list.snapshot
        try await waitForRetry(order.card)
        let tap = try await begin(order)
        finish(tap, with: try order.repair())
        await waitForAmount(order.card + ".amount.right", value: OrderVisualData.money(450), in: order.card)
        assertSingle(tap, order: order)
        XCTAssertEqual(list.snapshot.items.first, order.wanted.summary)
        XCTAssertEqual(list.snapshot.items.last, before.items.last)
        XCTAssertEqual(list.snapshot.query, before.query)
        XCTAssertEqual(calls.filter { $0.path == "/v1/orders" }.count, 2)
    }
}

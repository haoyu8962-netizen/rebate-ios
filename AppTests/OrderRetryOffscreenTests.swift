import ClientCore
import Combine
@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import OrderCore
import Orders
import Router
import Session
import UIKit
import XCTest

/// 仅操作合成订单。旧请求用 WalletStubProtocol 挂起，再由真正的路由和 G17 入口改变页面。
@MainActor
final class OrderRetryOffscreenTests: OrderAmountRetryCase {
    private let area = "order.amounts"
    private let cursor = "local-next-page"

    func testCoveredListStillBlocksTheCurrentDetailAndAnAvailableNextPage() async throws {
        let order = try RetryOrder()
        let list = try await pagedList(order)
        let tap = try await begin(order)
        let items = list.snapshot.items
        let current = try await mountDetail(RetryOrder(.reversed))
        XCTAssertNotEqual(current.snapshot.detail?.summary.orderId, order.id)
        XCTAssertEqual(list.owner, current.owner)
        XCTAssertFalse(list.isLeft)
        XCTAssertTrue(fixture.orders.listConfig?.controller === list)
        XCTAssertEqual(list.snapshot.items, items)
        XCTAssertFalse(elements.contains { $0.inside(order.card) })
        try await blockCurrentDetail(current, list: list, tap: tap)
        XCTAssertFalse(list.isLeft)
        XCTAssertEqual(list.snapshot.items, items)
    }

    func testCoveredDetailCannotAnnounceOverSecondDetailButSharesItsGate() async throws {
        let order = try RetryOrder()
        let list = try await pagedList(order)
        let old = try await mountDetail(order)
        let previous = try XCTUnwrap(old.snapshot.detail)
        let tap = try await begin(order, detail: true)
        let current = try await mountDetail(RetryOrder(.reversed))
        XCTAssertEqual(Array(routeIDs.dropLast()), tap.path)
        XCTAssertFalse(current === old)
        XCTAssertFalse(old.isLeft)
        XCTAssertTrue(old.ownerCurrent)
        XCTAssertEqual(current.owner, old.owner)
        let retainedID = try XCTUnwrap(tap.path.last)
        XCTAssertTrue(fixture.orders.details[retainedID]?.controller === old)
        let watch = old.$snapshot.sink { state in
            XCTAssertNil(state.toast)
            XCTAssertEqual(state.detail, previous)
        }
        defer { watch.cancel() }
        try await blockCurrentDetail(current, list: list, tap: tap)
        XCTAssertTrue(old.snapshot.blocked)
        XCTAssertFalse(old.isLeft)
        XCTAssertEqual(old.snapshot.detail, previous)
        XCTAssertNil(old.snapshot.toast)
    }

    func testSameRoundReplacementSuppressesObsoleteToastButBlocksOtherRetryAndPaging() async throws {
        let order = try RetryOrder()
        let list = try await pagedList(order)
        let before = list.snapshot
        let tap = try await begin(order)
        list.replaceRow(with: order.wanted)
        await waitForAmount(order.card + ".amount.right", value: OrderVisualData.money(450), in: order.card)
        XCTAssertEqual(list.snapshot.query, before.query)
        XCTAssertEqual(list.snapshot.items.first, order.wanted.summary)
        XCTAssertTrue(list.snapshot.canLoadMore)
        let sibling = order.card + "3"
        try await waitForRetry(sibling)
        try await releaseAndCheck(tap, list: list, visibleRetry: sibling)
        XCTAssertEqual(list.snapshot.query, before.query)
        XCTAssertEqual(list.snapshot.items.first, order.wanted.summary)
        XCTAssertEqual(probe[order.card + ".amount.right"]?.text, OrderVisualData.money(450))
        XCTAssertFalse(elements.contains { $0.inside(order.card) && $0.label == "重试" })
    }

    func testOldListLimitDoesNotBlockANewAccountsRetryOfTheSameOrderID() async throws {
        let order = try RetryOrder()
        let old = try await mountList(order)
        let tap = try await begin(order)
        try changeOwner()
        XCTAssertTrue(old.isLeft)
        let fresh = try await mountList(order)
        XCTAssertFalse(old === fresh)
        XCTAssertEqual(fresh.owner.account, "user-b")
        try await verifyNewSession(tap, order: order, detail: false)
        XCTAssertEqual(fresh.snapshot.items.first, order.wanted.summary)
        XCTAssertFalse(fresh.snapshot.blocked)
    }

    func testOldDetailLimitDoesNotBlockANewAccountsRetryOfTheSameOrderID() async throws {
        let order = try RetryOrder()
        let old = try await mountDetail(order)
        let tap = try await begin(order, detail: true)
        try changeOwner()
        XCTAssertEqual(old.snapshot.phase, .cleared)
        XCTAssertNil(old.snapshot.detail)
        let fresh = try await mountDetail(order)
        XCTAssertFalse(old === fresh)
        XCTAssertEqual(fresh.owner.account, "user-b")
        try await verifyNewSession(tap, order: order, detail: true)
        XCTAssertEqual(fresh.snapshot.detail, order.wanted)
        XCTAssertFalse(fresh.snapshot.blocked)
        XCTAssertNil(old.snapshot.detail)
    }

    /// 保留真实的下一页，避免在没有游标时把原本不可翻页当作限流生效。
    private func pagedList(_ order: RetryOrder) async throws -> OrderListController {
        let data = try Data(order.listJSON().utf8)
        var page = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var rows = OrderVisualData.items(page)
        let first = try XCTUnwrap(rows.first)
        let neighbor = try XCTUnwrap(rows.last)
        rows.insert(OrderVisualData.change(first, [
            "order_id": order.id + "3", "order_no": "305678901236", "title": "另一笔待补金额的本机订单",
        ]), at: 1)
        for index in 10...26 {
            rows.append(OrderVisualData.change(neighbor, [
                "order_id": "LOCAL_\(index)", "order_no": "3056789012\(index)",
            ]))
        }
        page["items"] = rows
        page["next_cursor"] = cursor
        script.ok("GET /v1/orders", try RetryOrder.json(page))
        let destination = RouteDestination(route: "OrderList")
        let config = fixture.orders.listPage(destination)
        config.copy = { _ in XCTFail("限流验证不应触发复制"); return false }
        let list = config.controller
        fixture.orders.mask.set(false)
        mount(OrderListRouteView(destination: destination))
        await waitForCard(order)
        XCTAssertEqual(list.snapshot.items.count, rows.count)
        XCTAssertEqual(list.snapshot.nextCursor, cursor)
        XCTAssertTrue(list.snapshot.canLoadMore)
        XCTAssertEqual(calls.filter { $0.path == "/v1/orders" }.count, 1)
        return list
    }

    private func blockCurrentDetail(_ current: OrderDetailController, list: OrderListController,
                                    tap: Attempt) async throws {
        let initial = try XCTUnwrap(current.snapshot.detail)
        XCTAssertTrue(current.gate === list.gate)
        XCTAssertFalse(current.snapshot.blocked)
        XCTAssertFalse(current.isLeft)
        let watch = current.$snapshot.sink { state in
            XCTAssertNil(state.toast)
            XCTAssertEqual(state.detail, initial)
        }
        defer { watch.cancel() }
        try await releaseAndCheck(tap, list: list, visibleRetry: area)
        XCTAssertTrue(current.snapshot.blocked)
        XCTAssertEqual(current.snapshot.detail, initial)
        XCTAssertFalse(current.refresh())
    }

    private func releaseAndCheck(_ tap: Attempt, list: OrderListController, visibleRetry: String) async throws {
        await canvas.pump()
        try await waitForRetry(visibleRetry)
        let gate = fixture.orders.hub.gate
        XCTAssertTrue(list.gate === gate)
        XCTAssertTrue(list.ownerCurrent)
        XCTAssertTrue(gate.sendAllowed())
        XCTAssertTrue(list.snapshot.canLoadMore)
        let before = list.snapshot
        let requests = calls.count
        let route = routeIDs
        let watch = list.$snapshot.sink { state in
            XCTAssertNil(state.toast)
            XCTAssertEqual(state.items, before.items)
        }
        defer { watch.cancel() }
        A11yPostTap.clear()
        finish(tap, with: limited)
        await waitUntil("原页已不可见也必须遵守同会话的 Retry-After") { gate.active }
        guard gate.active else { return }
        XCTAssertTrue(gate.blocked)
        XCTAssertFalse(gate.sendAllowed())
        XCTAssertGreaterThan(gate.remainingMillis, 5000, "不能把明确的 60 秒降为缺省值")
        XCTAssertLessThanOrEqual(gate.remainingMillis, 60000)
        XCTAssertTrue(list.snapshot.blocked)
        XCTAssertFalse(list.snapshot.canLoadMore)
        XCTAssertEqual(list.snapshot.nextCursor, cursor)
        XCTAssertFalse(list.loadMore())
        XCTAssertFalse(list.refresh())
        try await waitForRetry(visibleRetry, enabled: false)
        let retry = try retry(in: visibleRetry, enabled: false)
        if retry.traits.contains(.notEnabled) {
            A11yTree.activate(retry)
        }
        await canvas.pump()
        XCTAssertEqual(routeIDs, route)
        XCTAssertEqual(calls.count, requests)
        XCTAssertEqual(copies, 0)
        XCTAssertEqual(list.snapshot.items, before.items)
        XCTAssertEqual(list.snapshot.query, before.query)
        XCTAssertNil(list.snapshot.toast)
        XCTAssertTrue(A11yPostTap.announcements.isEmpty, "旧页不可在新页面播报 \(A11yPostTap.posts)")
    }

    private var limited: Reply {
        .envelope(code: 42901, data: "{}", headers: ["Retry-After": "60"])
    }

    private func changeOwner() throws {
        canvas.close()
        fixture.network.client.signOut()
        try fixture.tokens.save(access: "at-b", refresh: "rt-b", scope: "full", account: "user-b")
        fixture.login.phone.record(true, generation: fixture.network.client.sessionGeneration)
        fixture.orders.checkSession()
        XCTAssertTrue(routeIDs.isEmpty)
    }

    private func verifyNewSession(_ tap: Attempt, order: RetryOrder, detail: Bool) async throws {
        let container = detail ? area : order.card
        let key = detail ? "orderDetail.amount.rebate" : order.card + ".amount.right"
        try await waitForRetry(container)
        let requests = calls.count
        let route = routeIDs
        let gate = fixture.orders.hub.gate
        let watch = gate.$blocked.sink { XCTAssertFalse($0, "旧会话的响应不得短暂禁用新会话") }
        defer { watch.cancel() }
        A11yPostTap.clear()
        finish(tap, with: limited)
        await canvas.pump()
        XCTAssertFalse(gate.active)
        XCTAssertTrue(gate.sendAllowed())
        XCTAssertEqual(calls.count, requests)
        XCTAssertEqual(routeIDs, route)
        XCTAssertTrue(A11yPostTap.announcements.isEmpty)
        try await waitForRetry(container)
        let fresh = try await begin(order, detail: detail)
        finish(fresh, with: try order.repair())
        await waitForAmount(key, value: OrderVisualData.money(450), in: container)
        assertSingle(fresh, order: order)
    }
}

import ClientCore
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

@MainActor
final class OrderListAmountRetryTests: OrderAmountRetryCase {
    func testRetryOneVisibleOrderKeepsTheQueryTheDraftAndTheOtherOrder() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order, filtered: true)
        list.updateSearchText("未提交的水杯")
        let initial = list.snapshot
        let first = try XCTUnwrap(calls.first { $0.path == "/v1/orders" })
        var parts = URLComponents()
        parts.percentEncodedQuery = first.query
        let items = try XCTUnwrap(parts.queryItems)
        XCTAssertEqual(items.first { $0.name == "q" }?.value, "水杯")
        XCTAssertEqual(items.first { $0.name == "paid_month" }?.value, "2026-09")
        XCTAssertEqual(items.first { $0.name == "platform" }?.value, "jd")
        XCTAssertEqual(items.first { $0.name == "status_group" }?.value, "estimating")
        let neighbor = try card(order.card + "2")
        let tap = try await begin(order, twice: true)
        assertSamePage(list.snapshot, as: initial, items: initial.items)
        XCTAssertEqual(try card(order.card + "2").label, neighbor.label)
        A11yPostTap.clear()
        finish(tap, with: try order.repair())
        try await checkSuccess(order, list: list, initial: initial, tap: tap)
        XCTAssertEqual(try card(order.card + "2").label, neighbor.label)
        let current = try card(order.card)
        XCTAssertTrue(current.label.contains("本机水杯样例"))
        XCTAssertTrue(current.label.contains(OrderVisualData.money(3990)))
        XCTAssertTrue(current.label.contains(OrderVisualData.money(450)))
        XCTAssertFalse(current.label.contains("不得替换原商品资料"))
        XCTAssertEqual((current.object.accessibilityCustomActions ?? []).filter { $0.name.hasPrefix("复制订单号") }.count, 1)
        await waitUntil("局部重试成功要播报结果") {
            A11yPostTap.announcements.contains { event in
                guard let text = event.text else { return false }
                return !text.isEmpty && text != "加载中" && !text.contains("加载失败")
            }
        }
    }

    func testShareRetryKeepsItsProjectionAndDoesNotAnnounceTheHiddenIncome() async throws {
        let order = try RetryOrder(.shared)
        let list = try await mountList(order, hidden: true)
        let initial = list.snapshot
        let tap = try await begin(order)
        finish(tap, with: try order.repair())
        await waitForAmount(order.card + ".amount.right", value: "****", in: order.card)
        let current = try card(order.card)
        XCTAssertEqual(current.id, "order.maskedNumber")
        XCTAssertEqual(probe[order.card + ".number"]?.text, "3756****21")
        XCTAssertTrue(current.label.contains("预估推广收益") && current.label.contains("金额已隐藏"))
        XCTAssertFalse(current.label.contains(OrderVisualData.money(60)))
        XCTAssertTrue(current.label.contains(OrderVisualData.money(2680)))
        XCTAssertFalse(A11yPostTap.announcements.contains { $0.text?.contains(OrderVisualData.money(60)) == true })
        XCTAssertFalse((current.object.accessibilityCustomActions ?? []).contains { $0.name.hasPrefix("复制订单号") })
        XCTAssertTrue(fixture.orders.mask.hidden)
        var expected = initial.items
        let index = try XCTUnwrap(expected.firstIndex { $0.orderId == order.id })
        expected[index] = order.wanted.summary
        assertSamePage(list.snapshot, as: initial, items: expected)
        assertSingle(tap, order: order)
    }

    func testRejectedResponseDoesNotMixOrdersScopesOrStatusesAndCanBeRetried() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let initial = list.snapshot
        var anotherID = order.complete
        anotherID["order_id"] = order.id + "2"
        var anotherNumber = order.complete
        anotherNumber["order_no"] = "305678901237"
        var anotherStatus = order.complete
        anotherStatus["display_status"] = "CREDITED"
        anotherStatus["actual_fen"] = 327
        var anotherScope = order.complete
        anotherScope.removeValue(forKey: "order_no")
        anotherScope["masked_order_no"] = "3756****21"
        for data in [anotherID, anotherNumber, anotherStatus, anotherScope, order.missing] {
            let tap = try await begin(order)
            finish(tap, with: try order.reply(data))
            try await waitForRetry(order.card)
            assertSamePage(list.snapshot, as: initial, items: initial.items)
            assertSingle(tap, order: order)
            XCTAssertNil(probe[order.card + ".amount.right"])
        }
        let final = try await begin(order)
        finish(final, with: try order.repair())
        try await checkSuccess(order, list: list, initial: initial, tap: final)
    }

    func testOlderPageResponseCannotPatchTheSameIDAfterChangingSearch() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order, filtered: true)
        let oldRound = list.snapshot.query.round
        let tap = try await begin(order)
        var revised = order.missing
        revised["title"] = "同一笔水杯样例的新查询"
        script.ok("GET /v1/orders", try order.listJSON(target: revised))
        list.updateSearchText("样例")
        XCTAssertTrue(list.submitSearch())
        await waitUntil("切轮后应加载新查询") {
            list.snapshot.phase == .content && list.snapshot.items.first?.title == "同一笔水杯样例的新查询"
        }
        XCTAssertGreaterThan(list.snapshot.query.round, oldRound)
        XCTAssertEqual(list.snapshot.query.keyword, "样例")
        let fresh = list.snapshot
        finish(tap, with: try order.repair())
        await canvas.pump()
        try await waitForRetry(order.card)
        assertSamePage(list.snapshot, as: fresh, items: fresh.items)
        XCTAssertNil(probe[order.card + ".amount.right"])
        XCTAssertEqual(calls.filter { $0.path == order.path }.count, 1)
        XCTAssertEqual(calls.filter { $0.path == "/v1/orders" }.count, 2)
        XCTAssertEqual(copies, 0)
        XCTAssertEqual(routeIDs, tap.path)
    }

    func testOlderAccountResponseCannotPatchANewOwnersListOrCache() async throws {
        let order = try RetryOrder()
        let old = try await mountList(order)
        let tap = try await begin(order)
        canvas.close()
        fixture.network.client.signOut()
        try fixture.tokens.save(access: "at-b", refresh: "rt-b", scope: "full", account: "user-b")
        fixture.orders.checkSession()
        XCTAssertTrue(old.isLeft)
        let fresh = try await mountList(order)
        XCTAssertFalse(old === fresh)
        XCTAssertEqual(fresh.owner.account, "user-b")
        let initial = fresh.snapshot
        let cache = fixture.orders.cache
        let before = cache.readList(
            account: fresh.owner.account,
            loginEpoch: fresh.owner.loginEpoch,
            scope: order.scope
        )
        finish(tap, with: try order.repair())
        await canvas.pump()
        try await waitForRetry(order.card)
        assertSamePage(fresh.snapshot, as: initial, items: initial.items)
        XCTAssertEqual(cache.readList(account: fresh.owner.account, loginEpoch: fresh.owner.loginEpoch,
                                      scope: order.scope), before)
        XCTAssertNil(cache.readDetail(
            account: fresh.owner.account,
            loginEpoch: fresh.owner.loginEpoch,
            orderId: order.id
        ))
        XCTAssertEqual(calls.filter { $0.path == order.path }.count, 1)
        XCTAssertEqual(copies, 0)
    }

    func testRateLimitOnOneCardBlocksSharedOrderActionsAndRetry() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let before = list.snapshot
        let tap = try await begin(order)
        finish(tap, with: .envelope(code: 42901, data: "{}", headers: ["Retry-After": "60"]))
        try await waitForRetry(order.card, enabled: false)
        XCTAssertTrue(fixture.orders.hub.gate.active)
        XCTAssertTrue(list.snapshot.blocked)
        XCTAssertFalse(list.refresh())
        XCTAssertFalse(list.setPlatform("jd"))
        let blocked = try retry(in: order.card, enabled: false)
        A11yTree.activate(blocked)
        await canvas.pump()
        assertSamePage(list.snapshot, as: before, items: before.items)
        assertSingle(tap, order: order)
    }

    private func card(_ container: String) throws -> A11yNode {
        let rows = elements.filter {
            $0.inside(container) && $0.isButton && ["order.number", "order.maskedNumber"].contains($0.id)
        }
        return try XCTUnwrap(rows.count == 1 ? rows.first : nil, A11yTree.dump(elements))
    }

    private func assertSamePage(_ after: OrderListSnapshot, as before: OrderListSnapshot, items: [OrderSummary]) {
        XCTAssertEqual(after.phase, .content)
        XCTAssertEqual(after.query, before.query)
        XCTAssertEqual(after.searchText, before.searchText)
        XCTAssertEqual(after.items, items)
        XCTAssertEqual(after.nextCursor, before.nextCursor)
        XCTAssertEqual(after.earliestVisibleDate, before.earliestVisibleDate)
        XCTAssertFalse(after.refreshing || after.loadingMore)
        XCTAssertNil(after.error)
        XCTAssertNil(after.pageError)
    }

    private func checkSuccess(_ order: RetryOrder, list: OrderListController,
                              initial: OrderListSnapshot, tap: Attempt) async throws {
        await waitForAmount(order.card + ".amount.right", value: OrderVisualData.money(450), in: order.card)
        var expected = initial.items
        let index = try XCTUnwrap(expected.firstIndex { $0.orderId == order.id })
        expected[index] = order.wanted.summary
        assertSamePage(list.snapshot, as: initial, items: expected)
        assertSingle(tap, order: order)
    }
}

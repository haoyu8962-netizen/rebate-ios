@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import Router
import XCTest

@MainActor
final class OrderAmountRetryConsistencyTests: OrderAmountRetryCase {
    func testServerErrorDoesNotClearTheListAndNextDetailShowsTheRepairedValues() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let before = list.snapshot
        let first = try await begin(order)
        finish(first, with: .envelope(code: 50001, data: "{}", headers: [:]))
        try await waitForRetry(order.card)
        assertSingle(first, order: order)
        XCTAssertEqual(list.snapshot.phase, .content)
        XCTAssertEqual(list.snapshot.query, before.query)
        XCTAssertEqual(list.snapshot.items, before.items)
        let second = try await begin(order)
        finish(second, with: try order.reply(order.complete))
        await waitForAmount(order.card + ".amount.right", value: OrderVisualData.money(450), in: order.card)
        assertSingle(second, order: order)
        XCTAssertEqual(list.snapshot.items.first, order.wanted.summary)
        XCTAssertEqual(list.snapshot.items.last, before.items.last)
        // 此时才显式进详情。新页面正常重取同一份已补全数据，不要求绕过 getOrder。
        let controller = try await mountDetail(order, data: order.complete)
        await waitForAmount("orderDetail.amount.rebate", value: OrderVisualData.money(450), in: "order.amounts")
        XCTAssertEqual(probe["orderDetail.amount.paid"]?.text, OrderVisualData.money(3990))
        XCTAssertEqual(controller.snapshot.detail, order.wanted)
        XCTAssertEqual(calls.filter { $0.path == order.path && $0.method == "GET" }.count, 3)
        XCTAssertEqual(calls.filter { $0.path == "/v1/orders" }.count, 1)
        XCTAssertEqual(copies, 0)
    }

    func testDetailRetryCannotOverwriteTheSameIDInANewerListQuery() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let detail = try await mountDetail(order)
        let tap = try await begin(order, detail: true)
        var newer = order.complete
        newer["title"] = "重新查询的本机水杯样例"
        newer["pay_amount_fen"] = 5680
        newer["est_rebate_fen"] = 591
        script.ok("GET /v1/orders", try order.listJSON(target: newer))
        list.updateSearchText("水杯")
        XCTAssertTrue(list.submitSearch())
        await waitUntil("等待相同订单的新查询结果") {
            list.snapshot.items.first?.estRebateFen == 591 && list.snapshot.phase == .content
        }
        let refreshed = list.snapshot
        finish(tap, with: try order.repair())
        await waitUntil("详情本身在原页面仍有效，应正常结束补取") {
            detail.snapshot.detail?.summary.estRebateFen == 450
        }
        await canvas.pump()
        XCTAssertEqual(list.snapshot.query, refreshed.query)
        XCTAssertEqual(list.snapshot.items, refreshed.items)
        XCTAssertEqual(routeIDs, tap.path)
        XCTAssertEqual(calls.filter { $0.path == order.path }.count, 2)
        XCTAssertEqual(copies, 0)
    }

    /// 30701 是不可见、已超可见期或没有这笔订单。只约束数据归属和无误操作，不替产品决定原卡的去留。
    func testUnavailableOrderDoesNotBorrowAmountsOrRemoveTheNeighbor() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let original = try XCTUnwrap(list.snapshot.items.first)
        let neighbor = try XCTUnwrap(list.snapshot.items.last)
        XCTAssertNotEqual(original.orderId, neighbor.orderId)
        let tap = try await begin(order)
        finish(tap, with: .envelope(code: 30701, data: "{}", headers: [:]))
        await canvas.pump(0.6)
        assertSingle(tap, order: order)
        XCTAssertEqual(list.snapshot.items.first { $0.orderId == neighbor.orderId }, neighbor)
        if let row = list.snapshot.items.first(where: { $0.orderId == order.id }) {
            XCTAssertNil(row.payAmountFen)
            XCTAssertNil(row.estRebateFen)
        }
        XCTAssertTrue(elements.contains { $0.inside(order.card + "2") && $0.id == "order.number" })
    }
}

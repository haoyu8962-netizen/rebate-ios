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
final class OrderDetailAmountRetryTests: OrderAmountRetryCase {
    private let area = "order.amounts"

    func testOnlyAmountsChangeOnBothPagesWithoutReloadingTheList() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order, filtered: true)
        let controller = try await mountDetail(order)
        let before = list.snapshot
        let original = try XCTUnwrap(controller.snapshot.detail)
        let progress = timeline()
        XCTAssertFalse(progress.isEmpty)
        let tap = try await begin(order, detail: true, twice: true)
        XCTAssertEqual(controller.snapshot.phase, .content)
        XCTAssertEqual(controller.snapshot.detail, original)
        XCTAssertEqual(list.snapshot.items, before.items)
        XCTAssertEqual(timeline(), progress)
        finish(tap, with: try order.repair())
        await expectRestored(order, controller: controller, main: OrderVisualData.money(450), tap: tap)
        XCTAssertEqual(timeline(), progress)
        XCTAssertEqual(probe["orderDetail.amount.paid"]?.text, OrderVisualData.money(3990))
        XCTAssertTrue(stops.contains { $0.contains("本机水杯样例") })
        XCTAssertFalse(stops.contains { $0.contains("不得替换原商品资料") })
        fixture.routing.router.path.removeAll()
        XCTAssertTrue(controller.isLeft)
        mount(OrderListRouteView(destination: RouteDestination(route: "OrderList")))
        await waitForCard(order)
        await waitForAmount(order.card + ".amount.right", value: OrderVisualData.money(450), in: order.card)
        XCTAssertTrue(fixture.orders.listConfig?.controller === list)
        XCTAssertEqual(list.snapshot.query, before.query)
        XCTAssertEqual(list.snapshot.searchText, before.searchText)
        var expected = before.items
        let index = try XCTUnwrap(expected.firstIndex { $0.orderId == order.id })
        expected[index] = order.wanted.summary
        XCTAssertEqual(list.snapshot.items, expected)
        XCTAssertEqual(calls.filter { $0.path == "/v1/orders" }.count, 1)
        XCTAssertEqual(calls.filter { $0.path == order.path }.count, 2)
        XCTAssertEqual(copies, 0)
    }

    func testSettledRetryUsesActualAndDoesNotReplaceTheExplanationOrTimeline() async throws {
        let order = try RetryOrder(.settled)
        let controller = try await mountDetail(order)
        let initial = timeline()
        let tap = try await begin(order, detail: true)
        finish(tap, with: try order.repair())
        await expectRestored(order, controller: controller, main: OrderVisualData.money(320), tap: tap)
        XCTAssertEqual(probe["orderDetail.amount.paid"]?.text, OrderVisualData.money(12900))
        XCTAssertEqual(probe["orderDetail.amount.rebate.label"]?.text, "实返")
        XCTAssertEqual(timeline(), initial)
        XCTAssertFalse(initial.isEmpty)
    }

    func testReversalRetryUsesClawbackWithNegativeSign() async throws {
        let order = try RetryOrder(.reversed)
        let controller = try await mountDetail(order)
        let tap = try await begin(order, detail: true)
        finish(tap, with: try order.repair())
        await expectRestored(order, controller: controller, main: OrderVisualData.money(-800), tap: tap)
        XCTAssertEqual(probe["orderDetail.amount.paid"]?.text, OrderVisualData.money(19900))
        XCTAssertEqual(probe["orderDetail.amount.rebate.label"]?.text, "扣回")
    }

    func testSharedOrderRetainsTheMaskAndCannotAdoptAFullNumber() async throws {
        let order = try RetryOrder(.shared)
        fixture.orders.mask.set(true)
        let controller = try await mountDetail(order)
        let prior = controller.snapshot.detail
        var exposed = order.complete
        exposed.removeValue(forKey: "masked_order_no")
        exposed["order_no"] = "3741234567890123456"
        exposed["is_other_product"] = false
        exposed["title"] = "不得显示的自购标题"
        let rejected = try await begin(order, detail: true)
        finish(rejected, with: try order.reply(exposed))
        try await waitForRetry(area)
        assertSingle(rejected, order: order)
        XCTAssertEqual(controller.snapshot.detail, prior)
        XCTAssertFalse(stops.contains { $0.contains("3741234567890123456") || $0.contains("不得显示的自购标题") })
        let valid = try await begin(order, detail: true)
        finish(valid, with: try order.repair())
        await expectRestored(order, controller: controller, main: "****", tap: valid)
        XCTAssertTrue(fixture.orders.mask.hidden)
        XCTAssertEqual(probe["orderDetail.amount.rebate.label"]?.text, "预估推广收益")
        XCTAssertEqual(probe["orderDetail.amount.paid"]?.text, OrderVisualData.money(2680))
        XCTAssertTrue(stops.contains { $0.contains("金额已隐藏") })
        XCTAssertFalse(stops.contains { $0.contains(OrderVisualData.money(60)) })
        XCTAssertFalse(elements.contains { $0.id == "order.copy" })
        XCTAssertFalse(A11yPostTap.announcements.contains { $0.text?.contains(OrderVisualData.money(60)) == true })
        XCTAssertEqual(controller.snapshot.detail?.summary.maskedOrderNo, "3756****21")
        XCTAssertNil(controller.snapshot.detail?.summary.orderNo)
    }

    func testWrongOrderChangedStatusAndFailureDoNotEraseDetailOrBlockFreshRetry() async throws {
        let order = try RetryOrder()
        let controller = try await mountDetail(order)
        let initial = controller.snapshot.detail
        let progress = timeline()
        var mismatched = order.complete
        mismatched["order_id"] = "H"
        var changed = order.complete
        changed["display_status"] = "CREDITED"
        changed["actual_fen"] = 123
        let replies: [Reply] = try [
            order.reply(mismatched), order.reply(changed), order.reply(order.missing),
            .envelope(code: 50001, data: "{}", headers: [:]),
        ]
        for reply in replies {
            let tap = try await begin(order, detail: true)
            finish(tap, with: reply)
            try await waitForRetry(area)
            XCTAssertEqual(controller.snapshot.phase, .content)
            XCTAssertEqual(controller.snapshot.detail, initial)
            XCTAssertEqual(timeline(), progress)
            assertSingle(tap, order: order)
        }
        let valid = try await begin(order, detail: true)
        finish(valid, with: try order.repair())
        await expectRestored(order, controller: controller, main: OrderVisualData.money(450), tap: valid)
    }

    func testPoppedDetailCannotWriteTheListOrTheCachedReceipt() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let controller = try await mountDetail(order)
        let initial = controller.snapshot.detail
        let before = list.snapshot
        let owner = controller.owner
        let cache = fixture.orders.cache
        let cached = cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: order.id)
        XCTAssertNotNil(cached)
        let tap = try await begin(order, detail: true)
        fixture.routing.router.path.removeAll()
        XCTAssertTrue(controller.isLeft)
        canvas.close()
        finish(tap, with: try order.repair())
        await quietWindow(0.5)
        XCTAssertEqual(controller.snapshot.detail, initial)
        XCTAssertEqual(list.snapshot.items, before.items)
        XCTAssertEqual(
            cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: order.id),
            cached
        )
        XCTAssertTrue(routeIDs.isEmpty)
        XCTAssertEqual(copies, 0)
    }

    func testSessionSwitchClearsTheDetailAndRejectsItsPendingRetry() async throws {
        let order = try RetryOrder()
        let controller = try await mountDetail(order)
        let tap = try await begin(order, detail: true)
        fixture.network.client.signOut()
        try fixture.tokens.save(access: "at-b", refresh: "rt-b", scope: "full", account: "user-b")
        fixture.orders.checkSession()
        XCTAssertEqual(controller.snapshot.phase, .cleared)
        XCTAssertNil(controller.snapshot.detail)
        XCTAssertTrue(routeIDs.isEmpty)
        finish(tap, with: try order.repair())
        await quietWindow(0.5)
        XCTAssertNil(controller.snapshot.detail)
        XCTAssertEqual(controller.snapshot.phase, .cleared)
        XCTAssertNil(fixture.orders.cache.readDetail(account: "user-b", loginEpoch: fixture.tokens.loginEpoch,
                                                     orderId: order.id))
        XCTAssertEqual(copies, 0)
    }

    func testDetailRetryRateLimitAppliesToTheRetainedListAsWell() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let controller = try await mountDetail(order)
        let initial = controller.snapshot.detail
        let tap = try await begin(order, detail: true)
        finish(tap, with: .envelope(code: 42901, data: "{}", headers: ["Retry-After": "60"]))
        try await waitForRetry(area, enabled: false)
        XCTAssertTrue(fixture.orders.hub.gate.active)
        XCTAssertTrue(controller.snapshot.blocked)
        XCTAssertTrue(list.snapshot.blocked)
        XCTAssertFalse(controller.refresh())
        XCTAssertFalse(list.refresh())
        A11yTree.activate(try retry(in: area, enabled: false))
        await canvas.pump()
        XCTAssertEqual(controller.snapshot.detail, initial)
        assertSingle(tap, order: order)
    }

    private func timeline() -> [String] {
        elements.filter { $0.id.hasPrefix("orderDetail.timeline.") }.map { $0.id + "/" + $0.label + "/" + $0.value }
    }

    private func expectRestored(_ order: RetryOrder, controller: OrderDetailController, main: String,
                                tap: Attempt) async {
        await waitForAmount("orderDetail.amount.rebate", value: main, in: area)
        XCTAssertEqual(controller.snapshot.phase, .content)
        XCTAssertEqual(controller.snapshot.detail, order.wanted)
        XCTAssertFalse(controller.snapshot.refreshing)
        XCTAssertNil(controller.snapshot.copyToast)
        assertSingle(tap, order: order)
    }
}

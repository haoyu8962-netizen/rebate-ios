@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import Router
import UIKit
import XCTest

@MainActor
final class OrderRetryRecoveryTests: OrderAmountRetryCase {
    private let area = "order.amounts"
    private let paid = "orderDetail.amount.paid"
    private let rebate = "orderDetail.amount.rebate"

    func testListRecoversOnlyPaidAndSpeaksMissingEstimateWithoutRetry() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order, filtered: true)
        let before = list.snapshot
        var data = order.complete
        data["est_rebate_fen"] = NSNull()
        let tap = try await begin(order)
        finish(tap, with: try order.reply(data))
        let main = order.card + ".amount.right"
        await waitForAmount(main, value: "—", in: order.card)
        assertSingle(tap, order: order)
        XCTAssertEqual(list.snapshot.query, before.query)
        var expected = before.items
        let index = try XCTUnwrap(expected.firstIndex { $0.orderId == order.id })
        expected[index].payAmountFen = 3990
        XCTAssertEqual(list.snapshot.items, expected)
        XCTAssertEqual(probe[main + ".label"]?.text, "预估返")
        XCTAssertNil(probe[order.card + ".amount.left"])
        let label = try cardSpeech(order)
        XCTAssertTrue(label.contains("预估返暂时取不到"))
        XCTAssertTrue(label.contains("实付金额" + OrderVisualData.money(3990)))
        XCTAssertFalse(label.contains(OrderVisualData.money(0)) || label.contains("—"))
    }

    func testDetailRecoversRealZeroActualWithoutInventingPaidOrReusingEstimate() async throws {
        let order = try RetryOrder(.settled)
        let controller = try await mountDetail(order)
        var expected = try XCTUnwrap(controller.snapshot.detail)
        expected.summary.actualFen = 0
        var data = order.missing
        data["actual_fen"] = 0
        let tap = try await begin(order, detail: true)
        finish(tap, with: try order.reply(data))
        await waitForAmount(rebate, value: OrderVisualData.money(0), in: area)
        await waitForAmount(paid, value: "—", in: area)
        assertSingle(tap, order: order)
        XCTAssertEqual(controller.snapshot.detail, expected)
        XCTAssertEqual(probe[rebate + ".label"]?.text, "实返")
        XCTAssertEqual(probe[paid + ".label"]?.text, "实付金额")
        assertReadOnce("实返" + OrderVisualData.money(0))
        assertReadOnce("实付金额暂时取不到")
        XCTAssertFalse(elements.contains { $0.inside(area) && $0.label.contains(OrderVisualData.money(450)) })
    }

    func testNoRebateRepairsPaidAloneAndKeepsTheListFreeOfRebateAmounts() async throws {
        let order = try RetryOrder()
        var data = try OrderVisualData.detail("detail_reason_12")
        XCTAssertEqual(data["display_status"] as? String, "NO_REBATE")
        data["order_id"] = order.id
        data["image_url"] = NSNull()
        data["pay_amount_fen"] = NSNull()
        let destination = RouteDestination(route: "OrderList")
        script.ok("GET /v1/orders", try order.listJSON(target: data))
        fixture.orders.mask.set(true)
        let list = fixture.orders.listPage(destination).controller
        mount(OrderListRouteView(destination: destination))
        await waitForCard(order)
        try assertNoRebateCard(order)
        let detail = try await mountDetail(order, data: data)
        let before = list.snapshot
        var expected = try XCTUnwrap(detail.snapshot.detail)
        expected.summary.payAmountFen = 1990
        let tap = try await begin(order, detail: true)
        data["pay_amount_fen"] = 1990
        finish(tap, with: try order.reply(data))
        await waitForAmount(paid, value: OrderVisualData.money(1990), in: area)
        assertSingle(tap, order: order)
        XCTAssertEqual(detail.snapshot.detail, expected)
        XCTAssertNil(probe[rebate])
        XCTAssertNil(probe[rebate + ".label"])
        assertReadOnce("实付金额" + OrderVisualData.money(1990))
        XCTAssertTrue(stops.contains("本单无返利"))
        XCTAssertFalse(stops.contains { $0.contains(OrderVisualData.money(765432)) || $0.contains("金额已隐藏") })
        fixture.routing.router.path.removeAll()
        mount(OrderListRouteView(destination: destination))
        await waitForCard(order)
        try assertNoRebateCard(order)
        XCTAssertTrue(try cardSpeech(order).contains("实付金额" + OrderVisualData.money(1990)))
        XCTAssertEqual(list.snapshot.query, before.query)
        XCTAssertEqual(list.snapshot.items.first, expected.summary)
        XCTAssertEqual(list.snapshot.items.last, before.items.last)
        XCTAssertEqual(calls.filter { $0.path == "/v1/orders" }.count, 1)
        XCTAssertEqual(copies, 0)
    }

    func testSameRoundNewerListStateSurvivesLateDetailAmountReply() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let detail = try await mountDetail(order)
        let before = list.snapshot
        XCTAssertEqual(before.items.first?.orderId, order.id)
        XCTAssertNil(before.items.first?.actualFen)
        let tap = try await begin(order, detail: true)
        // 详情请求未结束时，以公开的 G17 入口模拟该行另一次已成功的回填，不刷新、不切轮。
        var newer = order.complete
        newer["display_status"] = "CREDITED"
        newer["pay_amount_fen"] = 5680
        newer["est_rebate_fen"] = 591
        newer["actual_fen"] = 391
        list.replaceRow(with: try XCTUnwrap(OrderJSON.detail(newer)))
        let changed = list.snapshot
        XCTAssertEqual(changed.query, before.query)
        XCTAssertEqual(changed.items.first?.orderId, order.id)
        XCTAssertEqual(changed.items.first?.displayStatusRaw, "CREDITED")
        XCTAssertEqual(changed.items.first?.payAmountFen, 5680)
        XCTAssertEqual(changed.items.first?.estRebateFen, 591)
        XCTAssertEqual(changed.items.first?.actualFen, 391)
        XCTAssertEqual(changed.items.last, before.items.last)
        finish(tap, with: try order.repair())
        await waitForAmount(rebate, value: OrderVisualData.money(450), in: area)
        assertSingle(tap, order: order)
        XCTAssertEqual(detail.snapshot.detail, order.wanted)
        XCTAssertEqual(list.snapshot.query, changed.query)
        XCTAssertEqual(list.snapshot.items, changed.items)
        XCTAssertEqual(list.snapshot.items.first?.orderId, order.id)
        XCTAssertEqual(list.snapshot.items.first?.actualFen, 391)
        // 只把实际金额改为缺失，再走一次 G17 替换：该行保留，旧的 391 必须清空，其余不变。
        newer["actual_fen"] = NSNull()
        list.replaceRow(with: try XCTUnwrap(OrderJSON.detail(newer)))
        var expected = changed.items
        let index = try XCTUnwrap(expected.firstIndex { $0.orderId == order.id })
        expected[index].actualFen = nil
        let cleared = try XCTUnwrap(list.snapshot.items.first { $0.orderId == order.id })
        XCTAssertNil(cleared.actualFen)
        XCTAssertEqual(list.snapshot.items, expected)
        XCTAssertEqual(list.snapshot.query, before.query)
        XCTAssertEqual(list.snapshot.items.last, before.items.last)
    }

    private func cardSpeech(_ order: RetryOrder) throws -> String {
        let cards = elements.filter { $0.inside(order.card) && $0.id == order.summaryID && $0.isButton }
        let card = try XCTUnwrap(cards.count == 1 ? cards.first : nil, A11yTree.dump(elements))
        XCTAssertTrue(stops.contains(card.label))
        return normalized(card.label)
    }

    private func assertNoRebateCard(_ order: RetryOrder) throws {
        let label = try cardSpeech(order)
        XCTAssertTrue(label.contains("本单无返利"))
        XCTAssertFalse(label.contains("预估返") || label.contains("实返") || label.contains("金额已隐藏"))
        XCTAssertFalse(label.contains(OrderVisualData.money(765432)))
        for suffix in ["right", "right.label", "left", "left.label"] {
            XCTAssertNil(probe[order.card + ".amount." + suffix])
        }
    }

    private func assertReadOnce(_ phrase: String) {
        let labels = elements.filter { $0.inside(area) }.map(\.label)
        let matches = labels.filter { normalized($0).contains(phrase) }
        XCTAssertEqual(matches.count, 1, "\(phrase) 的读屏应只有一项，实际 \(labels)")
        XCTAssertTrue(matches.allSatisfy { stops.contains($0) })
        XCTAssertFalse(labels.contains { $0.contains("—") || $0.contains("****") })
    }

    private func normalized(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace && !"，,：:".contains($0) })
    }
}

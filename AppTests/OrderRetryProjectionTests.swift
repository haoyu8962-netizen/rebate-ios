@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import UIKit
import XCTest

/// 只替换一个字段，保留相同 order_id、合成金额和其它身份字段。无效回包直送本机替身，
/// 不先经过 RetryOrder.reply 的合法性断言，避免用被测解码器判断预期。
@MainActor
final class OrderRetryProjectionTests: OrderAmountRetryCase {
    private let area = "order.amounts"
    private let fullNumber = "3700000000000000123"
    private let foreignMask = "5110****18"
    private let privateTitle = "不应返回的本机商品"
    private let privateKey = "fixture:OTHER_PRIVATE"

    func testListRejectsWrongPlatformAndAmbiguousOrderNumber() async throws {
        let order = try RetryOrder()
        XCTAssertEqual(order.wanted.summary.platform, "jd")
        try await rejectList(order, changes: [("platform", "taobao"), ("masked_order_no", foreignMask)])
    }

    func testListRejectsMalformedAmountEvenIfTheOtherSlotIsValid() async throws {
        try await rejectList(RetryOrder(), changes: [("pay_amount_fen", true), ("est_rebate_fen", "450")])
    }

    func testSharedDetailRejectsChangedProjectionAndForbiddenProductFields() async throws {
        let order = try RetryOrder(.shared)
        XCTAssertTrue(order.wanted.summary.isOtherProduct)
        XCTAssertNil(order.wanted.summary.orderNo)
        XCTAssertEqual(order.wanted.summary.maskedOrderNo, "3756****21")
        try await rejectDetail(order, changes: [
            ("masked_order_no", foreignMask), ("order_no", fullNumber), ("is_other_product", false),
            ("title", privateTitle), ("product_key", privateKey),
        ])
    }

    func testCreditedDetailRequiresSameNumberPlatformAndExactStatus() async throws {
        let order = try RetryOrder(.settled)
        XCTAssertEqual(order.wanted.summary.platform, "taobao")
        XCTAssertEqual(order.wanted.summary.displayStatusRaw, "CREDITED")
        // 两种状态都用实返格，不能仅凭金额口径相同认定可以合并。
        try await rejectDetail(order, changes: [
            ("platform", "jd"), ("order_no", fullNumber), ("display_status", "CREDITED_PART_CLAWED"),
            ("actual_fen", "320"),
        ])
    }

    func testClawbackBooleanIsNeitherOneFenNorAnUnknownAmount() async throws {
        try await rejectDetail(RetryOrder(.reversed), changes: [("clawback_fen", true)])
    }

    private func rejectList(_ order: RetryOrder, changes: [(String, Any)]) async throws {
        let list = try await mountList(order)
        let initial = list.snapshot
        for (field, value) in changes {
            let tap = try await begin(order)
            try await reject(tap, order: order, field: field, value: value)
            XCTAssertEqual(list.snapshot.phase, .content)
            XCTAssertEqual(list.snapshot.items, initial.items, field)
            XCTAssertEqual(list.snapshot.query, initial.query)
            XCTAssertNil(probe[order.card + ".amount.right"])
            let card = try XCTUnwrap(elements.first { $0.inside(order.card) && $0.id == order.summaryID })
            XCTAssertTrue(stops.contains(card.label))
            XCTAssertFalse(card.label.contains("¥") || card.label.contains("暂时取不到"), field)
        }
    }

    private func rejectDetail(_ order: RetryOrder, changes: [(String, Any)]) async throws {
        let shared = order.scope == "share"
        let list = try await mountList(order, hidden: shared)
        let detail = try await mountDetail(order)
        let initial = try XCTUnwrap(detail.snapshot.detail)
        let before = list.snapshot
        let owner = detail.owner
        let cache = fixture.orders.cache
        let cached = try XCTUnwrap(cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch,
                                                    orderId: order.id))
        for (field, value) in changes {
            let tap = try await begin(order, detail: true)
            try await reject(tap, order: order, field: field, value: value)
            XCTAssertEqual(detail.snapshot.phase, .content)
            XCTAssertEqual(detail.snapshot.detail, initial, field)
            XCTAssertEqual(list.snapshot.query, before.query)
            XCTAssertEqual(list.snapshot.items, before.items, field)
            XCTAssertEqual(cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: order.id),
                           cached, field)
            XCTAssertNil(probe["orderDetail.amount.paid"])
            XCTAssertNil(probe["orderDetail.amount.rebate"])
            if shared {
                XCTAssertTrue(fixture.orders.mask.hidden)
                XCTAssertFalse(elements.contains { $0.id == "order.copy" })
                XCTAssertFalse(elements.contains { node in
                    (node.object.accessibilityCustomActions ?? []).contains { $0.name.hasPrefix("复制订单号") }
                })
            }
        }
    }

    private func reject(_ tap: Attempt, order: RetryOrder, field: String, value: Any) async throws {
        var data = order.complete
        data[field] = value
        finish(tap, with: try .envelope(code: 0, data: RetryOrder.json(data), headers: [:]))
        await canvas.pump()
        try await waitForRetry(tap.container)
        assertSingle(tap, order: order)
        let spoken = stops + A11yPostTap.announcements.compactMap(\.text)
        let visible = probe.records.values.map(\.text)
        let forbidden = [fullNumber, foreignMask, privateTitle, privateKey, OrderVisualData.money(60)]
        for text in forbidden {
            XCTAssertFalse(spoken.contains { $0.contains(text) }, field)
            XCTAssertFalse(visible.contains { $0.contains(text) }, field)
        }
    }
}

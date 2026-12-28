@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import UIKit
import XCTest

/// 详情的实返和扣回字段与列表不同。只验当前状态应展示的位置，不能用预估值或差额补缺。
@MainActor
final class OrderDetailAmountDisplayTests: OrderAmountDisplayCase {
    private let main = "orderDetail.amount.rebate"
    private let paid = "orderDetail.amount.paid"

    func testPaidAndEstimateFailIndependentlyAndZeroIsAValue() async throws {
        let missingEstimate = try await detail("detail_estimated", evidence: "order-detail-missing-estimate") {
            $0["est_rebate_fen"] = NSNull()
            $0["pay_amount_fen"] = 0
        }
        noFailure(missingEstimate)
        try assertValue(main, label: "预估返", value: "—", scene: missingEstimate)
        try assertValue(paid, label: "实付金额", value: OrderVisualData.money(0), scene: missingEstimate)
        XCTAssertNotNil(host?.probes["orderDetail.creditPill"])
        let missingPaid = try await detail("detail_price_compare_risk") {
            $0.removeValue(forKey: "pay_amount_fen")
            $0["est_rebate_fen"] = 0
        }
        noFailure(missingPaid)
        try assertValue(main, label: "预估返", value: OrderVisualData.money(0), scene: missingPaid)
        try assertValue(paid, label: "实付金额", value: "—", scene: missingPaid)
    }

    func testSettledAndReversedRequireTheirOwnAmountRatherThanTheEstimate() async throws {
        let settled = try await detail("detail_settled") {
            $0.removeValue(forKey: "actual_fen")
            $0["est_rebate_fen"] = 98765
        }
        noFailure(settled)
        try assertValue(main, label: "实返", value: "—", scene: settled)
        try assertValue(paid, label: "实付金额", value: OrderVisualData.money(12900), scene: settled)
        assertAbsentFromAmounts(OrderVisualData.money(98765), scene: settled)
        let reversed = try await detail("detail_clawed_back") {
            $0["clawback_fen"] = NSNull()
            $0["actual_fen"] = 87654
        }
        noFailure(reversed)
        try assertValue(main, label: "扣回", value: "—", scene: reversed)
        try assertValue(paid, label: "实付金额", value: OrderVisualData.money(19900), scene: reversed)
        assertAbsentFromAmounts(OrderVisualData.money(87654), scene: reversed)
        XCTAssertNotNil(host?.probes["orderDetail.reason.title"])
    }

    func testPartialClawbackInStatusDoesNotSupplyMissingSettledAmount() async throws {
        let scene = try await detail("detail_part_clawed") {
            $0["actual_fen"] = NSNull()
        }
        noFailure(scene)
        try assertValue(main, label: "实返", value: "—", scene: scene)
        try assertValue(paid, label: "实付金额", value: OrderVisualData.money(15900), scene: scene)
        let status = try record("orderDetail.status.title").text
        XCTAssertTrue(status.contains(OrderVisualData.money(400)))
        assertAbsentFromAmounts(OrderVisualData.money(400), scene: scene)
    }

    func testMissingTemplateVariableDoesNotBecomeADashOrRemoveActualPayment() async throws {
        let scene = try await detail("detail_part_clawed") {
            $0.removeValue(forKey: "clawback_fen")
        }
        noMissing(scene)
        let status = try record("orderDetail.status.title").text
        XCTAssertTrue(status.contains("已结算"))
        XCTAssertFalse(status.contains("{z}") || status.contains("¥") || status.contains("—"))
        try assertValue(main, label: "实返", value: OrderVisualData.money(140), scene: scene)
        try assertValue(paid, label: "实付金额", value: OrderVisualData.money(15900), scene: scene)
    }

    func testShareKeepsItsOwnLabelsAndMaskedIdentity() async throws {
        let estimate = try await detail("detail_share") {
            $0.removeValue(forKey: "est_rebate_fen")
        }
        noFailure(estimate)
        try assertValue(main, label: "预估推广收益", value: "—", scene: estimate)
        try assertValue(paid, label: "实付金额", value: OrderVisualData.money(2680), scene: estimate)
        XCTAssertFalse(estimate.nodes.contains { $0.id == "order.copy" })
        let settled = try await detail("detail_settled") {
            $0.removeValue(forKey: "order_no")
            $0["masked_order_no"] = "7136****91"
            $0["actual_fen"] = NSNull()
        }
        noFailure(settled)
        try assertValue(main, label: "推广收益", value: "—", scene: settled)
        try assertValue(paid, label: "实付金额", value: OrderVisualData.money(12900), scene: settled)
        XCTAssertFalse(settled.nodes.contains { $0.id == "order.copy" })
        XCTAssertFalse(settled.stops.contains { $0.contains("复制订单号") })
    }

    func testMaskHidesMissingIncomeAndTheSeparateClawbackInTheStatus() async throws {
        let scene = try await detail("detail_part_clawed", hidden: true, evidence: "order-detail-mask-missing") {
            $0["actual_fen"] = NSNull()
        }
        noMissing(scene)
        try assertValue(main, label: "实返", value: "****", scene: scene)
        try assertValue(paid, label: "实付金额", value: OrderVisualData.money(15900), scene: scene)
        let status = try record("orderDetail.status.title").text
        XCTAssertFalse(status.contains("¥"))
        XCTAssertTrue(scene.nodes.contains { $0.id == "order.mask" && $0.label == "显示金额" && $0.isButton })
        for fen: Int64 in [400, 540] {
            let money = OrderVisualData.money(fen)
            XCTAssertFalse(scene.stops.contains { $0.contains(money) }, "隐藏时读屏泄漏 \(money)")
            XCTAssertFalse(host?.probes.records.values.contains { $0.text.contains(money) } == true)
        }
    }

    func testMaskLeavesTheMissingPaidSlotReadable() async throws {
        let scene = try await detail("detail_share", hidden: true) {
            $0["pay_amount_fen"] = NSNull()
        }
        noFailure(scene)
        try assertValue(main, label: "预估推广收益", value: "****", scene: scene)
        try assertValue(paid, label: "实付金额", value: "—", scene: scene)
        XCTAssertFalse(scene.stops.contains { $0.contains(OrderVisualData.money(60)) })
    }

    func testUnreportedDepositAndUnpaidPresaleAreExempt() async throws {
        let pending = try await detail("detail_presale") {
            $0["pay_amount_fen"] = NSNull()
        }
        noMissing(pending)
        XCTAssertNil(host?.probes[main])
        XCTAssertNil(host?.probes[paid])
        XCTAssertTrue(pending.stops.contains { $0.contains("已付定金") })
        XCTAssertFalse(pending.stops.contains { $0.contains("¥") })
        let unpaid = try await detail("detail_reason_06") {
            XCTAssertEqual($0["reason"] as? String, "PRESALE_UNPAID")
            $0.removeValue(forKey: "pay_amount_fen")
        }
        noMissing(unpaid)
        XCTAssertNil(host?.probes[paid])
        try assertValue(main, label: "返利", value: OrderVisualData.money(0), scene: unpaid)
        XCTAssertNotNil(host?.probes["orderDetail.reason.title"])
    }

    func testRegularInvalidOrderKeepsItsFixedZeroWhenPaidIsMissing() async throws {
        // 该历史夹具虽叫 no_rebate，状态是 INVALID。
        let scene = try await detail("detail_no_rebate") {
            XCTAssertEqual($0["display_status"] as? String, "INVALID")
            XCTAssertEqual($0["reason"] as? String, "REFUND")
            $0["pay_amount_fen"] = NSNull()
        }
        noFailure(scene)
        try assertValue(main, label: "返利", value: OrderVisualData.money(0), scene: scene)
        try assertValue(paid, label: "实付金额", value: "—", scene: scene)
        assertAbsentFromAmounts(OrderVisualData.money(765432), scene: scene)
    }

    func testUnknownStatusNeverSynthesizesARebateOrAnErrorBlock() async throws {
        let valid = try await detail("detail_unknown")
        noMissing(valid)
        XCTAssertNil(host?.probes[main])
        try assertValue(paid, label: "实付金额", value: OrderVisualData.money(1990), scene: valid)
        let absent = try await detail("detail_unknown") {
            $0.removeValue(forKey: "pay_amount_fen")
        }
        noMissing(absent)
        XCTAssertNil(host?.probes[main])
        XCTAssertNil(host?.probes[paid])
        XCTAssertTrue(absent.stops.contains("状态更新中"))
        XCTAssertFalse(absent.stops.contains { $0.contains("FUTURE_STATUS") || $0.contains("¥") })
    }

    func testNoRebateHasOnlyOneApplicableSlotSoMissingPaidFailsLocally() async throws {
        let scene = try await detail("detail_reason_12") {
            XCTAssertEqual($0["display_status"] as? String, "NO_REBATE")
            $0["pay_amount_fen"] = NSNull()
        }
        XCTAssertTrue(scene.stops.contains("本单无返利"))
        try assertLocalFailure(scene)
    }

    func testSettledWithoutActualOrPaidDoesNotUseEstimateToAvoidLocalFailure() async throws {
        let scene = try await detail("detail_null_money", evidence: "order-detail-local-error")
        XCTAssertTrue(scene.stops.contains("已结算"))
        XCTAssertFalse(scene.nodes
            .contains { $0.inside("order.amounts") && $0.label.contains(OrderVisualData.money(450)) })
        try assertLocalFailure(scene)
    }

    func testAllMissingStillShowsRetryAndKeepsHintEvenWithMaskOn() async throws {
        let scene = try await detail("detail_estimated", hidden: true) {
            $0["est_rebate_fen"] = NSNull()
            $0.removeValue(forKey: "pay_amount_fen")
        }
        XCTAssertNotNil(host?.probes["orderDetail.creditPill"])
        XCTAssertTrue(scene.nodes.contains { $0.id == "orderDetail.hint" })
        try assertLocalFailure(scene)
    }

    private func assertLocalFailure(_ scene: Frame) throws {
        XCTAssertNil(host?.probes[main])
        XCTAssertNil(host?.probes[paid])
        XCTAssertNotNil(host?.probes["orderDetail.status.title"])
        XCTAssertNotNil(host?.probes["orderDetail.product"])
        XCTAssertNotNil(host?.probes["orderDetail.timeline"])
        XCTAssertTrue(scene.nodes.contains { $0.id == "orderDetail.status" && $0.isHeader })
        XCTAssertTrue(scene.nodes.contains { $0.id == "orderDetail.timeline.paid" })
        XCTAssertTrue(scene.nodes.contains { $0.inside("orderDetail.product") && !$0.label.isEmpty })
        try failure(scene, container: "order.amounts", card: "orderDetail.statusCard")
    }

    private func assertAbsentFromAmounts(_ money: String, scene: Frame) {
        XCTAssertFalse(scene.nodes.contains { $0.inside("order.amounts") && $0.label.contains(money) })
        XCTAssertFalse(host?.probes.records.contains { key, value in
            key.hasPrefix("orderDetail.amount.") && value.text.contains(money)
        } == true)
    }
}

@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import UIKit
import XCTest

/// 第四批新稿只画一个主金额。整卡读屏仍包含实付，不能把它错误地当成返利补位。
@MainActor
final class OrderListAmountDisplayTests: OrderAmountDisplayCase {
    func testEstimatedStatusesWithPaidAmountUseOneDashAndReadTheMissingValue() async throws {
        var rows: [[String: Any]] = []
        for (index, state) in ["PAID", "WAITING", "CREDITING", "RIGHTS_PENDING", "REVIEWING"].enumerated() {
            var order = try row(state, id: String(index + 11))
            order["pay_amount_fen"] = 4560
            if index.isMultiple(of: 2) {
                order["est_rebate_fen"] = NSNull()
            } else {
                order.removeValue(forKey: "est_rebate_fen")
            }
            rows.append(order)
        }
        let scene = try await list(rows, evidence: "orders-amount-missing-estimates")
        noFailure(scene)
        for id in ["11", "12", "13", "14", "15"] {
            let node = try summary(scene, id: id)
            let prefix = "order.card.\(id).amount."
            try assertValue(prefix + "right", label: "预估返", value: "—", scene: scene, summary: node)
            XCTAssertNil(host?.probes[prefix + "left"])
            XCTAssertTrue(normalized(node.label).contains("实付金额" + OrderVisualData.money(4560)))
            XCTAssertFalse(node.label.contains(OrderVisualData.money(0)))
        }
    }

    func testMissingPaidIsOnlySpokenAndRealZeroRemainsZero() async throws {
        var missing = try row("PAID", id: "21")
        missing.removeValue(forKey: "pay_amount_fen")
        missing["est_rebate_fen"] = 0
        var zero = try row("WAITING", id: "22")
        zero["pay_amount_fen"] = 0
        zero["est_rebate_fen"] = 120
        let scene = try await list([missing, zero])
        noFailure(scene)
        let first = try summary(scene, id: "21")
        try assertValue("order.card.21.amount.right", label: "预估返", value: OrderVisualData.money(0),
                        scene: scene, summary: first)
        XCTAssertTrue(normalized(first.label).contains("实付金额暂时取不到"))
        XCTAssertNil(host?.probes["order.card.21.amount.left"])
        let second = try summary(scene, id: "22")
        try assertValue("order.card.22.amount.right", label: "预估返", value: OrderVisualData.money(120),
                        scene: scene, summary: second)
        XCTAssertTrue(normalized(second.label).contains("实付金额" + OrderVisualData.money(0)))
        XCTAssertFalse(second.label.contains("暂时取不到"))
    }

    func testUnavailableListFieldsDoNotTurnIntoGuessedAmountsOrMissingValues() async throws {
        let states = ["CREDITED", "CREDITED_PART_CLAWED", "CLAWED_BACK"]
        var orders: [[String: Any]] = []
        for (index, state) in states.enumerated() {
            var item = try row(state, id: String(index + 31))
            item["est_rebate_fen"] = 98765
            item["pay_amount_fen"] = 1280
            orders.append(item)
        }
        let scene = try await list(orders)
        noMissing(scene)
        for (id, label) in [("31", "实返"), ("32", "实返"), ("33", "扣回")] {
            let node = try summary(scene, id: id)
            let slot = "order.card.\(id).amount.right"
            XCTAssertEqual(try record(slot + ".label").text, label)
            XCTAssertNil(host?.probes[slot], "G-O02，OrderSummary 没有实际入账和扣回字段")
            XCTAssertFalse(node.label.contains(OrderVisualData.money(98765)))
            XCTAssertFalse(node.label.contains("{z}"))
            XCTAssertFalse(node.label.contains("预估返"))
        }
    }

    func testShareUsesPromotionIncomeAndNeverReadsUnmaskedOrderNumbers() async throws {
        var estimated = try row("PAID", id: "41", share: true)
        estimated["est_rebate_fen"] = NSNull()
        var settled = try row("CREDITED", id: "42", share: true)
        settled["est_rebate_fen"] = 87654
        let scene = try await list([estimated, settled], share: true)
        noFailure(scene)
        let first = try summary(scene, id: "41", share: true)
        try assertValue("order.card.41.amount.right", label: "预估推广收益", value: "—", scene: scene, summary: first)
        XCTAssertFalse(first.label.contains("预估返"))
        let second = try summary(scene, id: "42", share: true)
        XCTAssertEqual(try record("order.card.42.amount.right.label").text, "推广收益")
        XCTAssertNil(host?.probes["order.card.42.amount.right"])
        XCTAssertFalse(second.label.contains("暂时取不到") || second.label.contains(OrderVisualData.money(87654)))
    }

    func testMaskHidesUnknownAndKnownEstimateButNotPaidOrDeposit() async throws {
        var missing = try row("PAID", id: "51")
        missing["est_rebate_fen"] = NSNull()
        var shown = try row("PAID", id: "52")
        shown["est_rebate_fen"] = 98765
        var deposit = try row("DEPOSIT_PAID", id: "53")
        deposit["pay_amount_fen"] = 3000
        let scene = try await list([missing, shown, deposit], hidden: true, evidence: "orders-amount-mask")
        noMissing(scene)
        for id in ["51", "52"] {
            let node = try summary(scene, id: id)
            try assertValue("order.card.\(id).amount.right", label: "预估返", value: "****",
                            scene: scene, summary: node)
            XCTAssertTrue(normalized(node.label).contains("实付金额" + OrderVisualData.money(4560)))
            XCTAssertFalse(node.label.contains(OrderVisualData.money(98765)))
        }
        let third = try summary(scene, id: "53")
        try assertValue("order.card.53.amount.left", label: "已付定金", value: OrderVisualData.money(3000),
                        scene: scene, summary: third)
        XCTAssertFalse(third.label.contains("金额已隐藏"))
        XCTAssertTrue(scene.nodes.contains { $0.id == "order.mask" && $0.label == "显示金额" && $0.isButton })
    }

    func testPresaleUnknownAndNoRebateDoNotCreateARebateSlot() async throws {
        var deposit = try row("DEPOSIT_PAID", id: "61")
        deposit["pay_amount_fen"] = NSNull()
        var presale = try row("INVALID", id: "62")
        presale["pay_amount_fen"] = NSNull()
        presale["reason"] = "PRESALE_UNPAID"
        var unknown = try row("FUTURE_STATUS", id: "63")
        unknown["pay_amount_fen"] = NSNull()
        let none = try row("NO_REBATE", id: "64")
        let scene = try await list([deposit, presale, unknown, none])
        noMissing(scene)
        for id in ["61", "63", "64"] {
            let node = try summary(scene, id: id)
            let prefix = "order.card.\(id).amount."
            XCTAssertNil(host?.probes[prefix + "right"])
            XCTAssertNil(host?.probes[prefix + "right.label"])
            XCTAssertNil(host?.probes[prefix + "left"])
            XCTAssertFalse(node.label.contains("预估返") || node.label.contains("实返"))
        }
        let future = try summary(scene, id: "63")
        XCTAssertTrue(future.label.contains("状态更新中"))
        XCTAssertFalse(future.label.contains("FUTURE_STATUS") || future.label.contains("¥"))
        let invalid = try summary(scene, id: "62")
        try assertValue("order.card.62.amount.right", label: "返利", value: OrderVisualData.money(0),
                        scene: scene, summary: invalid)
    }

    func testOnlyTheOrderWhoseAmountsAreBothMissingGetsARetry() async throws {
        var missing = try row("PAID", id: "71")
        missing["pay_amount_fen"] = NSNull()
        missing.removeValue(forKey: "est_rebate_fen")
        let other = try row("PAID", id: "72")
        let scene = try await list([missing, other], evidence: "orders-amount-local-error")
        let first = try summary(scene, id: "71")
        let second = try summary(scene, id: "72")
        XCTAssertFalse(first.label.contains("暂时取不到") || first.label.contains("¥"))
        XCTAssertFalse(second.label.contains("加载失败"))
        try assertValue("order.card.72.amount.right", label: "预估返", value: OrderVisualData.money(123),
                        scene: scene, summary: second)
        XCTAssertNil(host?.probes["order.card.71.amount.right"])
        XCTAssertFalse(scene.nodes.contains { $0.inside("order.card.72") && $0.label == "重试" })
        try failure(scene, container: "order.card.71", card: "order.card.71")
    }

    func testMaskDoesNotHideWholeBlockFailureForShare() async throws {
        var order = try row("WAITING", id: "81", share: true)
        order.removeValue(forKey: "pay_amount_fen")
        order["est_rebate_fen"] = NSNull()
        let scene = try await list([order], share: true, hidden: true)
        let node = try summary(scene, id: "81", share: true)
        XCTAssertFalse(node.label.contains("金额已隐藏"))
        XCTAssertNil(host?.probes["order.card.81.amount.right"])
        try failure(scene, container: "order.card.81", card: "order.card.81")
    }
}

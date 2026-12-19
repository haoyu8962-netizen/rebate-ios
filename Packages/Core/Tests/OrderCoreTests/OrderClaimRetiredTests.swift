import Foundation
import Generated
@testable import OrderCore
import XCTest

/// 负责人 2026-12-18：不做「找回订单」。详情 reason_action 里的 CLAIM 和其他不认识的动作一样忽略：不出【去找回】，
/// 也不出任何去 FindOrder 的按钮；其余动作与状态固有按钮的顺序、主按钮、2 个上限照旧（BR-TEXT-05）。
final class OrderClaimRetiredTests: XCTestCase {
    private func buttons(status: String, actions: [String]) -> [OrderActionButton] {
        OrderDetailActions.view(OrderJSON.lenientDetail([
            "order_id": "o1",
            "display_status": status,
            "reason": NSNull(),
            "reason_action": actions,
            "appeal_pending": false,
            "order_no": "3712345678901234567",
        ])).buttons
    }

    func testClaimIsNoLongerAKnownReasonAction() {
        XCTAssertNil(OrderDetailActions.reasonActions["CLAIM"], "CLAIM 不再映射到任何按钮")
        XCTAssertFalse(OrderDetailActions.reasonActions.values.contains { $0.1 == "FindOrder" }, "没有任何动作去 FindOrder")
    }

    /// 每个已知状态加上未知状态：只下发 CLAIM 时，按钮与 reason_action 为空时完全一样，没有 claim / FindOrder。
    func testClaimAloneAddsNoButtonForEveryStatus() {
        for status in DisplayStatus.allCases.map(\.rawValue) + ["FUTURE_STATUS"] {
            let withClaim = buttons(status: status, actions: ["CLAIM"])
            XCTAssertFalse(withClaim.contains { $0.actionRaw == "claim" || $0.route == "FindOrder" }, status)
            XCTAssertEqual(withClaim, buttons(status: status, actions: []), "\(status)：CLAIM 被忽略")
        }
    }

    func testPaidWithClaimHasNoButtons() {
        XCTAssertEqual(buttons(status: "PAID", actions: ["CLAIM"]), [])
    }

    /// CLAIM 排在前面时被跳过，后面认识的动作补位成主按钮；2 个上限按忽略 CLAIM 之后计。
    func testClaimIsSkippedAndNextKnownActionBecomesPrimary() {
        XCTAssertEqual(buttons(status: "PAID", actions: ["CLAIM", "REAUTH"]), [
            OrderActionButton(actionRaw: "reauth", route: "AuthManage", primary: true),
        ])
        XCTAssertEqual(buttons(status: "PAID", actions: ["CLAIM", "APPEAL", "REAUTH"]), [
            OrderActionButton(actionRaw: "appeal", route: "Appeal", primary: true),
            OrderActionButton(actionRaw: "reauth", route: "AuthManage", primary: false),
        ])
        XCTAssertEqual(buttons(status: "CREDITED", actions: ["CLAIM"]), [
            OrderActionButton(actionRaw: "withdraw", route: "Withdraw", primary: true),
        ])
        XCTAssertEqual(buttons(status: "CLAWED_BACK", actions: ["CLAIM", "CONTACT_CS"]), [
            OrderActionButton(actionRaw: "contact_cs", route: "Help", primary: true),
            OrderActionButton(actionRaw: "ledger", route: "Ledger", primary: false),
        ])
    }

    /// 三端共用的 JSON 出口同样没有 claim。
    func testJSONOutputHasNoClaimButton() throws {
        let result = OrderDetailActions.of([
            "display_status": "PAID", "reason": NSNull(), "reason_action": ["CLAIM"], "appeal_pending": false,
        ])
        let list = try XCTUnwrap(result["buttons"] as? [[String: Any]])
        XCTAssertTrue(list.isEmpty, "PAID + CLAIM：没有按钮")
    }
}

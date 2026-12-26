@testable import AgentCore
import CouliNetwork
import Foundation
import XCTest

@MainActor
final class AgentInfoCardTests: XCTestCase {
    private let enabled = AgentAvailability(config: """
    {"agent":{"enabled":true},"features":{"flags":{"agent.entry.visible":true}},
     "legal":{"ai_third_party":{"version":5}}}
    """)
    private let denied = ApiResult.failure(
        code: 10004, msg: "", data: Data(#"{"consent_type":"ai_third_party"}"#.utf8),
        traceId: nil, effect: ErrorEffect(code: 10004, kind: .consent), idempotencyKey: nil
    )

    private func ok(_ data: String = "{}") -> ApiResult {
        .success(data: Data(data.utf8), traceId: nil, idempotencyKey: nil)
    }

    private func card(_ type: String, _ data: [String: Any]) -> AgentInfoCard? {
        ChatCard(["card_id": "c", "type": type, "schema_version": 1, "fallback_text": "兜底", "data": data])?.info
    }

    private let order: [String: Any] = [
        "order_id": "o1", "platform": "jd", "title": "洗衣液", "is_other_product": false, "display_status": "WAITING",
        "reason": NSNull(), "est_rebate_fen": 450, "expected_credit_period": "2026-10",
    ]

    private func fixture(_ name: String) throws -> AgentInfoCard? {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "ndjson", subdirectory: "Fixtures"))
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            let frame = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            if frame?["event"] as? String == "card", let data = frame?["data"] as? [String: Any] {
                return try XCTUnwrap(ChatCard(data)).info
            }
        }
        XCTFail("样例里没有卡片：" + name)
        return nil
    }

    func testPinnedContractCards() throws {
        XCTAssertEqual(try fixture("normal-page-guide"),
                       .guide(route: "WithdrawRecords", textKey: "agent.guide.WithdrawRecords"))
        guard case let .earnings(live?)? = try fixture("normal-earnings") else { return XCTFail("没有解析出收益卡") }
        XCTAssertEqual([live.withdrawableFen, live.estimatedFen, live.withdrawal?.amountFen], [1000, 5678, 2000])
        XCTAssertEqual(try fixture("normal-earnings-history"), .earnings(nil), "历史收益卡不带金额")
        XCTAssertNil(try fixture("unknown-card"))
        XCTAssertNil(try fixture("unknown-card-page-guide"), "没标 agent_guide 的页面不给按钮")
    }

    func testOrderCardNeedsEveryContractField() {
        guard case let .order(parsed)? = card("order_status", order) else { return XCTFail("没有解析出订单卡") }
        XCTAssertEqual(parsed.orderID, "o1")
        XCTAssertEqual(parsed.rebateFen, 450)
        for key in order.keys {
            var broken = order
            broken[key] = nil
            XCTAssertNil(card("order_status", broken), key)
        }
        var fraction = order
        fraction["est_rebate_fen"] = 4.5
        XCTAssertNil(card("order_status", fraction), "金额必须是整数分")
    }

    func testGuideOpensOnlyMarkedRoutesWithoutExtraFields() {
        for route in ["Wallet", "WithdrawRecords", "AuthManage", "OrderList", "InviteShare", "Messages"] {
            XCTAssertNotNil(card("page_guide", ["route": route, "text_key": "agent.guide." + route]), route)
        }
        for route in ["Withdraw", "RealName", "PayoutAccount", "DeleteAccount", "Settings", "https://a.cn"] {
            XCTAssertNil(card("page_guide", ["route": route, "text_key": "agent.guide." + route]), route)
        }
        XCTAssertNil(card("page_guide", ["route": "Wallet", "text_key": "agent.guide.Messages"]))
        XCTAssertNil(card("page_guide", ["route": "Wallet", "text_key": "agent.guide.Wallet", "url": "x"]))
    }

    func testAuthorizationServiceAndUnsupportedCards() {
        func auth(_ reason: String) -> AgentInfoCard? {
            card("auth_required", ["platform": NSNull(), "reason": reason, "resume_link_id": NSNull()])
        }
        XCTAssertEqual(auth("login"), .login)
        XCTAssertEqual(auth("bind_phone"), .bindPhone)
        XCTAssertNil(auth("union_auth"))
        XCTAssertEqual(card("handoff", ["entry": "kf", "summary": "s"]), .service)
        XCTAssertNil(card("claim_draft", ["platform": "jd", "order_no": "1"]), "不做订单找回，只显示降级文案")
    }

    func testEarningsRejectsPartialAmountsAndForeignButtons() {
        let actions = [["route": "Wallet", "text_key": "agent.earnings.open_wallet"],
                       ["route": "WithdrawRecords", "text_key": "agent.earnings.open_records"]]
        let live: [String: Any] = [
            "as_of": "2026-10-12T10:03:00+08:00", "withdrawable_fen": 234, "estimated_total_fen": 5678,
            "next_credit_period": NSNull(), "credit_overdue": false, "latest_withdrawal": NSNull(),
            "actions": actions,
        ]
        guard case let .earnings(value?)? = card("earnings_summary", live) else { return XCTFail("没有解析出收益卡") }
        XCTAssertNil(value.withdrawal)
        XCTAssertEqual(card("earnings_summary", ["as_of": "2026-10-12T10:03:00+08:00", "actions": actions]),
                       .earnings(nil))
        for key in ["withdrawable_fen", "estimated_total_fen", "latest_withdrawal", "actions", "as_of"] {
            var broken = live
            broken[key] = nil
            XCTAssertNil(card("earnings_summary", broken), key)
        }
        var foreign = live
        foreign["actions"] = [["route": "Withdraw"], ["route": "Wallet"]]
        XCTAssertNil(card("earnings_summary", foreign))
    }

    func testDecliningOnEntryLeavesOnlyAnExplicitWayBack() async {
        let remote = FakeAgent()
        remote.answers = [denied, ok(), ok(), ok(#"{"session":null}"#)]
        let chat = AgentChatController(remote: remote, availability: enabled)
        await chat.open()
        XCTAssertTrue(chat.needsConsent)
        await chat.answerConsent(false)
        await chat.declining?.value
        await chat.open()
        XCTAssertFalse(chat.needsConsent, "拒绝后再进页面不反复弹")
        XCTAssertEqual(remote.operations, ["getCurrentAgentSession", "recordConsent"], "拒绝只登记一条，不再请求 AI 接口")
        chat.askConsentAgain()
        XCTAssertTrue(chat.needsConsent)
        await chat.answerConsent(true)
        XCTAssertFalse(chat.consentDeclined)
        XCTAssertEqual(remote.operations.suffix(3), ["recordConsent", "recordConsent", "getCurrentAgentSession"])
        XCTAssertEqual(remote.operations.count, 4)
        XCTAssertTrue(remote.exchanges.isEmpty)
    }

    func testFailedOrIneffectiveConsentShowsAWayBackWithoutLooping() async {
        for answers in [[denied, denied], [denied, ok(), denied]] {
            let remote = FakeAgent()
            remote.answers = answers
            let chat = AgentChatController(remote: remote, availability: enabled)
            await chat.open()
            await chat.answerConsent(true)
            XCTAssertFalse(chat.needsConsent, "不连着弹第二次")
            XCTAssertTrue(chat.consentDeclined)
            XCTAssertEqual(chat.problem, "agent.action_failed")
            chat.askConsentAgain()
            XCTAssertTrue(chat.needsConsent)
            XCTAssertNil(chat.problem)
        }
    }
}

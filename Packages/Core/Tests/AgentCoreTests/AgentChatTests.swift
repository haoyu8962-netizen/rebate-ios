@testable import AgentCore
import CouliNetwork
import Foundation
import XCTest

@MainActor
final class AgentChatTests: XCTestCase {
    private let enabled = AgentAvailability(config:
        """
        {"agent":{"enabled":true,"whitelist_only":false},
         "features":{"flags":{"agent.entry.visible":true}},
         "legal":{"ai_third_party":{"version":5}}}
        """)
    private let consent = ApiResult.failure(
        code: 10004, msg: "", data: Data(#"{"consent_type":"ai_third_party"}"#.utf8),
        traceId: nil, effect: ErrorEffect(code: 10004, kind: .consent), idempotencyKey: nil
    )
    private func ok(_ data: String = "{}") -> ApiResult {
        .success(data: Data(data.utf8), traceId: nil, idempotencyKey: nil)
    }

    private func frame(_ id: Int, _ name: String, _ data: String) -> AgentDelivery {
        .frame(AgentFrame(id: id, event: name, data: Data(data.utf8)))
    }

    private var meta: AgentDelivery {
        frame(
            1,
            "meta",
            #"""
            {"session_id":"s","run_id":"r","message_id":"m",
            "prompt_version":"1","model_label":"a","ai_label":"AI"}
            """#
        )
    }

    private var answer: [AgentDelivery] {
        [
            meta, frame(2, "text.delta", #"{"seq":2,"delta":"一"}"#),
            frame(3, "card", """
            {"seq":3,"type":"product_list","card_id":"c1","schema_version":1,"fallback_text":"fallback",
             "data":{"result_set_id":"sample-set","layout":"grid","items":[
               {"card_id":"c2","product_key":"jd:1","platform":"jd","title":"A",
               "item_ref":null,"image":null,"shop_name":null,"shop_type":null,
               "est_net_price_fen":null,"benefit_tags":[],"spec_text":null,"is_presale":false,"tlj":null,
               "link_id":"019a0000-0000-7000-8000-000000000302","quoted_at":"2026-10-06T10:00:00+08:00",
               "stale":false,"age_sec":3,"source":"jd_union","disclaimer_keys":["price_basis"],"ad_label":null,
               "availability":"ok","match_tag":"matched",
               "rebate_basis":"normal","rebate_min_fen":120,"rebate_max_fen":120,
               "final_price_fen":1300,"price_fen":1300,"coupon_fen":0,"cta":{"text_key":"btn.buy"}},
               {"card_id":"c3","product_key":"jd:2","platform":"jd","title":"B",
               "item_ref":null,"image":null,"shop_name":null,"shop_type":null,
               "est_net_price_fen":null,"benefit_tags":[],"spec_text":null,"is_presale":false,"tlj":null,
               "link_id":"019a0000-0000-7000-8000-000000000303","quoted_at":"2026-10-06T10:00:00+08:00",
               "stale":false,"age_sec":3,"source":"jd_union","disclaimer_keys":["price_basis"],"ad_label":null,
               "availability":"ok","match_tag":"matched",
               "rebate_basis":"normal","rebate_min_fen":120,"rebate_max_fen":120,
               "final_price_fen":1600,"price_fen":1600,"coupon_fen":0,"cta":{"text_key":"btn.buy"}}]}}
            """),
            frame(4, "text.delta", #"{"seq":4,"delta":"二"}"#),
            frame(5, "suggestions", #"{"items":[{"text":"next","send_text":"more"}]}"#),
            frame(6, "done", #"{"finish_reason":"stop","quota_left":1}"#),
            frame(7, "text.delta", #"{"seq":7,"delta":"late"}"#),
        ]
    }

    private func json(_ text: String?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data((text ?? "").utf8)) as? [String: Any])
    }

    func testOpeningIsReadOnlyAndManualSendRendersTheActualStream() async throws {
        let remote = FakeAgent()
        remote.answers = [ok(#"{"session":null}"#), ok(#"{"session_id":"s"}"#)]
        remote.turns = [answer]
        let chat = AgentChatController(remote: remote, availability: enabled, context: .product("jd:1"))
        await chat.open()
        XCTAssertEqual(remote.operations, ["getCurrentAgentSession"])
        XCTAssertTrue(remote.exchanges.isEmpty)
        await chat.submit(" ")
        await chat.submit(String(repeating: "字", count: 501))
        XCTAssertTrue(remote.exchanges.isEmpty)
        await chat.submit("查返利")
        XCTAssertEqual(remote.operations, ["getCurrentAgentSession", "createAgentSession"])
        XCTAssertEqual(remote.exchanges.count, 1)
        XCTAssertEqual(remote.exchanges.first?.0, "s")
        let body = try json(remote.exchanges.first?.1)
        XCTAssertEqual(body["text"] as? String, "查返利")
        XCTAssertEqual(body["context"] as? [String: String], ["product_key": "jd:1"])
        XCTAssertNotNil(UUID(uuidString: body["client_msg_id"] as? String ?? ""))
        XCTAssertEqual(chat.messages.map(\.text), ["查返利", "一二"])
        XCTAssertEqual(chat.messages.last?.cards.first?.products.map(\.id), ["c2", "c3"])
        XCTAssertEqual(chat.messages.last?.aiLabel, "AI")
        XCTAssertEqual(chat.suggestions.first?.message, "more")
        XCTAssertFalse(chat.busy)
        XCTAssertNil(chat.context)
    }

    func testConsentIsExplicitBoundToVersionAndReplaysAtMostOnce() async throws {
        let remote = FakeAgent()
        remote.answers = [consent, ok(), ok(), ok(#"{"session":null}"#), ok(#"{"session_id":"s"}"#)]
        remote.turns = [[.end(consent)]]
        let chat = AgentChatController(remote: remote, availability: enabled)
        await chat.open()
        XCTAssertTrue(chat.needsConsent, "首次进入就要单独同意（BR-ID-14）")
        await chat.submit("耳机")
        XCTAssertTrue(remote.exchanges.isEmpty, "弹窗没答之前不发送")
        await chat.answerConsent(false)
        XCTAssertTrue(chat.messages.isEmpty && !chat.needsConsent && chat.consentDeclined)
        await chat.declining?.value
        XCTAssertEqual(remote.operations, ["getCurrentAgentSession", "recordConsent"])
        await chat.submit("耳机")
        await chat.answerConsent(true)
        XCTAssertEqual(
            remote.operations,
            ["getCurrentAgentSession", "recordConsent", "recordConsent", "getCurrentAgentSession", "createAgentSession"]
        )
        let payload = try json(remote.calls.last { $0.operationId == "recordConsent" }?.body)
        XCTAssertEqual(payload["channel"] as? String, "agent_sheet")
        XCTAssertEqual(payload["version"] as? Int, 5)
        XCTAssertEqual(payload["type"] as? String, "ai_third_party")
        XCTAssertEqual(payload["accepted"] as? Bool, true)
        XCTAssertFalse(chat.needsConsent)
        XCTAssertEqual(remote.exchanges.count, 1)
    }

    func testConsentOnActualSendPreservesIdentityAndContext() async {
        let remote = FakeAgent()
        remote.answers = [ok(#"{"session_id":"s"}"#), ok()]
        remote.turns = [[.end(consent)], answer]
        let chat = AgentChatController(remote: remote, availability: enabled, context: .order("o"))
        await chat.submit("查订单")
        XCTAssertTrue(chat.needsConsent)
        await chat.answerConsent(true)
        XCTAssertEqual(remote.exchanges.count, 2)
        XCTAssertEqual(remote.exchanges.first?.1, remote.exchanges.last?.1)
        XCTAssertEqual(chat.messages.map(\.text), ["查订单", "一二"])
    }

    func testStopCancelsOnceAndKeepsProductsWithoutLateChanges() async {
        let remote = FakeAgent()
        remote.answers = [ok(#"{"session_id":"s"}"#), ok()]
        remote.open = true
        remote.turns = [Array(answer.prefix(3))]
        let chat = AgentChatController(remote: remote, availability: enabled)
        let task = Task { await chat.submit("a") }
        for _ in 0..<200 where chat.messages.last?.cards.isEmpty != false {
            await Task.yield()
        }
        XCTAssertTrue(chat.busy)
        await chat.submit("duplicate")
        await chat.stop()
        await chat.stop()
        remote.pending?.yield(answer[3])
        remote.pending?.finish()
        await task.value
        XCTAssertEqual(remote.operations, ["createAgentSession", "cancelAgentRun"])
        XCTAssertEqual(remote.calls.last?.pathParams, ["run_id": "r"])
        XCTAssertEqual(chat.messages.last?.cards.first?.products.count, 2)
        XCTAssertEqual(chat.messages.last?.text, "一")
        XCTAssertTrue(chat.messages.last?.stopped == true)
        XCTAssertFalse(chat.busy)
    }

    func testHistoryIsReadOnlyOnExpirationAndUnknownCardsUseFallback() async {
        let remote = FakeAgent()
        remote.answers = [ok(#"{"session":{"session_id":"s"}}"#), ok("""
        {"items":[{"message_id":"past","role":"assistant","text":"hi","finish_reason":"stop",
        "cards":[{"card_id":"old","type":"unknown","schema_version":3,"fallback_text":"old-card","data":{}}]}],
        "next_cursor":null,"expired":true}
        """)]
        let chat = AgentChatController(remote: remote, availability: enabled)
        await chat.open()
        await chat.submit("a")
        XCTAssertTrue(remote.exchanges.isEmpty)
        XCTAssertEqual(remote.operations, ["getCurrentAgentSession", "listAgentSessionMessages"])
        XCTAssertEqual(chat.messages.first?.cards.first?.fallback, "old-card")
        XCTAssertTrue(chat.expired)
        chat.newConversation()
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertFalse(chat.expired)
    }

    func testWrongSessionAndBrokenSequenceNeverLeakAndNeverResend() async {
        for invalid in [
            [
                frame(1, "meta",
                      #"""
                      {"session_id":"other","run_id":"r","message_id":"m",
                      "prompt_version":"1","model_label":"a","ai_label":"AI"}
                      """#),
                answer[1],
            ],
            [meta, frame(2, "text.delta", #"{"seq":3,"delta":"other"}"#)],
            [meta, frame(3, "text.delta", #"{"seq":3,"delta":"other"}"#)],
        ] {
            let remote = FakeAgent()
            remote.answers = [ok(#"{"session_id":"s"}"#), ok(#"{"items":[],"expired":false}"#)]
            remote.turns = [invalid]
            let chat = AgentChatController(remote: remote, availability: enabled)
            await chat.submit("a")
            XCTAssertEqual(remote.exchanges.count, 1)
            XCTAssertFalse(chat.messages.contains { $0.text.contains("other") || $0.text.contains("一") })
            XCTAssertEqual(remote.operations.last, "listAgentSessionMessages")
        }
    }

    func testPublicAccessStillNeedsAnExplicitEntrySwitch() {
        let absent = AgentAvailability(config: #"{"agent":{"enabled":true,"whitelist_only":false}}"#)
        XCTAssertFalse(absent.available)
    }

    func testClosedOrInvalidatedChatNeverSends() async {
        for config in ["{}", #"{"agent":{"enabled":false}}"#,
                       #"{"agent":{"enabled":true,"whitelist_only":true}}"#,
                       #"{"agent":{"enabled":true},"features":{"flags":{"agent.entry.visible":false}}}"#] {
            let remote = FakeAgent()
            let chat = AgentChatController(remote: remote, availability: AgentAvailability(config: config))
            await chat.open()
            await chat.submit("a")
            XCTAssertTrue(remote.calls.isEmpty)
            XCTAssertTrue(remote.exchanges.isEmpty)
        }
        let remote = FakeAgent()
        let chat = AgentChatController(remote: remote, availability: enabled)
        chat.invalidate()
        await chat.submit("a")
        XCTAssertTrue(remote.calls.isEmpty)
    }
}

extension AgentChatTests {
    func testOnlyTheCorrectInstanceOfAProductMayBeUpdatedAcrossTurns() async throws {
        let remote = FakeAgent()
        remote.answers = [ok(#"{"session_id":"s"}"#)]
        var second = answer
        second[0] = frame(
            1,
            "meta",
            #"""
            {"session_id":"s","run_id":"r2","message_id":"m2",
            "prompt_version":"1","model_label":"a","ai_label":"AI"}
            """#
        )
        remote.turns = [answer, second]
        let chat = AgentChatController(remote: remote, availability: enabled)
        await chat.submit("a")
        let product = try XCTUnwrap(chat.messages.last?.cards.first?.products.first)
        await chat.submit("b")
        guard chat.messages.count == 4 else { return XCTFail("missing second answer") }
        chat.replaceProduct(product.instance) { item in
            item.merging(["title": "updated"]) { _, new in new }
        }
        XCTAssertEqual(chat.messages[1].cards.first?.products.first?.fields["title"] as? String, "updated")
        XCTAssertEqual(chat.messages[3].cards.first?.products.first?.fields["title"] as? String, "A")
        chat.replaceProduct(product.instance) { _ in ["product_key": "other"] }
        XCTAssertEqual(chat.messages[1].cards.first?.products.first?.fields["title"] as? String, "updated")
        chat.newConversation()
        chat.replaceProduct(product.instance) { _ in XCTFail("stale product"); return [:] }
    }

    func testNoFeedbackWithoutAnAssistantMessageAndReportUsesItsID() async {
        let remote = FakeAgent()
        remote.answers = [ok(#"{"session_id":"s"}"#), ok(), ok()]
        remote.turns = [answer]
        let chat = AgentChatController(remote: remote, availability: enabled)
        await chat.feedback(message: "made-up", positive: false)
        await chat.submit("a")
        await chat.feedback(message: "m", positive: true)
        await chat.report(message: "m", reason: " ")
        await chat.report(message: "m", reason: "test")
        await chat.report(message: "m", reason: "test")
        XCTAssertEqual(remote.operations, ["createAgentSession", "setAgentMessageFeedback", "reportAgentMessage"])
        XCTAssertEqual(remote.calls.suffix(2).map(\.pathParams), [["message_id": "m"], ["message_id": "m"]])
        XCTAssertEqual(chat.feedbackStatus["m"], true)
        XCTAssertTrue(chat.reported.contains("m"))
    }

    func testOlderPageIsPrependedAndCursorIsEncoded() async {
        let remote = FakeAgent()
        remote.answers = [
            ok(#"{"session":{"session_id":"s"}}"#),
            ok(
                #"""
                {"items":[{"message_id":"2","role":"assistant",
                "text":"new","cards":[]}],"expired":false,"next_cursor":"a+b=&"}
                """#
            ),
            ok(
                #"""
                {"items":[{"message_id":"1","role":"user",
                "text":"old","cards":[]}],"expired":false,"next_cursor":null}
                """#
            ),
        ]
        let chat = AgentChatController(remote: remote, availability: enabled)
        await chat.open()
        await chat.refresh(older: true)
        XCTAssertEqual(chat.messages.map(\.id), ["1", "2"])
        XCTAssertEqual(remote.calls.last?.query, "cursor=a%2Bb%3D%26")
        XCTAssertNil(chat.earlier)
    }
}

extension AgentChatTests {
    private var previous: ApiResult {
        ok(#"{"session":{"session_id":"s"}}"#)
    }

    private var history: ApiResult {
        ok(#"{"items":[{"message_id":"a","role":"user","text":"之前的问题","cards":[]}],"expired":false}"#)
    }

    func testReturnToTabDuringFirstPageLoadAlwaysRestoresHistory() async {
        let remote = FakeAgent()
        remote.holdHistory = true
        remote.answers = [previous, history, previous, history]
        let chat = AgentChatController(remote: remote, availability: enabled)
        let first = Task { await chat.open() }
        for _ in 0..<500 where remote.waitingForHistory == nil {
            await Task.yield()
        }
        XCTAssertNotNil(remote.waitingForHistory)
        first.cancel()
        let second = Task { await chat.open() }
        remote.holdHistory = false
        remote.waitingForHistory?.resume()
        await first.value
        await second.value
        await chat.open()
        XCTAssertEqual(chat.messages.map(\.text), ["之前的问题"])
        XCTAssertFalse(chat.busy)
        XCTAssertTrue(remote.exchanges.isEmpty)
    }

    func testStopBeforeMetaNeverDisconnectsAnUnidentifiedRun() async {
        let remote = FakeAgent()
        remote.answers = [ok(#"{"session_id":"s"}"#), ok()]
        remote.open = true
        let chat = AgentChatController(remote: remote, availability: enabled)
        let sending = Task { await chat.submit("耳机") }
        for _ in 0..<500 where remote.pending == nil {
            await Task.yield()
        }
        XCTAssertNotNil(remote.pending)
        XCTAssertFalse(chat.canStop)
        await chat.stop()
        XCTAssertTrue(chat.sending)
        XCTAssertEqual(remote.operations, ["createAgentSession"])
        remote.pending?.yield(meta)
        for _ in 0..<500 where chat.messages.isEmpty {
            await Task.yield()
        }
        XCTAssertTrue(chat.canStop)
        await chat.stop()
        await chat.stop()
        remote.pending?.finish()
        await sending.value
        XCTAssertEqual(remote.operations, ["createAgentSession", "cancelAgentRun"])
        XCTAssertEqual(remote.calls.last?.pathParams["run_id"], "r")
        XCTAssertEqual(chat.messages.first?.text, "耳机")
        XCTAssertEqual(chat.messages.last?.stopped, true)
        XCTAssertFalse(chat.busy)
    }

    func testConsentRenewalRestoresCurrentConversationBeforeSendingOnce() async {
        let remote = FakeAgent()
        remote.answers = [consent, ok(), previous, history]
        remote.turns = [answer]
        let chat = AgentChatController(remote: remote, availability: enabled)
        await chat.open()
        await chat.answerConsent(true)
        XCTAssertEqual(remote.operations, [
            "getCurrentAgentSession", "recordConsent", "getCurrentAgentSession", "listAgentSessionMessages",
        ])
        XCTAssertTrue(remote.exchanges.isEmpty, "进页同意只恢复对话，不替用户发送")
        await chat.submit("耳机")
        XCTAssertEqual(remote.exchanges.map(\.0), ["s"])
        XCTAssertEqual(chat.messages.map(\.text), ["之前的问题", "耳机", "一二"])
    }
}

extension AgentChatTests {
    func testEntryContextSurvivesAnErrorFrameAndExpiresAfterASuccess() async throws {
        let remote = FakeAgent()
        remote.answers = [ok(#"{"session_id":"s"}"#)]
        let failure = frame(2, "error", #"""
        {"code":50302,"msg":"失败","retryable":true,"fallback":"search_page"}
        """#)
        remote.turns = [[meta, failure], answer]
        let chat = AgentChatController(remote: remote, availability: enabled, context: .product("jd:8"))
        await chat.submit("这个商品呢")
        XCTAssertEqual(chat.context, .product("jd:8"))
        XCTAssertEqual(remote.exchanges.count, 1)
        await chat.submit("再看看这款")
        XCTAssertEqual(remote.exchanges.count, 2)
        let retry = try json(remote.exchanges.last?.1)
        XCTAssertEqual(retry["context"] as? [String: String], ["product_key": "jd:8"])
        XCTAssertNil(chat.context)
    }
}

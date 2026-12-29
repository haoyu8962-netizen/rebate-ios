@testable import AgentCore
import CouliNetwork
import Foundation
import ProductSearch
import XCTest

/// BR-PRICE-08、14：历史重新加载后，在途购买的停止结果仍只属于用户点下的那张卡。
@MainActor
final class AgentPurchaseRefreshTests: XCTestCase {
    typealias Object = [String: Any]
    private let remote = FakeAgent()
    private let session = ProductSession()

    private func controller() -> AgentChatController {
        let enabled = AgentAvailability(config: """
        {"agent":{"enabled":true,"whitelist_only":false},
         "features":{"flags":{"agent.entry.visible":true}},
         "legal":{"ai_third_party":{"version":5}}}
        """)
        let result = AgentChatController(remote: remote, availability: enabled)
        result.productSession = session
        result.session = "s"
        return result
    }

    private func item(_ key: String = "jd:1") -> Object {
        [
            "platform": "jd", "card_id": "card." + key, "product_key": key, "title": "耳机",
            "image": NSNull(), "item_ref": NSNull(), "shop_name": NSNull(), "shop_type": NSNull(),
            "est_net_price_fen": NSNull(), "benefit_tags": [], "spec_text": NSNull(), "is_presale": false,
            "tlj": NSNull(), "link_id": "link", "quoted_at": "2026-12-24T00:00:00Z",
            "stale": false, "age_sec": 3, "source": "jd_union", "disclaimer_keys": [], "ad_label": NSNull(),
            "availability": "ok", "match_tag": "matched", "rebate_basis": "normal", "rebate_min_fen": 120,
            "rebate_max_fen": 120, "final_price_fen": 1300, "price_fen": 1300, "coupon_fen": 0,
            "cta": ["text_key": "btn.buy"],
        ]
    }

    private func card(_ items: [Object], id: String = "container", quote: Bool = false) -> Object {
        let list: Object = ["result_set_id": "set", "layout": "list", "items": items]
        let single: Object = ["product": items[0], "tlj_kind": "unknown", "material": NSNull()]
        return ["card_id": id, "type": quote ? "rebate_quote" : "product_list", "schema_version": 1,
                "fallback_text": "fallback", "data": quote ? single : list]
    }

    private func frame(_ seq: Int, _ event: String, _ value: Object) throws -> AgentDelivery {
        let data = try JSONSerialization.data(withJSONObject: value)
        return .frame(AgentFrame(id: seq, event: event, data: data))
    }

    private func turn(
        _ id: String, _ cards: [Object], talk: String = "s", done: Bool = true
    ) throws -> [AgentDelivery] {
        let meta: Object = ["session_id": talk, "run_id": "r" + id, "message_id": id, "prompt_version": "1",
                            "model_label": "a", "ai_label": "AI"]
        var result = try [frame(1, "meta", meta)]
        for source in cards {
            let seq = result.count + 1
            var value = source
            value["seq"] = seq
            let next = try frame(seq, "card", value)
            result.append(next)
        }
        if done {
            let last = try frame(result.count + 1, "done", ["finish_reason": "stop", "quota_left": 5])
            result.append(last)
        }
        return result
    }

    private func asked(_ id: String, _ text: String) -> Object {
        ["message_id": id, "role": "user", "text": text]
    }

    private func reply(_ id: String, _ cards: [Object]) -> Object {
        ["message_id": id, "role": "assistant", "text": "", "cards": cards, "finish_reason": "stop"]
    }

    private func success(_ value: Object) throws -> ApiResult {
        let data = try JSONSerialization.data(withJSONObject: value)
        return .success(data: data, traceId: nil, idempotencyKey: nil)
    }

    private func history(_ items: [Object]) throws -> ApiResult {
        try success(["items": items, "expired": false, "next_cursor": NSNull()])
    }

    private func reload(_ chat: AgentChatController, _ items: [Object]) async throws {
        remote.answers = try [history(items)]
        await chat.refresh()
        XCTAssertEqual(remote.operations.last, "listAgentSessionMessages")
        XCTAssertTrue(remote.answers.isEmpty)
        XCTAssertNil(chat.problem)
        XCTAssertEqual(chat.messages.map(\.id), items.compactMap { $0["message_id"] as? String })
    }

    private func stop(_ item: Object, _ reason: ProductStop.Reason = .offShelf) throws -> ProductStop {
        try XCTUnwrap(ProductStop(item: item, reason: reason, duringPurchase: true))
    }

    private func products(_ chat: AgentChatController) -> [ChatProduct] {
        chat.messages.flatMap(\.cards).flatMap(\.products)
    }

    private func notices(_ chat: AgentChatController) -> [AgentProductNotice] {
        chat.messages.flatMap(\.purchaseNotices)
    }
}

extension AgentPurchaseRefreshTests {
    func testLateStopAfterReloadShowsNoticeWithRefreshAndSearch() async throws {
        for reason in [ProductStop.Reason.offShelf, .jdUnsupported, .noRebate] {
            session.clear()
            let chat = controller()
            let offer = card([item(), item("jd:2")])
            remote.turns = try [turn("1", [offer]), turn("2", [card([item("jd:3")])])]
            await chat.submit("找耳机")
            let old = try XCTUnwrap(products(chat).first)
            for _ in 1...2 {
                try await reload(chat, [asked("u1", "找耳机"), reply("1", [offer])])
            }
            let before = products(chat).map(\.payload)
            let sent = remote.exchanges.count
            let status = try session.record(stop(item(), reason))
            chat.appendPurchaseNotice(status, instance: old.instance)
            let notice = try XCTUnwrap(notices(chat).first, "重载相同卡片后，迟到的停止购买结果必须有提示")
            XCTAssertEqual(notices(chat).count, 1)
            XCTAssertEqual(notice.messageKey, reason.messageKey)
            XCTAssertEqual(notice.searchKey, "btn.search_similar")
            XCTAssertEqual(notice.title, "耳机")
            XCTAssertEqual(notice.platform, "jd")
            XCTAssertTrue(chat.noticeActive(notice))
            XCTAssertTrue(chat.canRefresh(notice))
            XCTAssertEqual(chat.messages.map(\.id), ["u1", "1"])
            XCTAssertEqual(products(chat).map(\.id), ["card.jd:1", "card.jd:2"])
            XCTAssertEqual(products(chat).map(\.payload), before)
            XCTAssertEqual(remote.exchanges.count, sent)
            await chat.refreshBatch(notice, message: "换一批")
            XCTAssertEqual(remote.exchanges.count, sent + 1)
            XCTAssertEqual(chat.messages.last?.cards.first?.products.map(\.id), ["card.jd:3"])
        }
    }

    func testLateStopAfterInterruptedReplyIsAppendedAtConversationEnd() async throws {
        let chat = controller()
        let offer = card([item()])
        remote.turns = try [turn("1", [offer]), turn("2", [], done: false)]
        await chat.submit("找耳机")
        let old = try XCTUnwrap(products(chat).first)
        remote.answers = try [history([
            asked("u1", "找耳机"), reply("1", [offer]), asked("u2", "还有吗"), reply("2", []),
        ])]
        await chat.submit("还有吗")
        XCTAssertEqual(remote.operations, ["listAgentSessionMessages"])
        XCTAssertEqual(chat.messages.map(\.id), ["u1", "1", "u2", "2"])
        let before = products(chat).map(\.payload)
        let status = try session.record(stop(item()))
        chat.appendPurchaseNotice(status, instance: old.instance)
        let notice = try XCTUnwrap(chat.messages.last?.purchaseNotices.first, "断流恢复后提示应在对话末尾")
        XCTAssertEqual(notices(chat).count, 1)
        XCTAssertEqual(notice.messageKey, "error.30141")
        XCTAssertTrue(chat.canRefresh(notice))
        XCTAssertEqual(products(chat).map(\.payload), before)
    }

    func testReloadedQuotesKeepTheirOwnPastedSourceWithoutRefresh() async throws {
        let chat = controller()
        var raw = item()
        raw["title"] = NSNull()
        let offer = card([raw], quote: true)
        remote.turns = try [turn("1", [offer]), turn("2", [offer])]
        await chat.submit("「第一次」")
        let first = try XCTUnwrap(products(chat).last)
        await chat.submit("「第二次」")
        let second = try XCTUnwrap(products(chat).last)
        XCTAssertNotEqual(first.instance, second.instance)
        try await reload(chat, [
            asked("u1", "「第一次」"), reply("1", [offer]), asked("u2", "「第二次」"), reply("2", [offer]),
        ])
        let before = products(chat).map(\.payload)
        let status = try session.record(stop(raw))
        for (old, source) in [(second, "「第二次」"), (first, "「第一次」")] {
            chat.appendPurchaseNotice(status, instance: old.instance)
            let notice = try XCTUnwrap(chat.messages.last?.purchaseNotices.last, "查返利卡重载后也要有提示")
            XCTAssertEqual(notices(chat).count, 1)
            XCTAssertEqual(notice.messageKey, "error.30141")
            XCTAssertEqual(notice.searchKey, "clipboard.search_by_name")
            XCTAssertEqual(chat.pastedSource(for: notice), source)
            XCTAssertFalse(notice.showsRefresh)
            XCTAssertFalse(chat.canRefresh(notice))
            await chat.refreshBatch(notice, message: "换一批")
        }
        XCTAssertEqual(remote.exchanges.count, 2)
        XCTAssertEqual(products(chat).map(\.payload), before)
    }

    func testSameProductInListAndQuoteKeepsTheClickedCardsActions() async throws {
        let chat = controller()
        let cards = [card([item()], id: "list"), card([item()], id: "quote", quote: true)]
        remote.turns = try [turn("1", cards)]
        await chat.submit("看看这个")
        let old = products(chat)
        XCTAssertEqual(old.count, 2)
        let fromList = try XCTUnwrap(old.first)
        let fromQuote = try XCTUnwrap(old.last)
        try await reload(chat, [asked("u1", "看看这个"), reply("1", cards)])
        let status = try session.record(stop(item()))
        chat.appendPurchaseNotice(status, instance: fromQuote.instance)
        XCTAssertEqual(notices(chat).map(\.showsRefresh), [false])
        XCTAssertEqual(notices(chat).map(\.searchKey), ["btn.search_similar"])
        chat.appendPurchaseNotice(status, instance: fromList.instance)
        XCTAssertEqual(notices(chat).map(\.showsRefresh), [false, true])
        XCTAssertEqual(products(chat).count, 2)
    }

    func testExistingNoticeSurvivesReloadAndLateStopsDoNotDuplicate() async throws {
        let chat = controller()
        var speaker = item("jd:2")
        speaker["title"] = "音箱"
        let offer = card([item(), speaker])
        remote.turns = try [turn("1", [offer])]
        await chat.submit("找耳机")
        let old = products(chat)
        let first = try XCTUnwrap(old.first)
        let second = try XCTUnwrap(old.last)
        let firstStop = try session.record(stop(item()))
        chat.appendPurchaseNotice(firstStop, instance: first.instance)
        let kept = try XCTUnwrap(notices(chat).first)
        try await reload(chat, [asked("u1", "找耳机"), reply("1", [offer])])
        XCTAssertEqual(notices(chat).map(\.id), [kept.id])
        XCTAssertTrue(chat.noticeActive(kept))
        chat.appendPurchaseNotice(firstStop, instance: first.instance)
        XCTAssertEqual(notices(chat).map(\.title), ["耳机"])
        let secondStop = try session.record(stop(speaker, .noRebate))
        for _ in 1...2 {
            chat.appendPurchaseNotice(secondStop, instance: second.instance)
            XCTAssertEqual(notices(chat).map(\.title), ["耳机", "音箱"])
            XCTAssertEqual(notices(chat).map(\.messageKey), ["error.30141", "no_rebate.notice"])
        }
    }

    func testMissingOriginalMessageNeverMovesOldStopToNewCard() async throws {
        for streamed in [false, true] {
            let chat = controller()
            let offer = card([item()])
            remote.turns = try [turn("1", [offer]), turn("2", [offer])]
            await chat.submit("找耳机")
            let old = try XCTUnwrap(products(chat).first)
            if streamed {
                try await reload(chat, [asked("u0", "你好"), reply("0", [])])
                await chat.submit("再找一次")
            } else {
                try await reload(chat, [asked("u2", "再找一次"), reply("2", [offer])])
            }
            XCTAssertEqual(chat.messages.last?.id, "2")
            let fresh = try XCTUnwrap(products(chat).first)
            let status = try stop(item())
            chat.appendPurchaseNotice(status, instance: old.instance)
            XCTAssertTrue(notices(chat).isEmpty)
            chat.appendPurchaseNotice(status, instance: fresh.instance)
            XCTAssertEqual(notices(chat).count, 1)
        }
    }

    func testChangedProductOrPlatformRejectsOldStop() async throws {
        var otherProduct = item("jd:2")
        otherProduct["card_id"] = "card.jd:1"
        var otherPlatform = item()
        otherPlatform["platform"] = "taobao"
        for changed in [otherProduct, otherPlatform] {
            let chat = controller()
            remote.turns = try [turn("1", [card([item()])])]
            await chat.submit("找耳机")
            let old = try XCTUnwrap(products(chat).first)
            try await reload(chat, [asked("u1", "找耳机"), reply("1", [card([changed])])])
            XCTAssertEqual(products(chat).map(\.id), ["card.jd:1"])
            let before = products(chat).map(\.payload)
            for status in try [stop(item()), stop(changed)] {
                chat.appendPurchaseNotice(status, instance: old.instance)
                XCTAssertTrue(notices(chat).isEmpty)
            }
            XCTAssertEqual(products(chat).map(\.payload), before)
        }
    }

    func testClearedConversationRejectsOldStopAndOldActions() async throws {
        let chat = controller()
        let offer = card([item()])
        remote.turns = try [turn("1", [offer]), turn("2", [offer], talk: "s2")]
        await chat.submit("找耳机")
        let old = try XCTUnwrap(products(chat).first)
        let status = try stop(item())
        chat.appendPurchaseNotice(status, instance: old.instance)
        let notice = try XCTUnwrap(notices(chat).first)
        try await reload(chat, [asked("u1", "找耳机"), reply("1", [offer])])
        chat.newConversation()
        remote.answers = try [success(["session_id": "s2"])]
        await chat.submit("找耳机")
        let fresh = try XCTUnwrap(products(chat).first)
        chat.appendPurchaseNotice(status, instance: old.instance)
        XCTAssertTrue(notices(chat).isEmpty)
        XCTAssertFalse(chat.noticeActive(notice))
        XCTAssertFalse(chat.canRefresh(notice))
        chat.invalidate()
        chat.appendPurchaseNotice(status, instance: fresh.instance)
        XCTAssertTrue(chat.messages.isEmpty)
    }

    func testWithdrawnConsentRejectsOldStopEvenWhenSameHistoryReturns() async throws {
        let chat = controller()
        let offer = card([item()])
        let saved = [asked("u1", "找耳机"), reply("1", [offer])]
        remote.turns = try [turn("1", [offer])]
        await chat.submit("找耳机")
        let old = try XCTUnwrap(products(chat).first)
        let status = try stop(item())
        try await reload(chat, saved)
        chat.consentWithdrawn()
        chat.appendPurchaseNotice(status, instance: old.instance)
        XCTAssertTrue(chat.messages.isEmpty)
        chat.askConsentAgain()
        XCTAssertTrue(chat.needsConsent)
        remote.answers = try [success([:]), success(["session": ["session_id": "s"]]), history(saved)]
        await chat.answerConsent(true)
        let fresh = try XCTUnwrap(products(chat).first)
        chat.appendPurchaseNotice(status, instance: old.instance)
        XCTAssertTrue(notices(chat).isEmpty)
        chat.appendPurchaseNotice(status, instance: fresh.instance)
        XCTAssertEqual(notices(chat).count, 1)
    }
}

extension AgentPurchaseRefreshTests {
    /// 只取卡片当前持有的展示内容，不依赖 payload 的具体类型。
    private func shownText(_ product: ChatProduct) -> String {
        let payload: Any = product.payload
        guard let data = payload as? Data else { return String(describing: payload) }
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    func testChangedContentRejectsOldWriteBackButStillShowsOldStop() async throws {
        let chat = controller()
        var renamed = item()
        renamed["title"] = "降噪头戴新款"
        let sibling = item("jd:2")
        remote.turns = try [turn("1", [card([item(), sibling])])]
        await chat.submit("找耳机")
        let old = try XCTUnwrap(products(chat).first)
        XCTAssertTrue(shownText(old).contains("耳机"))

        for _ in 1...2 {
            try await reload(chat, [asked("u1", "找耳机"), reply("1", [card([renamed, sibling])])])
            let loaded = products(chat).map(\.payload)
            chat.replaceProduct(old.instance) { value in
                XCTFail("商品内容已更新，旧卡的写回不能再执行")
                return value
            }
            XCTAssertEqual(products(chat).map(\.payload), loaded)
        }

        let before = products(chat)
        XCTAssertEqual(before.map(\.id), ["card.jd:1", "card.jd:2"])
        let fresh = try XCTUnwrap(before.first)
        XCTAssertTrue(shownText(fresh).contains("降噪头戴新款"))
        XCTAssertFalse(shownText(fresh).contains("耳机"))

        let sent = remote.exchanges.count
        let status = try session.record(stop(item()))
        chat.appendPurchaseNotice(status, instance: old.instance)
        let notice = try XCTUnwrap(
            chat.messages.last?.purchaseNotices.first,
            "同一件商品只换了展示内容，迟到的停止购买结果仍须有提示"
        )
        XCTAssertEqual(notices(chat).count, 1)
        XCTAssertEqual(notice.messageKey, "error.30141")
        XCTAssertEqual(notice.platform, "jd")
        XCTAssertEqual(notice.searchKey, "btn.search_similar")
        XCTAssertTrue(chat.noticeActive(notice))

        XCTAssertEqual(chat.messages.map(\.id), ["u1", "1"])
        XCTAssertEqual(products(chat).map(\.instance), before.map(\.instance))
        XCTAssertEqual(products(chat).map(\.payload), before.map(\.payload))
        XCTAssertEqual(remote.exchanges.count, sent)
    }
}

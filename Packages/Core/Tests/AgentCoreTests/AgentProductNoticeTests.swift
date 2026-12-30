@testable import AgentCore
import CouliNetwork
import Foundation
import ProductSearch
import XCTest

@MainActor
final class AgentProductNoticeTests: XCTestCase {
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

    private func card(_ items: [Object], quote: Bool = false) -> Object {
        let list: Object = ["result_set_id": "set", "layout": "list", "items": items]
        let single: Object = ["product": items[0], "tlj_kind": "unknown", "material": NSNull()]
        return ["seq": 2, "card_id": "container", "type": quote ? "rebate_quote" : "product_list",
                "schema_version": 1, "fallback_text": "never display for confirmed stop", "data": quote ? single : list]
    }

    private func turn(_ id: String, _ object: Object) throws -> [AgentDelivery] {
        func frame(_ seq: Int, _ event: String, _ value: Object) throws -> AgentDelivery {
            .frame(AgentFrame(id: seq, event: event, data: try JSONSerialization.data(withJSONObject: value)))
        }
        return try [
            frame(1, "meta", ["session_id": "s", "run_id": "r" + id, "message_id": id, "prompt_version": "1",
                              "model_label": "a", "ai_label": "AI"]),
            frame(2, "card", object), frame(3, "done", ["finish_reason": "stop", "quota_left": 5]),
        ]
    }

    func testInitialUnpromotedOrOffShelfQuoteIsOnlyANoticeAndSearchUsesThisTurn() async throws {
        for reason in [ProductStop.Reason.noRebate, .offShelf] {
            session.clear()
            let chat = controller()
            let status: Object = ["platform": "jd", "product_key": "jd:1",
                                  "rebate_basis": reason == .noRebate ? "no_rebate" : "normal",
                                  "availability": reason == .offShelf ? "off_shelf" : "ok"]
            remote.turns = try [turn("1", card([status], quote: true)), turn("2", card([item(), item("jd:2")]))]
            await chat.submit("「标题 1」")
            let first = try XCTUnwrap(chat.messages.last?.cards.first)
            let notice = try XCTUnwrap(first.productNotice)
            XCTAssertTrue(first.products.isEmpty)
            XCTAssertEqual(notice.messageKey, reason.messageKey)
            XCTAssertEqual(notice.searchKey, "clipboard.search_by_name")
            XCTAssertFalse(notice.showsRefresh)
            XCTAssertEqual(session.stop(item())?.reason, reason)
            await chat.submit("「标题 2」")
            XCTAssertEqual(chat.pastedSource(for: notice), "「标题 1」")
            XCTAssertEqual(chat.messages.last?.cards.first?.products.map(\.id), ["card.jd:2"])
            chat.invalidate()
            XCTAssertFalse(chat.noticeActive(notice))
            XCTAssertNil(chat.pastedSource(for: notice))
        }
    }

    func testPurchaseFailureKeepsBothOldCardsAndAppendsOnlyLocalNotice() async throws {
        let chat = controller()
        remote.turns = try [turn("1", card([item(), item("jd:2")])), turn("2", card([item("jd:3")]))]
        await chat.submit("找耳机")
        let first = try XCTUnwrap(chat.messages.last?.cards.first?.products.first)
        let status = session.record(try XCTUnwrap(ProductStop(item: first.fields, reason: .jdUnsupported,
                                                              duringPurchase: true)))
        chat.appendPurchaseNotice(status, instance: UUID())
        XCTAssertTrue(chat.messages.last?.purchaseNotices.isEmpty == true)
        chat.appendPurchaseNotice(status, instance: first.instance)
        chat.replaceProduct(first.instance) { _ in XCTFail("历史卡不能变灰"); return [:] }
        let notice = try XCTUnwrap(chat.messages.last?.purchaseNotices.first)
        XCTAssertEqual(chat.messages.count, 2)
        XCTAssertEqual(chat.messages.last?.cards.first?.products.map(\.id), ["card.jd:1", "card.jd:2"])
        XCTAssertEqual(chat.messages.last?.cards.first?.products.first?.payload, first.payload)
        XCTAssertEqual(notice.messageKey, "error.30121")
        XCTAssertEqual(notice.searchKey, "btn.search_similar")
        XCTAssertEqual(notice.title, "耳机")
        XCTAssertEqual(notice.platform, "jd")
        XCTAssertTrue(chat.canRefresh(notice))
        XCTAssertEqual(remote.exchanges.count, 1)
        chat.draft = "写到一半"
        await chat.refreshBatch(notice, message: "换一批")
        XCTAssertEqual(chat.draft, "写到一半")
        XCTAssertEqual(remote.exchanges.count, 1)
        chat.draft = ""
        await chat.refreshBatch(notice, message: "换一批")
        XCTAssertEqual(remote.exchanges.count, 2)
        let data = try XCTUnwrap(remote.exchanges.last?.1.data(using: .utf8))
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
        XCTAssertEqual(Set(sent.keys), ["text", "client_msg_id"])
        XCTAssertEqual(sent["text"] as? String, "换一批")
        XCTAssertEqual(chat.messages.last?.cards.first?.products.first?.id, "card.jd:3")
        chat.newConversation()
        XCTAssertFalse(chat.noticeActive(notice))
        await chat.refreshBatch(notice, message: "换一批")
        XCTAssertEqual(remote.exchanges.count, 2)
    }

    func testRepeatedPastesOfSameProductUseCorrectSourceWithoutRefreshOrAutomaticSend() async throws {
        let chat = controller()
        var raw = item()
        raw["title"] = NSNull()
        let offer = card([raw], quote: true)
        remote.turns = try [turn("1", offer), turn("2", offer), turn("3", card([item("jd:2")]))]
        await chat.submit("「第一次」")
        await chat.submit("「第二次」")
        let fromSecond = try XCTUnwrap(chat.messages.last?.cards.first?.products.first)
        await chat.submit("无关的后续输入")
        let status = session.record(try XCTUnwrap(ProductStop(item: raw, reason: .offShelf, duringPurchase: true)))
        chat.appendPurchaseNotice(status, instance: fromSecond.instance)
        let notice = try XCTUnwrap(chat.messages.last?.purchaseNotices.first)
        XCTAssertEqual(chat.pastedSource(for: notice), "「第二次」")
        XCTAssertFalse(notice.showsRefresh)
        await chat.refreshBatch(notice, message: "换一批")
        XCTAssertEqual(remote.exchanges.count, 3)
        XCTAssertTrue(remote.calls.isEmpty)
    }
}

import Clipboard
@testable import Couli
import Foundation
import Product
import ProductSearch
import Router
import Search
import Trade
import XCTest

/// 被取消的复核 A 迟到时，页面上已有取价更晚的报价 B。
/// A 说返利为零，或者 B 来自本页重搜、会话里没有记录，都不能让列表和详情倒退到 A。
/// A 取价确实更晚时照常生效，下架结论也照常生效。
extension ProductQuoteLateReturnGuardTests {
    // MARK: - B 来自另一页的购买复核，A 返利为零

    func testLateOlderZeroRebateCannotRollBackListOrOpenDetail() async throws {
        let flow = try makeFlow()
        let scene = try await quoteFromDetailAfterCancelledListCheck(flow)
        try checkRebate(flow.listCard(scene.list), "列表，迟到之前")
        try checkRebate(scene.detail, "详情，迟到之前")
        flow.serve(.earlier)
        try flow.releaseLate(.earlier, zeroRebate: true)
        await drain()
        try checkFresher(flow, scene.list)
        try checkFresher(scene.detail)
    }

    func testLateOlderZeroRebateCannotRollBackListAfterDetailCloses() async throws {
        let flow = try makeFlow()
        let scene = try await quoteFromDetailAfterCancelledListCheck(flow)
        scene.detail.onBack()
        XCTAssertEqual(flow.router.path.map(\.id), [scene.listID])
        flow.serve(.earlier)
        try flow.releaseLate(.earlier, zeroRebate: true)
        await drain()
        try checkFresher(flow, scene.list)
        flow.serve(.original)
        try await checkFresher(openDetail(flow, from: scene.list))
    }

    /// 反过来由详情发起 A，在它上面打开的搜索页取得 B。
    func testLateOlderReplyCannotRollBackDetailThatStartedIt() async throws {
        try await checkDetailOrigin(zeroRebate: false)
    }

    func testLateOlderZeroRebateCannotRollBackDetailThatStartedIt() async throws {
        try await checkDetailOrigin(zeroRebate: true)
    }

    private func checkDetailOrigin(zeroRebate: Bool) async throws {
        let flow = try makeFlow()
        let first = try await openList(flow)
        let detail = try await openDetail(flow, from: first.page)
        try buy(detail)
        _ = try await flow.held(open: 1)
        let purchase = try XCTUnwrap(detail.purchase)
        purchase.cancelLoading(purchase.state.loadingTicket)
        XCTAssertEqual(purchase.state.phase, .idle, "前提是用户已取消 A")

        let second = try await openList(flow)
        flow.serve(.fresher)
        second.page.onBuy(flow.listCard(second.page))
        _ = try await flow.held(open: 2)
        try flow.release(open: 2, with: .fresher)
        await authResetWait { flow.isComplete(flow.listCard(second.page), .fresher) }
        try checkFresher(flow, second.page, "迟到之前")
        try checkFresher(detail, "迟到之前")

        flow.serve(.earlier)
        try flow.releaseLate(.earlier, zeroRebate: zeroRebate)
        await drain()
        try checkFresher(detail)
        try checkFresher(flow, first.page)
        try checkFresher(flow, second.page)
    }

    // MARK: - B 来自本页重搜，会话没有记录

    func testLateOlderReplyCannotRollBackListAfterSearchingAgain() async throws {
        try await checkSearchedAgain(zeroRebate: false, opensDetail: false)
    }

    func testLateOlderZeroRebateCannotRollBackListAfterSearchingAgain() async throws {
        try await checkSearchedAgain(zeroRebate: true, opensDetail: false)
    }

    /// 重搜后再进详情，详情的 B 同样直接来自服务端。
    func testLateOlderReplyCannotRollBackDetailOpenedAfterSearchingAgain() async throws {
        try await checkSearchedAgain(zeroRebate: false, opensDetail: true)
    }

    func testLateOlderZeroRebateCannotRollBackDetailOpenedAfterSearchingAgain() async throws {
        try await checkSearchedAgain(zeroRebate: true, opensDetail: true)
    }

    private func checkSearchedAgain(zeroRebate: Bool, opensDetail: Bool) async throws {
        let flow = try makeFlow()
        let list = try await searchAgainAfterCancelledCheck(flow)
        let detail = try await opensDetail ? openDetail(flow, from: list) : nil
        if let detail {
            try checkFresher(detail, "迟到之前")
        }
        try check(flow.sharedCard(), .original, "前提是会话没有新记录")
        flow.serve(.earlier)
        try flow.releaseLate(.earlier, zeroRebate: zeroRebate)
        await drain()
        try checkFresher(flow, list)
        if let detail {
            try checkFresher(detail)
        }
    }

    // MARK: - 仍须生效的迟到结果

    func testLateNewerReplyStillUpdatesListAfterSearchingAgain() async throws {
        let flow = try makeFlow()
        let list = try await searchAgainAfterCancelledCheck(flow)
        flow.serve(.latest)
        try flow.releaseLate(.latest, zeroRebate: false)
        await authResetWait { flow.isComplete(flow.listCard(list), .latest) }
        try check(flow.listCard(list), .latest, "列表")
        try check(flow.sharedCard(), .latest, "会话记录")
    }

    /// 不能靠丢掉所有零返利来通过。取价更晚的零返利是最新结论。
    func testLateNewerZeroRebateStillUpdatesList() async throws {
        let flow = try makeFlow()
        let scene = try await quoteFromDetailAfterCancelledListCheck(flow)
        flow.serve(.latest)
        try flow.releaseLate(.latest, zeroRebate: true)
        await drain()
        try checkNoRebate(flow.listCard(scene.list), .latest)
    }

    func testLateNewerZeroRebateStillUpdatesListAfterSearchingAgain() async throws {
        let flow = try makeFlow()
        let list = try await searchAgainAfterCancelledCheck(flow)
        flow.serve(.latest)
        try flow.releaseLate(.latest, zeroRebate: true)
        await drain()
        try checkNoRebate(flow.listCard(list), .latest)
    }

    /// 只约束可购状态，不约束下架后显示哪份价格。
    func testLateOffShelfStillDisablesListAndDetail() async throws {
        let flow = try makeFlow()
        let scene = try await quoteFromDetailAfterCancelledListCheck(flow)
        flow.serve(.earlier)
        try flow.releaseLate(.earlier, zeroRebate: false, availability: "off_shelf")
        await drain()
        XCTAssertEqual(flow.listCard(scene.list)["availability"] as? String, "off_shelf")
        XCTAssertEqual(scene.detail.controller.snapshot.notice?.reason, .offShelf)
        XCTAssertFalse(scene.detail.controller.canBuy)
    }
}

// MARK: - 步骤与核对

private extension ProductQuoteLateReturnGuardTests {
    /// 列表发起 A 并取消，同一页换词重搜得到 B。第 1 次 open 是 A，仍在途。
    func searchAgainAfterCancelledCheck(_ flow: QuoteFlow) async throws -> SearchPageConfig {
        let list = try await openList(flow).page
        let purchase = try XCTUnwrap(list.purchaseController)
        list.onBuy(flow.listCard(list))
        let pending = try await flow.held(open: 1)
        purchase.cancelLoading(purchase.state.loadingTicket)
        XCTAssertEqual(purchase.state.phase, .idle, "前提是用户已取消 A")

        flow.serveEverywhere(.fresher)
        XCTAssertTrue(list.controller.submit("纯牛奶"))
        await authResetWait {
            list.controller.snapshot.phase == .content && flow.isComplete(flow.listCard(list), .fresher)
        }
        try checkFresher(flow, list, "迟到之前")
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(pending), "前提是 A 仍未返回")
        return list
    }

    func checkFresher(
        _ flow: QuoteFlow, _ list: SearchPageConfig, _ moment: String = "迟到之后", line: UInt = #line
    ) throws {
        let card = flow.listCard(list)
        try check(card, .fresher, "列表，\(moment)", line: line)
        try checkRebate(card, "列表，\(moment)", line: line)
    }

    func checkFresher(_ detail: ProductPageConfig, _ moment: String = "迟到之后", line: UInt = #line) throws {
        try check(detail.controller.snapshot.product, .fresher, "详情，\(moment)", line: line)
        try checkRebate(detail, "详情，\(moment)", line: line)
    }

    func checkRebate(_ detail: ProductPageConfig, _ place: String, line: UInt = #line) throws {
        let snapshot = detail.controller.snapshot
        try checkRebate(XCTUnwrap(snapshot.product, place, line: line), place, line: line)
        XCTAssertNil(snapshot.notice, place, line: line)
        XCTAssertEqual(snapshot.view?.priceUnavailable, false, place, line: line)
        XCTAssertTrue(detail.controller.canBuy, "\(place)仍可购买", line: line)
    }

    /// 金额之外，无返利的口径、按钮、原因和标签也不能残留。
    func checkRebate(_ card: TradeObject, _ place: String, line: UInt = #line) throws {
        XCTAssertEqual(card["rebate_basis"] as? String, "normal", "\(place)的返利口径", line: line)
        XCTAssertEqual(action(card), "btn.buy.coupon", "\(place)的购买按钮", line: line)
        XCTAssertNil(card["no_rebate_cause"] as? String, "\(place)的无返利原因", line: line)
        XCTAssertEqual(card["benefit_tags"] as? [String], [CardPatch.hasCouponTag], "\(place)的标签", line: line)
        XCTAssertEqual(card["availability"] as? String, "ok", place, line: line)
    }

    func checkNoRebate(_ card: TradeObject, _ quote: QuoteSample, line: UInt = #line) throws {
        XCTAssertEqual(card["final_price_fen"] as? Int, quote.deal, line: line)
        XCTAssertEqual(card["quoted_at"] as? String, quote.instant, line: line)
        XCTAssertEqual(card["rebate_max_fen"] as? Int, 0, line: line)
        XCTAssertEqual(card["rebate_basis"] as? String, "no_rebate", line: line)
        XCTAssertEqual(action(card), "btn.buy.no_rebate", line: line)
    }

    func action(_ card: TradeObject) -> String? {
        (card["cta"] as? TradeObject)?["text_key"] as? String
    }
}

@MainActor
private extension QuoteFlow {
    /// 搜索与取商品都返回这份报价，open 仍等用例放行。
    func serveEverywhere(_ quote: QuoteSample) {
        let path = "/v1/products/" + Self.key
        let product = envelope(card(quote))
        let results = envelope([
            "items": [card(quote)], "fallback_items": [TradeObject](), "has_more": false, "next_cursor": NSNull(),
        ])
        let empty = envelope([:])
        Network.install { request in
            if request.path.hasSuffix("/open") {
                return .hold
            }
            switch request.path.removingPercentEncoding ?? request.path {
            case path: return product
            case "/v1/products/search": return results
            default: return empty
            }
        }
    }

    /// 放行第 1 次 open，也就是已被取消的 A。
    func releaseLate(_ quote: QuoteSample, zeroRebate: Bool, availability: String = "ok") throws {
        let request = try openRequest(1)
        XCTAssertTrue(Network.heldIds.contains(request.id), "A 应仍在途")
        let rebate = zeroRebate ? 0 : quote.rebate
        var reply: TradeObject = [
            "attempt_id": "attempt-late", "availability": availability, "price_changed": true,
            "old_final_price_fen": QuoteSample.original.deal, "new_final_price_fen": quote.deal,
            "new_rebate_min_fen": rebate, "new_rebate_max_fen": rebate, "quoted_at": quote.instant,
            "jump": ["primary": ["type": "h5", "value": "https://example.invalid/item"], "fallbacks": [TradeObject]()],
        ]
        if zeroRebate {
            reply["no_rebate_cause"] = "price_compare"
        }
        Network.release(request.id, with: envelope(reply))
    }
}

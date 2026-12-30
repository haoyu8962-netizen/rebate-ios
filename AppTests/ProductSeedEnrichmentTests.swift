@testable import Couli
import Foundation
import Product
import ProductSearch
import Router
import Trade
import XCTest

/// 识别出的商品立即以 parse 卡显示，再静默补取一次详情字段。
/// 补取只加内容，parse 的链接、报价、返利和购买按钮原样保留。全程走真实的识别、路由、AppSearch 与购买接线。
@MainActor
final class ProductSeedEnrichmentTests: ProductSeedEnrichmentCase {
    private typealias Network = WalletStubProtocol

    // MARK: - 打开与补取

    func testSingleRecognizedCardShowsAtOnceThenGainsOnlyDetailFields() async throws {
        let flow = try makeFlow()
        let seed = try SeedSample.seed()
        let detail = try await flow.open(seed)
        // 此时补取还没有应答，页面已经完整可用。
        assertNormal(detail, "补取返回之前")
        try assertSame(detail.card(), seed, "先显示 parse 卡")
        XCTAssertEqual(detail.page.shop?.available, false, "种子没有进店资格")

        let request = try await flow.heldGet(detail)
        try assertRequest(request, key: SeedSample.key, ref: SeedSample.ref)
        assertNormal(detail, "补取在途")
        try assertSame(detail.card(), seed, "补取在途不改页面")

        try await flow.enrich(detail, with: SeedSample.fresh(of: seed))
        try assertSame(detail.card(), seed.merging(SeedSample.extras()) { $1 }, "只多出详情字段")
        assertNormal(detail, "补取之后")
        XCTAssertEqual(detail.page.shop?.available, true, "进店入口随补取出现")
        try assertNoPurchaseWork(flow, detail)
    }

    func testCardChosenFromSeveralFetchesOnlyThatProduct() async throws {
        let flow = try makeFlow()
        let sibling = try SeedSample.sibling()
        let detail = try await flow.open([SeedSample.seed(), sibling], pick: 1)
        assertNormal(detail, "选中之后")
        try assertSame(detail.card(), sibling, "显示选中的那张")
        try await assertRequest(flow.heldGet(detail), key: SeedSample.siblingKey, ref: SeedSample.siblingRef)
        try await flow.enrich(detail, with: SeedSample.fresh(of: sibling))
        try assertSame(detail.card(), sibling.merging(SeedSample.extras()) { $1 }, "只多出详情字段")
        await authResetDrain()
        XCTAssertEqual(flow.gets(detail), 1, "没选中的不取")
        try assertNoPurchaseWork(flow, detail)
    }

    func testCoveringAndReturningDoesNotFetchAgain() async throws {
        let flow = try makeFlow()
        let seed = try SeedSample.seed()
        let detail = try await flow.open(seed)
        try await flow.enrich(detail, with: SeedSample.fresh(of: seed))
        flow.router.open(RouteRequest(route: "Search", from: .inApp))
        try flow.router.close(XCTUnwrap(flow.router.path.last))
        XCTAssertEqual(flow.router.path.map(\.id), [detail.destination.id], "前提：已回到详情")
        detail.page.controller.start()
        await authResetDrain()
        XCTAssertEqual(flow.gets(detail), 1)
    }

    /// 没有种子的入口照旧只加载一次，用服务端整张卡。
    func testDetailWithoutSeedStillLoadsWholeCardOnce() async throws {
        let flow = try makeFlow()
        flow.install([])
        flow.router.open(RouteRequest(route: "ProductDetail", values: [
            "platform": .string("taobao"), "product_key": .string(SeedSample.key), "item_ref": .string(SeedSample.ref),
        ], from: .inApp))
        let destination = try XCTUnwrap(flow.router.path.last)
        let page = flow.search.productPage(destination)
        page.controller.start()
        let detail = SeededDetail(destination: destination, page: page, earlier: 0)
        XCTAssertEqual(detail.snapshot.phase, .loading)
        let card = try SeedSample.fresh(of: SeedSample.seed())
        try await flow.answer(flow.heldGet(detail), card)
        await authResetWait { detail.snapshot.phase == .content }
        await authResetDrain()
        try assertSame(detail.card(), card, "没有种子时用整张卡")
        XCTAssertEqual(flow.gets(detail), 1)
    }

    // MARK: - 购买沿用 parse 链接与报价

    func testPurchaseAfterEnrichmentUsesParseLinkAndQuote() async throws {
        let flow = try makeFlow()
        let seed = try SeedSample.seed()
        let detail = try await flow.open(seed)
        try await flow.enrich(detail, with: SeedSample.fresh(of: seed))
        try flow.buy(detail)
        _ = try await flow.heldOpen()
        XCTAssertEqual(flow.opens.map(\.path), ["/v1/links/\(SeedSample.link)/open"], "不能换成 detail 链接")
        let offered = try XCTUnwrap(detail.purchase().state.card)
        for field in ["link_id", "final_price_fen", "coupon_fen", "rebate_min_fen", "rebate_max_fen", "quoted_at"] {
            XCTAssertEqual(offered[field] as? NSObject, seed[field] as? NSObject, "购买使用的 \(field)")
        }
        XCTAssertEqual(flow.gets(detail), 1)
    }

    /// 购买不等补取。复核换了链接之后，迟到的补取不能改回去。
    func testPurchaseWorksBeforeEnrichmentAndKeepsItsNewLink() async throws {
        let flow = try makeFlow()
        let seed = try SeedSample.seed()
        let detail = try await flow.open(seed)
        let get = try await flow.heldGet(detail)
        let open = try await flow.buyThenCancel(detail)
        XCTAssertEqual(flow.opens.map(\.path), ["/v1/links/\(SeedSample.link)/open"])
        Network.release(open, with: flow.recheck(seed, ["new_link_id": "recheck-link"]))
        await authResetWait { detail.snapshot.product?["link_id"] as? String == "recheck-link" }
        let bought = try detail.card()
        XCTAssertEqual(bought["link_id"] as? String, "recheck-link", "前提：复核结果已写入")
        XCTAssertEqual(bought["quoted_at"] as? String, "2026-10-22T10:05:00+08:00", "前提：取价时间已更新")

        flow.answer(get, SeedSample.fresh(of: seed))
        await authResetDrain()
        try assertOriginalKept(detail, bought, "复核之后的补取")
        assertNormal(detail, "复核之后的补取")
    }

    func testPriceRecheckBeforeEnrichmentIsNotRolledBackAndStillCompletes() async throws {
        let flow = try makeFlow()
        let seed = try SeedSample.seed()
        let detail = try await flow.open(seed)
        let get = try await flow.heldGet(detail)
        try flow.buy(detail)
        let quote: TradeObject = ["final_price_fen": 4000, "rebate_min_fen": 80, "rebate_max_fen": 80]
        try await Network.release(flow.heldOpen(), with: flow.recheck(seed, [
            "price_changed": true, "new_final_price_fen": 4000, "new_rebate_min_fen": 80, "new_rebate_max_fen": 80,
            "new_link_id": "recheck-link",
        ]))
        // 改价后的价格补齐是原有流程，与种子补取是两次请求。
        let fill = try await flow.heldGet(detail, 2)
        let changed = try detail.card()
        XCTAssertTrue(CardPatch.pricePending(changed), "前提：新价待补齐")
        assertSame(changed.filter { quote.keys.contains($0.key) }, quote, "前提：新价已写入")

        flow.answer(get, SeedSample.fresh(of: seed))
        await authResetDrain()
        try assertOriginalKept(detail, changed, "旧价的补取")
        XCTAssertNil(try detail.card()["coupon_end_at"] as? String, "旧券的到期时间不能配新价")
        XCTAssertNotNil(try detail.purchase().state.dialog, "改价确认仍在")

        flow.answer(fill, SeedSample.fresh(of: seed, quote.merging([
            "price_fen": 5000, "est_net_price_fen": 3920, "quoted_at": "2026-10-22T10:05:00+08:00",
        ]) { $1 }))
        await authResetWait { detail.snapshot.product?["coupon_fen"] as? Int == 1000 }
        let filled = try detail.card()
        XCTAssertEqual(filled["coupon_fen"] as? Int, 1000, "补取不能让价格补齐失效")
        XCTAssertEqual(filled["price_fen"] as? Int, 5000)
        XCTAssertEqual(filled["est_net_price_fen"] as? Int, 3920)
        assertSame(filled.filter { quote.keys.contains($0.key) }, quote, "补齐之后")
        XCTAssertEqual(filled["link_id"] as? String, "recheck-link")
        XCTAssertFalse(CardPatch.pricePending(filled))
    }

    func testZeroRebateRecheckBeforeEnrichmentIsNotRestored() async throws {
        let flow = try makeFlow()
        let seed = try SeedSample.seed()
        let detail = try await flow.open(seed)
        let get = try await flow.heldGet(detail)
        let open = try await flow.buyThenCancel(detail)
        Network.release(open, with: flow.recheck(seed, ["new_rebate_min_fen": 0, "new_rebate_max_fen": 0]))
        await authResetWait { detail.snapshot.product?["rebate_basis"] as? String == "no_rebate" }
        let bought = try detail.card()
        XCTAssertEqual(bought["rebate_basis"] as? String, "no_rebate", "前提：复核后无返利")

        flow.answer(get, SeedSample.fresh(of: seed))
        await authResetDrain()
        try assertOriginalKept(detail, bought, "无返利之后的补取")
    }

    // MARK: - 步骤

    private func assertRequest(
        _ request: WalletStubProtocol.Recorded, key: String, ref: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let path = request.path.removingPercentEncoding ?? request.path
        XCTAssertEqual(path, "/v1/products/" + key, file: file, line: line)
        let items = try XCTUnwrap(URLComponents(string: "?" + request.query)?.queryItems, file: file, line: line)
        XCTAssertEqual(items.map(\.name), ["item_ref"], file: file, line: line)
        XCTAssertEqual(items.first?.value, ref, "item_ref 原样带上", file: file, line: line)
    }
}

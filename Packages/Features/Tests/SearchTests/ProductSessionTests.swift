import Foundation
import ProductSearch
import XCTest

@MainActor
final class ProductSessionTests: XCTestCase {
    private func item(_ key: String = "tb:milk", platform: String = "taobao", title: String = "milk") -> [String: Any] {
        ["platform": platform, "product_key": key, "title": title, "availability": "ok", "rebate_basis": "normal",
         "link_id": "detail-id", "item_ref": "ref", "final_price_fen": 2990, "cta": ["text_key": "btn.buy"]]
    }

    private func detail(_ products: ProductSession, _ api: ManualSearchApi) -> ProductDetailController {
        ProductDetailController(api: api, platform: "taobao", productKey: "tb:milk", itemRef: "ref",
                                products: products, context: { ["loggedIn": true] })
    }

    private func search(_ products: ProductSession, _ api: ManualSearchApi) -> SearchController {
        let controller = SearchController(api: api, config: FakeSearchConfig(), products: products)
        controller.open(query: "milk", platform: "taobao")
        return controller
    }

    private func reply(_ api: ManualSearchApi, _ index: Int, _ cards: [String], more: Bool = false) {
        api.respond(index, SearchFixtures.envelope(0, data: SearchFixtures.page(cards, more: more)))
    }

    func testInitialStatusOnlyUsesConfirmedSignalAndExemptsTlj() throws {
        var raw = item()
        raw["rebate_max_fen"] = 0
        XCTAssertNil(ProductStop.initialReason(raw), "不能由金额判断下架或不可推广")
        raw["rebate_basis"] = "no_rebate"
        XCTAssertEqual(ProductStop.initialReason(raw), .noRebate)
        raw["tlj"] = ["kind": "exclusive"]
        XCTAssertNil(ProductStop.initialReason(raw))
        raw["availability"] = "off_shelf"
        XCTAssertEqual(ProductStop.initialReason(raw), .offShelf)
        XCTAssertNil(ProductStop(item: raw, reason: .jdUnsupported, duringPurchase: true))
        let jd = try XCTUnwrap(ProductStop(item: item("jd:milk", platform: "jd", title: " "),
                                           reason: .jdUnsupported, duringPurchase: true))
        XCTAssertNil(jd.title)
        XCTAssertEqual(jd.searchKey, "clipboard.search_by_name")
        XCTAssertEqual(jd.searchProduct as? [String: String], ["platform": "jd", "product_key": "jd:milk"])
    }

    func testInitialOffShelfOrNoRebateNeverShowsOldPricingAndReentryDoesNotFetch() async throws {
        for (code, reason) in [(30141, ProductStop.Reason.offShelf), (30148, .noRebate)] {
            let products = ProductSession()
            let api = ManualSearchApi()
            let first = detail(products, api)
            first.start()
            await eventually { api.count == 1 }
            api.respond(0, SearchFixtures.envelope(code, data: "{}"))
            await eventually { first.snapshot.stop != nil }
            let stop = try XCTUnwrap(first.snapshot.stop)
            XCTAssertEqual(stop.reason, reason)
            XCTAssertFalse(stop.duringPurchase)
            XCTAssertNil(stop.title)
            XCTAssertNil(first.snapshot.product)
            XCTAssertFalse(first.buyIntent())
            XCTAssertFalse(first.retry())
            first.leave()
            let again = detail(products, api)
            again.start()
            XCTAssertEqual(again.snapshot.stop, stop)
            XCTAssertFalse(again.buyIntent())
            await settle()
            XCTAssertEqual(api.count, 1)
            again.leave()
        }
    }

    func testNoRebateInCardStopsSeedAndSuppressesSameProductInNewSearchUntilCleared() async throws {
        let api = ManualSearchApi()
        let products = ProductSession()
        let page = detail(products, api)
        var source = item()
        source["rebate_basis"] = "no_rebate"
        page.startSeeded(source)
        let stop = try XCTUnwrap(page.snapshot.stop)
        XCTAssertEqual(stop.reason.messageKey, "no_rebate.notice")
        XCTAssertEqual(stop.searchKey, "btn.search_similar")
        XCTAssertEqual(stop.searchProduct["title"] as? String, "milk")
        XCTAssertNil(stop.searchProduct["link_id"])
        XCTAssertNil(stop.searchProduct["item_ref"])
        XCTAssertFalse(page.buyIntent())
        XCTAssertNil(products.visible(item()))
        XCTAssertNotNil(products.visible(item(platform: "jd")))
        page.leave()
        let results = search(products, api)
        await eventually { api.count == 1 }
        reply(api, 0, [SearchFixtures.card("tb:milk"), SearchFixtures.card("tb:fruit")])
        await eventually { results.snapshot.phase == .content }
        XCTAssertEqual(results.snapshot.items.compactMap { $0["product_key"] as? String }, ["tb:fruit"])
        XCTAssertTrue(results.submit("changed"))
        await eventually { api.count == 2 }
        reply(api, 1, [SearchFixtures.card("tb:milk")])
        await eventually { results.snapshot.phase == .empty }
        XCTAssertTrue(results.snapshot.items.isEmpty)
        results.leave()
        products.clear()
        XCTAssertNotNil(products.visible(item()))
    }

    func testCheckoutStopsVisibleListAndInvalidatesLateDetailEvenWhenNetworkIgnoresCancel() async throws {
        let api = ManualSearchApi()
        let products = ProductSession()
        let results = search(products, api)
        await eventually { api.count == 1 }
        reply(api, 0, [SearchFixtures.card("tb:milk"), SearchFixtures.card("tb:fruit")])
        await eventually { results.snapshot.items.count == 2 }
        let page = detail(products, api)
        page.start()
        await eventually { api.count == 2 }
        let stop = try XCTUnwrap(ProductStop(item: item(), reason: .offShelf, duringPurchase: true))
        products.record(stop)
        XCTAssertFalse(api.isValid(1))
        XCTAssertFalse(page.buyIntent())
        XCTAssertEqual(results.snapshot.items.count, 1)
        XCTAssertEqual(results.snapshot.items.first?["product_key"] as? String, "tb:fruit")
        api.respond(1, SearchFixtures.envelope(0, data: SearchFixtures.card("tb:milk")))
        await settle()
        XCTAssertEqual(page.snapshot.stop, stop)
        XCTAssertNil(page.snapshot.product)
        XCTAssertNil(page.snapshot.view)
        XCTAssertNil(products.visible(item()))
        results.leave()
        page.leave()
    }

    func testFilteredPageAdvancesPastOriginalAndHaltsAtRepeatedCursor() async {
        let products = ProductSession()
        let api = ManualSearchApi()
        let results = search(products, api)
        await eventually { api.count == 1 }
        reply(api, 0, [SearchFixtures.card("tb:x", basis: "no_rebate")], more: true)
        await eventually { api.count == 2 }
        XCTAssertTrue(api.call(1).query?.contains("cursor=c2") == true)
        reply(api, 1, [SearchFixtures.card("tb:x", availability: "off_shelf")], more: true)
        await eventually { !results.snapshot.loadingMore }
        await settle()
        XCTAssertEqual(api.count, 2)
        XCTAssertTrue(results.snapshot.items.isEmpty)
        XCTAssertEqual(results.snapshot.phase, .empty)
        results.leave()
    }

    func testRepricingSyncDoesNotLeakLinksShopOrSessionSpecificReferences() async throws {
        let products = ProductSession()
        let api = ManualSearchApi()
        let results = search(products, api)
        await eventually { api.count == 1 }
        reply(api, 0, [SearchFixtures.card("tb:milk")], more: true)
        await eventually { results.snapshot.items.count == 1 }
        let page = detail(products, api)
        page.startSeeded(item())
        var changed = item()
        changed["link_id"] = "new-page-link"
        changed["quoted_at"] = "2026-12-25T12:15:00.321Z"
        changed["item_ref"] = "changed-ref"
        changed["final_price_fen"] = 1234
        changed["shop_entry"] = true
        changed["is_favorite"] = true
        products.reprice(changed)
        XCTAssertEqual(page.snapshot.product?["final_price_fen"] as? Int, 1234)
        XCTAssertEqual(page.snapshot.product?["link_id"] as? String, "detail-id")
        XCTAssertNil(page.snapshot.product?["shop_entry"])
        XCTAssertNil(page.snapshot.product?["is_favorite"])
        XCTAssertEqual(results.snapshot.items.first?["item_ref"] as? String, "ref-tb:milk")
        XCTAssertEqual(results.snapshot.items.first?["link_id"] as? String, "l1")
        XCTAssertEqual(results.snapshot.items.first?["final_price_fen"] as? Int, 1234)
        results.updateItem(productKey: "tb:milk") { card in
            var updated = card
            updated["link_id"] = "new-list-link"
            updated["price_fen"] = 2222
            products.reprice(updated)
            return updated
        }
        XCTAssertEqual(results.snapshot.items.first?["link_id"] as? String, "new-list-link")
        XCTAssertEqual(page.snapshot.product?["link_id"] as? String, "detail-id")
        XCTAssertTrue(results.loadMore())
        await eventually { api.count == 2 }
        reply(api, 1, [SearchFixtures.card("tb:fruit")])
        await eventually { results.snapshot.items.count == 2 }
        XCTAssertEqual(results.snapshot.items.first?["link_id"] as? String, "new-list-link")
        XCTAssertEqual(results.snapshot.items.first?["price_fen"] as? Int, 2222)
        XCTAssertEqual(results.snapshot.items.first?["final_price_fen"] as? Int, 1234)
        let stop = try XCTUnwrap(ProductStop(item: item(), reason: .noRebate, duringPurchase: true))
        products.record(stop)
        products.reprice(changed)
        XCTAssertEqual(page.snapshot.stop, stop)
        XCTAssertEqual(results.snapshot.items.count, 1)
        results.leave()
        page.leave()
        products.clear()
        XCTAssertEqual(products.displayed(item())["final_price_fen"] as? Int, 2990)
    }
}

extension ProductSessionTests {
    func testNewerServerQuoteSurvivesLatePriceAndOnlyButtonCaptionCrossesCards() {
        let session = ProductSession()
        var source = item()
        source["quoted_at"] = "2026-12-01T12:00:00+08:00"
        source["cta"] = ["text_key": "btn.buy.coupon", "action": "retain", "token": "local"]
        var changed = item()
        changed["quoted_at"] = "2026-12-01T04:00:00.100Z"
        changed["cta"] = ["text_key": "btn.buy", "token": "remote", "link_id": "do-not-copy"]
        changed["final_price_fen"] = 1000
        session.reprice(changed)
        session.reprice(source)
        let shown = session.displayed(source)
        XCTAssertEqual(shown["final_price_fen"] as? Int, 1000)
        XCTAssertEqual(shown["cta"] as? [String: String], ["text_key": "btn.buy", "action": "retain", "token": "local"])
        source["quoted_at"] = "2026-12-01T12:00:00.101+08:00"
        XCTAssertEqual(session.displayed(source)["final_price_fen"] as? Int, 2990)
        source["quoted_at"] = nil
        source["rebate_basis"] = "no_rebate"
        XCTAssertNil(session.visible(source))
        XCTAssertEqual(session.displayed(source)["rebate_basis"] as? String, "no_rebate")
    }

    func testPartialStopResponseUsesRouteAndDoesNotKeepThePreviousCard() throws {
        let session = ProductSession()
        let page = detail(session, ManualSearchApi())
        page.startSeeded(["rebate_basis": "no_rebate", "price_fen": 7777])
        let state = try XCTUnwrap(page.snapshot.stop)
        XCTAssertNil(state.title)
        XCTAssertEqual(state.platform, "taobao")
        XCTAssertEqual(state.productKey, "tb:milk")
        XCTAssertEqual(state.reason, .noRebate)
        XCTAssertEqual(session.stop(item()), state)
        XCTAssertNil(page.snapshot.product)
        XCTAssertFalse(page.buyIntent())
        page.leave()
    }

    func testMismatchedCardDoesNotStopThisOrAnotherProductAndCannotBuy() {
        for var data in [item("tb:other"), item(platform: "jd")] {
            let session = ProductSession()
            let page = detail(session, ManualSearchApi())
            data["availability"] = "off_shelf"
            page.startSeeded(data)
            XCTAssertEqual(page.snapshot.phase, .error)
            XCTAssertNil(page.snapshot.stop)
            XCTAssertNil(page.snapshot.product)
            XCTAssertFalse(page.buyIntent())
            XCTAssertNil(session.stop(item()))
            XCTAssertNil(session.stop(data))
            page.leave()
        }
    }

    func testLateOtherPlatformCannotReplaceSearchCardWithSameProductKey() async {
        let session = ProductSession()
        let api = ManualSearchApi()
        let page = search(session, api)
        await eventually { api.count == 1 }
        reply(api, 0, [SearchFixtures.card("tb:milk")])
        await eventually { page.snapshot.phase == .content }
        page.updateItem(productKey: "tb:milk", platform: "jd") { _ in
            XCTFail("other platform")
            return [:]
        }
        XCTAssertEqual(page.snapshot.items.first?["link_id"] as? String, "l1")
        page.leave()
    }
}

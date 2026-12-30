import Clipboard
@testable import Couli
import CouliNetwork
import Foundation
import Generated
import Login
import Privacy
import Product
import ProductSearch
import Router
import Search
import Trade
import XCTest

/// 搜索列表发起的复核 A 被用户取消，之后同商品详情取得较新的报价 B 并同步到列表，A 才返回。
/// 旧报价不能让列表、详情或会话记录里的价格、返利和取价时间倒退。较新的报价、30144 整卡重取和同一时刻的补齐照常生效。
/// 全程走真实 AppSearch、AppTrade、Router 与网络层，只替换网络应答。改价会停在确认框，不发生外跳。
@MainActor
final class ProductQuoteLateReturnGuardTests: XCTestCase {
    private typealias Network = WalletStubProtocol

    func testLateOlderQuoteCannotRollBackListOrOpenDetail() async throws {
        let flow = try makeFlow()
        let scene = try await quoteFromDetailAfterCancelledListCheck(flow)
        // 服务端缓存也可能仍是旧价，补取不能把它带回来。
        flow.serve(.earlier)
        try flow.release(open: 1, with: .earlier)
        await drain()
        try check(flow.listCard(scene.list), .fresher, "原发起列表")
        try check(scene.detail.controller.snapshot.product, .fresher, "详情")
        try check(flow.sharedCard(), .fresher, "会话记录")
        XCTAssertEqual(scene.detail.controller.snapshot.view?.priceUnavailable, false)
    }

    func testLateOlderQuoteCannotRollBackListAfterDetailCloses() async throws {
        let flow = try makeFlow()
        let scene = try await quoteFromDetailAfterCancelledListCheck(flow)
        scene.detail.onBack()
        XCTAssertEqual(flow.router.path.map(\.id), [scene.listID])
        flow.serve(.earlier)
        try flow.release(open: 1, with: .earlier)
        await drain()
        try check(flow.listCard(scene.list), .fresher, "原发起列表")
        try check(flow.sharedCard(), .fresher, "会话记录")
        // 再进详情，服务端仍给旧缓存。
        flow.serve(.original)
        let reopened = try await openDetail(flow, from: scene.list)
        try check(reopened.controller.snapshot.product, .fresher, "重开的详情")
    }

    /// 取消只挡外跳。迟到的报价确实较新时，仍须更新列表、详情和会话记录，不能因为曾被取消就丢掉。
    func testLateNewerQuoteStillUpdatesListDetailAndSharedRecord() async throws {
        let flow = try makeFlow()
        let scene = try await quoteFromDetailAfterCancelledListCheck(flow)
        flow.serve(.latest)
        try flow.release(open: 1, with: .latest)
        await authResetWait { flow.isComplete(flow.listCard(scene.list), .latest) }
        try check(flow.listCard(scene.list), .latest, "原发起列表")
        try check(scene.detail.controller.snapshot.product, .latest, "详情")
        try check(flow.sharedCard(), .latest, "会话记录")
    }

    /// open 只给券后价和返利，券前价与券额由同一时刻的整卡补齐。两次取价时间相同，补齐不能当成旧报价丢掉。
    func testSameInstantFillAddsCouponToDetailListAndSharedRecord() async throws {
        let flow = try makeFlow()
        let list = try await openList(flow)
        let detail = try await openDetail(flow, from: list.page)
        flow.holdProduct()
        try buy(detail)
        _ = try await flow.held(open: 1)
        try flow.release(open: 1, with: .fresher)
        let fill = try await flow.heldProduct()
        for (card, place) in try [
            (flow.listCard(list.page), "列表"), (XCTUnwrap(detail.controller.snapshot.product), "详情"),
        ] {
            XCTAssertEqual(card["final_price_fen"] as? Int, QuoteSample.fresher.deal, place)
            XCTAssertEqual(card["quoted_at"] as? String, QuoteSample.fresher.instant, place)
            XCTAssertNil(card["coupon_fen"] as? Int, "\(place)的券额此刻未知，不能沿用旧值")
            XCTAssertTrue(CardPatch.pricePending(card), place)
        }
        Network.release(fill, with: flow.envelope(flow.card(.fresher)))
        await authResetWait { flow.isComplete(flow.listCard(list.page), .fresher) }
        try check(flow.listCard(list.page), .fresher, "列表")
        try check(detail.controller.snapshot.product, .fresher, "详情")
        try check(flow.sharedCard(), .fresher, "会话记录")
    }

    /// 商品信息失效后重取，标题、来源和链接整张更新。取价时间与现有报价相同，也不能丢掉这张卡。
    func testReloadAfter30144AtSameInstantReplacesWholeCard() async throws {
        try await checkReload(.fresher)
    }

    func testReloadAfter30144WithNewerQuoteReplacesWholeCard() async throws {
        try await checkReload(.latest)
    }

    private func checkReload(_ quote: QuoteSample) async throws {
        let flow = try makeFlow()
        let scene = try await quoteFromDetailAfterCancelledListCheck(flow)
        scene.detail.onBack()
        flow.serve(quote, reloaded: true)
        let purchase = try XCTUnwrap(scene.list.purchaseController)
        scene.list.onBuy(flow.listCard(scene.list))
        XCTAssertEqual(purchase.state.phase, .loading)
        let request = try await flow.held(open: 3)
        Network.release(request, with: .envelope(code: 30144, data: "{}", headers: [:]))
        await authResetWait { flow.listCard(scene.list)["link_id"] as? String == QuoteFlow.reloadedLink }
        let card = flow.listCard(scene.list)
        XCTAssertEqual(card["link_id"] as? String, QuoteFlow.reloadedLink, "重取到的整张卡必须生效")
        XCTAssertEqual(card["item_ref"] as? String, QuoteFlow.reloadedRef)
        XCTAssertEqual(card["title"] as? String, QuoteFlow.reloadedTitle)
        try check(card, quote, "列表")
        try check(flow.sharedCard(), quote, "会话记录")
    }
}

// MARK: - 步骤

extension ProductQuoteLateReturnGuardTests {
    struct Scene {
        let list: SearchPageConfig
        let listID: UUID
        let detail: ProductPageConfig
    }

    func makeFlow() throws -> QuoteFlow {
        let suite = "ProductQuoteLateReturnGuardTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        Network.reset()
        let flow = try QuoteFlow(suite: suite, defaults: defaults)
        addTeardownBlock { @MainActor in
            flow.router.path.removeAll()
            for id in Network.heldIds {
                Network.release(id, with: .disconnect)
            }
            await authResetDrain()
            Network.reset()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default
                .removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        }
        return flow
    }

    /// 结束时 A 仍在途，B 已完整显示在详情和列表。第 1 次 open 是 A，第 2 次是 B。
    func quoteFromDetailAfterCancelledListCheck(_ flow: QuoteFlow) async throws -> Scene {
        let list = try await openList(flow)
        let purchase = try XCTUnwrap(list.page.purchaseController)
        list.page.onBuy(flow.listCard(list.page))
        _ = try await flow.held(open: 1)
        XCTAssertEqual(purchase.state.phase, .loading)
        purchase.cancelLoading(purchase.state.loadingTicket)
        XCTAssertEqual(purchase.state.phase, .idle, "前提是用户已取消 A")

        let detail = try await openDetail(flow, from: list.page)
        try check(detail.controller.snapshot.product, .original, "详情初始")
        flow.serve(.fresher)
        try buy(detail)
        _ = try await flow.held(open: 2)
        try flow.release(open: 2, with: .fresher)
        await authResetWait { flow.isComplete(flow.listCard(list.page), .fresher) }
        try check(detail.controller.snapshot.product, .fresher, "前提是详情已取得 B")
        try check(flow.listCard(list.page), .fresher, "前提是 B 已同步到列表")
        try check(flow.sharedCard(), .fresher, "前提是会话记录为 B")
        XCTAssertTrue(try Network.heldIds.contains(flow.openRequest(1).id), "前提是 A 仍未返回")
        return Scene(list: list.page, listID: list.id, detail: detail)
    }

    func openList(_ flow: QuoteFlow) async throws -> (page: SearchPageConfig, id: UUID) {
        flow.router.open(RouteRequest(
            route: "Search", values: ["q": .string("牛奶"), "platform": .string("taobao")], from: .inApp
        ))
        let destination = try XCTUnwrap(flow.router.path.last)
        XCTAssertEqual(destination.route, "Search")
        let page = flow.search.searchPage(destination)
        page.start()
        await authResetWait { page.controller.snapshot.phase == .content }
        try check(flow.listCard(page), .original, "列表初始")
        return (page, destination.id)
    }

    func openDetail(_ flow: QuoteFlow, from list: SearchPageConfig) async throws -> ProductPageConfig {
        list.onOpenProduct("taobao", QuoteFlow.key, nil)
        let destination = try XCTUnwrap(flow.router.path.last)
        XCTAssertEqual(destination.route, "ProductDetail")
        let page = flow.search.productPage(destination)
        page.controller.start()
        await authResetWait { page.controller.snapshot.phase == .content }
        XCTAssertEqual(page.controller.snapshot.phase, .content)
        return page
    }

    func buy(_ detail: ProductPageConfig) throws {
        XCTAssertTrue(detail.controller.buyIntent())
        try detail.onBuyIntent(XCTUnwrap(detail.controller.snapshot.product))
        XCTAssertEqual(detail.purchase?.state.phase, .loading)
    }

    /// 迟到响应、随后的补取和主线程合并都完成。
    func drain() async {
        for _ in 0..<2 {
            await authResetDrain()
        }
    }

    func check(_ source: TradeObject?, _ quote: QuoteSample, _ place: String, line: UInt = #line) throws {
        let card = try XCTUnwrap(source, place, line: line)
        XCTAssertEqual(card["final_price_fen"] as? Int, quote.deal, "\(place)的券后价", line: line)
        XCTAssertEqual(card["price_fen"] as? Int, quote.price, "\(place)的券前价", line: line)
        XCTAssertEqual(card["coupon_fen"] as? Int, QuoteSample.coupon, "\(place)的券额", line: line)
        XCTAssertEqual(card["rebate_min_fen"] as? Int, quote.rebate, "\(place)的最低返利", line: line)
        XCTAssertEqual(card["rebate_max_fen"] as? Int, quote.rebate, "\(place)的最高返利", line: line)
        XCTAssertEqual(card["est_net_price_fen"] as? Int, quote.net, "\(place)的预估返后价", line: line)
        XCTAssertEqual(card["quoted_at"] as? String, quote.instant, "\(place)的取价时间", line: line)
        XCTAssertFalse(CardPatch.pricePending(card), "\(place)不能停在待补齐", line: line)
    }
}

/// 同一商品先后四次报价，价格、返利和取价时间都不同。
struct QuoteSample {
    static let coupon = 1000
    static let original = QuoteSample(deal: 10000, rebate: 1000, instant: "2026-12-26T10:00:00+08:00")
    /// A，取价早于 B。
    static let earlier = QuoteSample(deal: 9000, rebate: 900, instant: "2026-12-26T10:01:00+08:00")
    /// B。
    static let fresher = QuoteSample(deal: 8000, rebate: 640, instant: "2026-12-26T10:02:00+08:00")
    static let latest = QuoteSample(deal: 7000, rebate: 490, instant: "2026-12-26T10:03:00+08:00")

    let deal: Int
    let rebate: Int
    let instant: String

    var price: Int {
        deal + Self.coupon
    }

    var net: Int {
        deal - rebate
    }
}

@MainActor
final class QuoteFlow {
    typealias Network = WalletStubProtocol
    static let key = "tb:visual-milk"
    static let reloadedLink = "reloaded-link"
    static let reloadedRef = "ref-reloaded"
    static let reloadedTitle = "全脂纯牛奶 新包装"
    private static let productPath = "/v1/products/" + key

    let app: OrdersAppFixture
    let search: AppSearch
    private let clipboard: AppClipboard
    private let template: TradeObject

    var router: Router {
        app.routing.router
    }

    init(suite: String, defaults: UserDefaults) throws {
        var base = try ProductVisualCards.card("tb_coupon_range")
        base["rebate_basis"] = "normal"
        base["item_ref"] = "ref-original"
        template = base
        let fixture = OrdersAppFixture.make(
            suiteName: suite, defaults: defaults, configuration: WalletStubProtocol.configuration()
        )
        app = fixture
        let runner = fixture.runner
        let trade = AppTrade(
            network: fixture.network, config: fixture.config, privacy: fixture.privacy, routing: fixture.routing,
            login: fixture.login, credentialsReadable: { runner.credentialsReadable }, track: { _, _ in }
        )
        let searching = AppSearch(
            network: fixture.network, config: fixture.config, privacy: fixture.privacy, routing: fixture.routing,
            trade: trade, restorationDefaults: defaults, credentialsReadable: { runner.credentialsReadable }
        )
        search = searching
        let client = fixture.network.client
        let paste = AppClipboard(
            system: FakeSystemClipboard(), store: MemoryClipboardHashStore(), api: client,
            router: fixture.routing.router,
            deps: AppClipboard.Deps(
                privacy: { fixture.privacy.routerPrivacy }, privacyPrompting: { fixture.routing.showsPrivacyDialog },
                forceUpdate: { fixture.routing.mustShowForceUpdate }, configJson: { fixture.config.snapshotJson },
                guest: { !fixture.login.loggedIn }, sessionGeneration: { client.sessionGeneration },
                networkEpoch: { client.invalidationTicket }
            )
        )
        clipboard = paste
        searching.clipboard = paste
        serve(.original)
    }

    // MARK: - 网络应答

    func card(_ quote: QuoteSample, reloaded: Bool = false) -> TradeObject {
        var card = template
        card["price_fen"] = quote.price
        card["coupon_fen"] = QuoteSample.coupon
        card["final_price_fen"] = quote.deal
        card["rebate_min_fen"] = quote.rebate
        card["rebate_max_fen"] = quote.rebate
        card["est_net_price_fen"] = quote.net
        card["quoted_at"] = quote.instant
        if reloaded {
            card["link_id"] = Self.reloadedLink
            card["item_ref"] = Self.reloadedRef
            card["title"] = Self.reloadedTitle
        }
        return card
    }

    func envelope(_ object: TradeObject) -> Network.Reply {
        .envelope(code: 0, data: MeSamples.json(object), headers: [:])
    }

    /// 从现在起取商品返回这份报价。搜索结果固定为最初报价，open 一律等用例放行。
    func serve(_ quote: QuoteSample, reloaded: Bool = false) {
        install(product: envelope(card(quote, reloaded: reloaded)))
    }

    func holdProduct() {
        install(product: .hold)
    }

    private func install(product: Network.Reply) {
        let path = Self.productPath
        let results = envelope([
            "items": [card(.original)], "fallback_items": [TradeObject](), "has_more": false, "next_cursor": NSNull(),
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

    private var opens: [Network.Recorded] {
        Network.requests.filter { $0.method == "POST" && $0.path.hasSuffix("/open") }
    }

    func openRequest(_ number: Int) throws -> Network.Recorded {
        try XCTUnwrap(opens.dropFirst(number - 1).first, "缺少第 \(number) 次 open")
    }

    func held(open number: Int) async throws -> Int {
        await authResetWait {
            self.opens.dropFirst(number - 1).first.map { Network.heldIds.contains($0.id) } ?? false
        }
        let request = try openRequest(number)
        XCTAssertTrue(Network.heldIds.contains(request.id))
        return request.id
    }

    func heldProduct() async throws -> Int {
        func target() -> Int? {
            Network.requests.last {
                ($0.path.removingPercentEncoding ?? $0.path) == Self.productPath && Network.heldIds.contains($0.id)
            }?.id
        }
        await authResetWait { target() != nil }
        return try XCTUnwrap(target(), "改价后要重取整卡补齐")
    }

    /// 按契约只给券后价、返利和取价时间，不给券前价与券额。
    func release(open number: Int, with quote: QuoteSample) throws {
        let request = try openRequest(number)
        XCTAssertTrue(Network.heldIds.contains(request.id), "第 \(number) 次 open 应仍在途")
        Network.release(request.id, with: envelope([
            "attempt_id": "attempt-\(number)", "availability": "ok", "price_changed": true,
            "old_final_price_fen": QuoteSample.original.deal, "new_final_price_fen": quote.deal,
            "new_rebate_min_fen": quote.rebate, "new_rebate_max_fen": quote.rebate, "quoted_at": quote.instant,
            "jump": ["primary": ["type": "h5", "value": "https://example.invalid/item"], "fallbacks": [TradeObject]()],
        ]))
    }

    // MARK: - 页面与会话记录

    func listCard(_ page: SearchPageConfig) -> TradeObject {
        page.controller.snapshot.items.first { $0["product_key"] as? String == Self.key } ?? [:]
    }

    /// 拿最初的服务端卡套用会话记录，得到新打开的页面会显示的报价。
    func sharedCard() -> TradeObject? {
        clipboard.productUpdates()?.applyingQuote(to: card(.original))
    }

    func isComplete(_ card: TradeObject, _ quote: QuoteSample) -> Bool {
        card["quoted_at"] as? String == quote.instant && card["coupon_fen"] as? Int == QuoteSample.coupon
            && card["est_net_price_fen"] as? Int == quote.net
    }
}

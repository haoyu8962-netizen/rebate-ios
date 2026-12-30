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
import Session
import Trade
import XCTest

/// app-product-detail §1 和 app-search §6。每次通过真实路由新建 SearchController。
/// 服务端每次都返回同名的两件可买商品，排除只能来自当前会话的识别结果。
@MainActor
final class SearchSessionExclusionGuardTests: XCTestCase {
    private let key = "tb:visual-milk"
    private let sibling = "tb:other-milk"
    private let title = "全脂纯牛奶"
    private let link = "https://e.tb.cn/h.Demo01"
    private let searchPath = "/v1/products/search"
    private let parsePath = "/v1/inputs/parse"
    private typealias Network = WalletStubProtocol

    func testNoRebateDetailExcludesOriginalOnReopenedSearchButNotForAnotherAccount() async throws {
        let flow = try makeFlow()
        try await performDetailCorrection(flow)
        try await checkFreshPage(flow, query: "早餐奶", expected: [sibling])
        try flow.loginAgain(as: "user-b")
        try await checkFreshPage(flow, query: "早餐奶", expected: [key, sibling])
        XCTAssertEqual(Network.requests("GET", searchPath).count, 3)
        XCTAssertTrue(Network.requests("POST", parsePath).isEmpty)
        XCTAssertEqual(flow.clipboard.readCount, 0)
    }

    func testPastedNoRebateSurvivesNewSearchAndFiltersRecommendationsUntilSameAccountLogsInAgain() async throws {
        let flow = try makeFlow()
        let router = flow.router
        router.open(RouteRequest(route: "Search", from: .inApp))
        let destination = try XCTUnwrap(router.path.last)
        let page = flow.search.searchPage(destination)
        page.start()
        try XCTUnwrap(flow.clipboard.beginSearchPaste(page, id: destination.id))(link)
        XCTAssertTrue(page.submitInput())
        await flow.clipboard.waitForParse()
        let result = try XCTUnwrap(flow.clipboard.result)
        XCTAssertEqual(result.origin, destination.id.uuidString)
        XCTAssertTrue(Network.requests("GET", searchPath).isEmpty)
        flow.clipboard.searchByName(result.id, prefill: title)
        try await checkResults(page, query: title, expected: [sibling])
        page.onBack()
        XCTAssertTrue(router.path.isEmpty)

        try await checkFreshPage(flow, query: "早餐奶", expected: [sibling])
        try install(recommendationsOnly: true)
        try await checkFreshPage(flow, query: "附近的牛奶", expected: [sibling], recommendationsOnly: true)
        try flow.loginAgain(as: "user-a")
        try await checkFreshPage(flow, query: "附近的牛奶", expected: [key, sibling], recommendationsOnly: true)
        XCTAssertEqual(Network.requests("POST", parsePath).count, 1)
        XCTAssertEqual(Network.requests("GET", searchPath).count, 4)
        XCTAssertEqual(flow.clipboard.readCount, 1)
        XCTAssertFalse(flow.search.history.keywords.contains(link))
    }

    private func performDetailCorrection(_ flow: SessionFlow) async throws {
        let router = flow.router
        router.open(RouteRequest(
            route: "ProductDetail", values: ["platform": .string("taobao"), "product_key": .string(key)],
            from: .inApp
        ))
        let detail = try XCTUnwrap(router.path.last)
        XCTAssertEqual(detail.route, "ProductDetail")
        let product = flow.search.productPage(detail)
        product.controller.start()
        await waitUntil("需要先收到 getProduct 的无返利结论") {
            product.controller.inFlightCount == 0 && product.controller.snapshot.notice != nil
        }
        XCTAssertEqual(product.controller.snapshot.notice?.reason, .noRebate)
        product.onResearch()
        let destination = try XCTUnwrap(router.path.last)
        XCTAssertEqual(destination.route, "Search")
        XCTAssertEqual(destination.params["q"]?.stringValue, title)
        let page = flow.search.searchPage(destination)
        page.start()
        try await checkResults(page, query: title, expected: [sibling])
        page.onBack()
        XCTAssertEqual(router.path.last?.id, detail.id)
        product.onBack()
        XCTAssertTrue(router.path.isEmpty)
    }

    /// 不传商品键，不复用之前的控制器。推荐和正常命中必须遵循同一排除范围。
    private func checkFreshPage(_ flow: SessionFlow, query: String, expected: [String],
                                recommendationsOnly: Bool = false, file: StaticString = #filePath,
                                line: UInt = #line) async throws {
        let router = flow.router
        XCTAssertTrue(router.path.isEmpty, file: file, line: line)
        router.open(RouteRequest(
            route: "Search", values: ["q": .string(query), "platform": .string("taobao")], from: .inApp
        ))
        let destination = try XCTUnwrap(router.path.last, file: file, line: line)
        XCTAssertEqual(destination.route, "Search", file: file, line: line)
        XCTAssertNil(destination.params["product_key"], file: file, line: line)
        let page = flow.search.searchPage(destination)
        page.start()
        try await checkResults(page, query: query, expected: expected, recommendationsOnly: recommendationsOnly,
                               file: file, line: line)
        page.onBack()
        XCTAssertTrue(router.path.isEmpty, file: file, line: line)
    }

    private func checkResults(_ page: SearchPageConfig, query: String, expected: [String],
                              recommendationsOnly: Bool = false, file: StaticString = #filePath,
                              line: UInt = #line) async throws {
        await waitUntil("搜索必须完成本次真实查询", file: file, line: line) {
            page.controller.inFlightCount == 0 && page.controller.snapshot.keyword == query
                && page.controller.snapshot.shownSeq != nil
        }
        let result = page.controller.snapshot
        XCTAssertEqual(result.platform, "taobao", file: file, line: line)
        XCTAssertEqual(result.phase, recommendationsOnly ? .empty : .content, file: file, line: line)
        XCTAssertEqual(result.items.compactMap { $0["product_key"] as? String },
                       recommendationsOnly ? [] : expected, file: file, line: line)
        XCTAssertEqual(result.fallbackItems.compactMap { $0["product_key"] as? String },
                       recommendationsOnly ? expected : [], file: file, line: line)
        let request = try XCTUnwrap(Network.requests("GET", searchPath).last, file: file, line: line)
        let params = try XCTUnwrap(request.query.removingPercentEncoding, file: file, line: line)
        XCTAssertFalse(params.contains(key), file: file, line: line)
        XCTAssertFalse(params.contains(link), file: file, line: line)
    }

    private func makeFlow() throws -> SessionFlow {
        let suite = "SearchSessionExclusionGuardTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        Network.reset()
        let flow = SessionFlow(suite: suite, defaults: defaults)
        addTeardownBlock { @MainActor in
            flow.router.path.removeAll()
            Network.reset()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default
                .removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        }
        try install()
        return flow
    }

    private func install(recommendationsOnly: Bool = false) throws {
        var original = try ProductVisualCards.screenshotCard("tb_coupon_range")
        XCTAssertEqual(original["product_key"] as? String, key)
        original["title"] = title
        original["item_ref"] = "ref-new"
        original["rebate_basis"] = "normal"
        var blocked = original
        blocked["item_ref"] = "ref-old"
        blocked["rebate_basis"] = "no_rebate"
        blocked["rebate_min_fen"] = 0
        blocked["rebate_max_fen"] = 0
        blocked["est_net_price_fen"] = NSNull()
        blocked["cta"] = ["text_key": "btn.buy.no_rebate"]
        var other = original
        other["product_key"] = sibling
        other["item_ref"] = "ref-other"
        other["card_id"] = "other"
        other["link_id"] = "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5a72"
        let choices = [original, other]
        let row: [String: Any] = [
            "hit": ["platform": "taobao", "kind": "url", "raw": link], "card": blocked,
        ]
        let replies = try [
            "/v1/auth/login/sms": json([
                "user_id": "user-a", "is_new_user": false,
                "tokens": ["access_token": "at-test", "refresh_token": "rt-test", "session_scope": "full"],
            ]),
            "/v1/products/" + key: json(blocked),
            parsePath: json(["results": [row]]),
            searchPath: json([
                "items": recommendationsOnly ? [] : choices, "fallback_items": recommendationsOnly ? choices : [],
                "has_more": false, "next_cursor": NSNull(),
            ]),
        ]
        Network.install { request in
            let path = request.path.removingPercentEncoding ?? request.path
            return .envelope(code: 0, data: replies[path] ?? "{}", headers: [:])
        }
    }

    private func json(_ object: [String: Any]) throws -> String {
        try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: object), encoding: .utf8))
    }
}

@MainActor
private final class SessionFlow {
    let app: OrdersAppFixture
    let search: AppSearch
    let clipboard: AppClipboard
    var router: Router {
        app.routing.router
    }

    init(suite: String, defaults: UserDefaults) {
        let fixture = OrdersAppFixture.make(
            suiteName: suite, defaults: defaults, configuration: WalletStubProtocol.configuration()
        )
        app = fixture
        let runner = fixture.runner
        let trade = AppTrade(
            network: fixture.network, config: fixture.config, privacy: fixture.privacy, routing: fixture.routing,
            login: fixture.login, credentialsReadable: { runner.credentialsReadable }, track: { _, _ in }
        )
        search = AppSearch(
            network: fixture.network, config: fixture.config, privacy: fixture.privacy, routing: fixture.routing,
            trade: trade, restorationDefaults: defaults, credentialsReadable: { runner.credentialsReadable }
        )
        let client = fixture.network.client
        clipboard = AppClipboard(
            system: FakeSystemClipboard(), store: MemoryClipboardHashStore(), api: client,
            router: fixture.routing.router,
            deps: AppClipboard.Deps(
                privacy: { fixture.privacy.routerPrivacy }, privacyPrompting: { fixture.routing.showsPrivacyDialog },
                forceUpdate: { fixture.routing.mustShowForceUpdate }, configJson: { fixture.config.snapshotJson },
                guest: { !fixture.login.loggedIn }, sessionGeneration: { client.sessionGeneration },
                networkEpoch: { client.invalidationTicket }
            )
        )
        search.clipboard = clipboard
        clipboard.sceneActive()
    }

    func loginAgain(as account: String) throws {
        let previous = app.network.ownershipNow()
        XCTAssertEqual(previous.account, "user-a")
        app.network.client.signOut()
        try app.tokens.save(access: "at-next", refresh: "rt-next", scope: "full", account: account)
        app.login.host.sessionSynced()
        let next = app.network.ownershipNow()
        XCTAssertEqual(next.account, account)
        XCTAssertNotEqual(next, previous)
    }
}

extension SearchSessionExclusionGuardTests {
    /// 旧页面没有出栈或重建。真正走登录响应的会话换代，不能靠换一份存储里的令牌模拟。
    func testGuestSearchStillOnStackUsesCurrentLoginCorrectionsAndDropsThemOnAccountChange() async throws {
        let flow = try makeFlow()
        let client = flow.app.network.client
        client.signOut()
        flow.app.login.host.sessionSynced()
        let guest = flow.app.network.ownershipNow()
        XCTAssertNil(guest.account)
        let router = flow.router
        router.open(RouteRequest(
            route: "Search", values: ["q": .string(title), "platform": .string("taobao")], from: .inApp
        ))
        let original = try XCTUnwrap(router.path.last)
        XCTAssertEqual(original.route, "Search")
        let page = flow.search.searchPage(original)
        page.start()
        try await checkResults(page, query: title, expected: [key, sibling])

        let login = await client.send(ApiCall(operationId: "loginBySms", body: "{}"))
        guard case .success = login else { return XCTFail("本机登录响应没有建立新会话") }
        flow.app.login.phone.record(true, generation: client.sessionGeneration)
        flow.app.login.host.sessionSynced()
        XCTAssertNotEqual(guest.generation, client.sessionGeneration)
        XCTAssertEqual(flow.app.network.ownershipNow().account, "user-a")
        XCTAssertEqual(router.path.map(\.id), [original.id])
        page.onOpenProduct("taobao", key, nil)
        let detail = try XCTUnwrap(router.path.last)
        XCTAssertEqual(detail.route, "ProductDetail")
        let product = flow.search.productPage(detail)
        product.controller.start()
        await waitUntil("用户 A 已知该商品无返利") { product.controller.snapshot.notice != nil }
        XCTAssertEqual(product.controller.snapshot.notice?.reason, .noRebate)
        product.onBack()
        XCTAssertEqual(router.path.map(\.id), [original.id])
        page.input = "早餐奶"
        XCTAssertTrue(page.submitInput())
        try await checkResults(page, query: "早餐奶", expected: [sibling])

        try flow.loginAgain(as: "user-b")
        XCTAssertEqual(router.path.map(\.id), [original.id])
        page.input = "盒装牛奶"
        XCTAssertTrue(page.submitInput())
        try await checkResults(page, query: "盒装牛奶", expected: [key, sibling])
        XCTAssertEqual(Network.requests("GET", searchPath).count, 3)
        XCTAssertTrue(Network.requests("POST", parsePath).isEmpty)
    }

    /// T1 的降价和返利变动曾形成补丁。T2 是新的权威报价，T3 只更新取价时间。
    /// 一旦把 T3 时间贴回 T1 的旧值，当前详情和随后进来的种子都会错误地显示旧价。
    func testSamePriceRecheckAfterFresherServerQuoteCannotRevivePreviousPriceOrRebate() throws {
        let flow = try makeFlow()
        let changes = ProductSessionUpdates()
        func seeded(_ card: TradeObject) -> ProductDetailController {
            let controller = ProductDetailController(
                api: flow.app.network.client, platform: "taobao", productKey: key, itemRef: nil,
                productUpdates: changes, context: { [:] }
            )
            controller.startSeeded(card)
            return controller
        }

        let old = quote(price: 10000, rebate: 1000, instant: "2026-12-26T10:00:00+08:00")
        let first = seeded(old)
        first.updateProduct { card in
            CardPatch.bump(CardPatch.apply(card, [
                "availability": "ok", "price_changed": true, "new_final_price_fen": 9000,
                "new_rebate_min_fen": 900, "new_rebate_max_fen": 900, "quoted_at": "2026-12-26T10:01:00+08:00",
            ]))
        }
        let earlier = changes.applyingQuote(to: old)
        XCTAssertEqual(earlier["final_price_fen"] as? Int, 9000)
        XCTAssertEqual(earlier["rebate_max_fen"] as? Int, 900)
        first.leave()

        let newer = quote(price: 8000, rebate: 640, instant: "2026-12-26T10:02:00+08:00")
        let second = seeded(newer)
        defer { second.leave() }
        try checkNewOffer(second.snapshot.product)
        let latest = "2026-12-26T10:03:00+08:00"
        second.updateProduct { card in
            CardPatch.bump(CardPatch.apply(card, [
                "availability": "ok", "price_changed": false, "new_final_price_fen": 8000,
                "new_rebate_min_fen": 640, "new_rebate_max_fen": 640, "quoted_at": latest,
            ]))
        }
        try checkNewOffer(second.snapshot.product)
        XCTAssertEqual(second.snapshot.product?["quoted_at"] as? String, latest)
        try checkNewOffer(changes.applyingQuote(to: newer))
        let third = seeded(newer)
        defer { third.leave() }
        try checkNewOffer(third.snapshot.product)
    }

    private func quote(price: Int, rebate: Int, instant: String) -> TradeObject {
        var card = AuthResetRig.card
        card["product_key"] = key
        card["quoted_at"] = instant
        card["price_fen"] = price + 1000
        card["final_price_fen"] = price
        card["est_net_price_fen"] = price - rebate
        card["rebate_min_fen"] = rebate
        card["rebate_max_fen"] = rebate
        return card
    }

    private func checkNewOffer(_ source: TradeObject?, file: StaticString = #filePath, line: UInt = #line) throws {
        let card = try XCTUnwrap(source, file: file, line: line)
        XCTAssertEqual(card["final_price_fen"] as? Int, 8000, file: file, line: line)
        XCTAssertEqual(card["rebate_min_fen"] as? Int, 640, file: file, line: line)
        XCTAssertEqual(card["rebate_max_fen"] as? Int, 640, file: file, line: line)
        XCTAssertEqual(card["price_fen"] as? Int, 9000, file: file, line: line)
        XCTAssertEqual(card["coupon_fen"] as? Int, 1000, file: file, line: line)
        XCTAssertEqual(card["est_net_price_fen"] as? Int, 7360, file: file, line: line)
        XCTAssertFalse(CardPatch.pricePending(card), file: file, line: line)
    }
}

@testable import Couli
import Foundation
import ProductSearch
import Router
import Search
import Trade
import XCTest

/// [AC-S1-04] 真实恢复上次的查询和登录待办。区分初始化、翻页与用户主动换掉原结果列表。
@MainActor
final class SearchPurchaseQueryTests: MeTestCase {
    private struct Restored {
        let app: MeAppFixture
        let search: AppSearch
        let page: SearchPageConfig
    }

    private let path = "/v1/links/L1/open"
    private let searchPath = "/v1/products/search"

    private func mounted(_ app: MeAppFixture) -> AppSearch {
        let trade = AppTrade(
            network: app.network, config: app.config, privacy: app.routing.privacy, routing: app.routing,
            login: app.login, credentialsReadable: { true }, track: { _, _ in }
        )
        trade.overrides.mark("taobao", status: "on")
        return AppSearch(
            network: app.network, config: app.config, privacy: app.routing.privacy, routing: app.routing,
            trade: trade, restorationDefaults: defaults, credentialsReadable: { true }
        )
    }

    private func interruptOnMilkCard() async throws {
        let pending = UserDefaultsPendingBackend()
        let previous = pending.read()
        pending.delete()
        addTeardownBlock {
            let pending = UserDefaultsPendingBackend()
            if let previous {
                pending.write(previous)
            } else {
                pending.delete()
            }
        }
        script.ok("GET /v1/config", """
        {"kf":{},"features":{"search_status":{"taobao":"on","jd":"on","pdd":"off"},
          "platform_status":{"taobao":"on","jd":"on","pdd":"not_launched"}}}
        """)
        var card = try XCTUnwrap(DebugFakeSearch.first("taobao").first)
        card["link_id"] = "L1"
        script.ok("GET " + searchPath, DebugFakeSearch.json([
            "items": [card], "has_more": true, "next_cursor": "page2", "fallback_items": [],
        ] as TradeObject))
        script.fail("POST " + path, 10001)
        let app = make(account: nil)
        await app.loadConfig()
        let search = mounted(app)
        app.router.open(RouteRequest(
            route: "Search", values: ["q": .string("milk"), "platform": .string("taobao")], from: .inApp
        ))
        let page = search.searchPage(try XCTUnwrap(app.router.path.last))
        page.start()
        await waitUntil("没有加载牛奶卡") { page.controller.snapshot.phase == .content }
        page.onBuy(try XCTUnwrap(page.controller.snapshot.items.first))
        await waitUntil("购买没有进入登录页") { app.router.path.last?.route == PurchaseRoutes.login }
        XCTAssertTrue(search.restoration.sceneEnteredBackground())
        XCTAssertNotNil(page.purchaseController?.loginPurchaseMark(for: .search))
        XCTAssertEqual(requests("POST", path).count, 1)
        XCTAssertNil(requests("POST", path).first?.header("Authorization"))
        script.fail("POST " + path, 50305)
    }

    private func restoredMilkSearch() async throws -> Restored {
        try await interruptOnMilkCard()
        let app = make(account: nil)
        await app.loadConfig()
        let search = mounted(app)
        let page = search.searchPage(try XCTUnwrap(app.router.path.last))
        XCTAssertEqual(page.restored?.conditions.keyword, "milk")
        page.start()
        await waitUntil("冷启动没有重新加载原查询") { page.controller.snapshot.phase == .content }
        XCTAssertEqual(page.controller.snapshot.keyword, "milk")
        XCTAssertEqual(page.controller.snapshot.platform, "taobao")
        XCTAssertTrue(app.login.purchaseLogin)
        XCTAssertNotNil(page.purchaseController?.loginPurchaseMark(for: .search))
        return Restored(app: app, search: search, page: page)
    }

    private func login(_ source: Restored) throws {
        source.app.router.open(RouteRequest(route: PurchaseRoutes.login, from: .inApp))
        XCTAssertEqual(source.app.router.path.last?.route, PurchaseRoutes.login)
        try source.app.loginCompleted(as: "member")
        source.app.router.removeRoute(PurchaseRoutes.login)
        source.page.purchaseController?.resumeAfterLogin()
    }

    private func assertReplaced(_ source: Restored) async throws {
        XCTAssertFalse(source.app.login.purchaseLogin)
        try login(source)
        await quietWindow(0.2)
        XCTAssertEqual(requests("POST", path).count, 1)
        XCTAssertNil(source.page.purchaseController?.current)
        XCTAssertFalse(source.app.login.purchaseLogin)
    }

    /// 作为待核准的交互边界，只有被接受的新搜索才替换结果列表。
    func testAcceptedNewKeywordMustNotOpenPreviouslySelectedMilk() async throws {
        let source = try await restoredMilkSearch()
        let page = source.page
        page.input = "paper"
        script.ok("GET " + searchPath, DebugFakeSearch.json([
            "items": DebugFakeSearch.second("taobao"), "has_more": false, "next_cursor": NSNull(),
        ] as TradeObject))
        XCTAssertTrue(page.controller.submit(page.input))
        await waitUntil("新关键词未生效") {
            page.controller.snapshot.phase == .content && page.controller.snapshot.keyword == "paper"
        }
        XCTAssertEqual(page.controller.snapshot.items.first?["product_key"] as? String, "tb:paper")
        try await assertReplaced(source)
    }

    func testUserSwitchToAnotherPlatformCannotOpenOldPlatformProduct() async throws {
        let source = try await restoredMilkSearch()
        let controller = source.page.controller
        script.ok("GET " + searchPath, DebugFakeSearch.json([
            "items": DebugFakeSearch.first("jd"), "has_more": false, "next_cursor": NSNull(),
        ] as TradeObject))
        XCTAssertTrue(controller.selectTab("jd"))
        await waitUntil("新平台未生效") { controller.snapshot.phase == .content && controller.snapshot.platform == "jd" }
        try await assertReplaced(source)
    }

    func testInitialRestorationInvalidSubmissionsAndPagingStillAllowOriginalPurchase() async throws {
        let source = try await restoredMilkSearch()
        let controller = source.page.controller
        let round = controller.snapshot.queryRound
        XCTAssertFalse(controller.submit("   "))
        XCTAssertFalse(controller.selectTab("taobao"))
        XCTAssertFalse(controller.selectTab("unknown"))
        XCTAssertEqual(controller.snapshot.keyword, "milk")
        XCTAssertTrue(source.app.login.purchaseLogin)
        script.ok("GET " + searchPath, DebugFakeSearch.json([
            "items": DebugFakeSearch.second("taobao"), "has_more": false, "next_cursor": NSNull(),
        ] as TradeObject))
        XCTAssertTrue(controller.loadMore())
        await waitUntil("第二页没有追加") { controller.snapshot.items.count > 1 && controller.snapshot.endReached }
        XCTAssertEqual(controller.snapshot.queryRound, round)
        XCTAssertEqual(controller.snapshot.items.first?["link_id"] as? String, "L1")
        XCTAssertNotNil(source.page.purchaseController?.loginPurchaseMark(for: .search))
        try login(source)
        await waitUntil("登录后未继续原购买") { self.requests("POST", self.path).count > 1 }
        await settle()
        let records = requests("POST", path)
        XCTAssertEqual(records.count, 2)
        XCTAssertNotNil(records.last?.header("Authorization"))
        XCTAssertEqual(records.last?.header("Idempotency-Key"), records.first?.header("Idempotency-Key"))
        XCTAssertNil(UserDefaultsPendingBackend().read())
    }
}

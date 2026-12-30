@testable import Couli
import Foundation
import ProductSearch
import Router
import Search
import Trade
import XCTest

/// [AC-S1-176] 规划 03 §4.5。用真实搜索页、路由和授权复查区分用户离开与场景进入后台。
@MainActor
final class SearchPddDepartureTests: MeTestCase {
    private let searchPath = "/v1/products/search"
    private let openPath = "/v1/links/L1/open"
    private let bindingsPath = "/v1/unions/bindings"

    private struct Waiting {
        let app: MeAppFixture
        let search: AppSearch
        let trade: AppTrade
        let page: SearchPageConfig
        let purchase: OpenPurchaseController
        let source: UUID
        let query: Int

        func answerActive() {
            WalletStubProtocol.release(query, with: .envelope(
                code: 0, data: #"{"items":[{"platform":"pdd","status":"active"}]}"#, headers: [:]
            ))
        }
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        let backend = UserDefaultsPendingBackend()
        let prior = backend.read()
        backend.delete()
        addTeardownBlock {
            let backend = UserDefaultsPendingBackend()
            if let prior {
                backend.write(prior)
            } else {
                backend.delete()
            }
        }
        script.ok("GET /v1/config", """
        {"kf":{},"features":{"search_status":{"taobao":"on","jd":"on","pdd":"on"},
          "platform_status":{"taobao":"on","jd":"on","pdd":"on"}}}
        """)
        script.on("GET " + bindingsPath, .hold)
        // 无 scheme 的文字即使被意外执行也无法打开应用。授权后的第二次 open 只返回本地错误。
        script.on("POST " + openPath, .envelope(code: 30111, data: """
        {"auth_jump":{"primary":{"type":"scheme","value":"sample-without-a-scheme"},
          "fallbacks":[],"expire_at":"2099-01-01T00:00:00Z"}}
        """, headers: [:]), .envelope(code: 50305, data: "{}", headers: [:]))
    }

    private func results(_ cards: [TradeObject]) {
        script.ok("GET " + searchPath, DebugFakeSearch.json([
            "items": cards, "has_more": false, "next_cursor": NSNull(), "fallback_items": [],
        ] as TradeObject))
    }

    private func waitingForBindings() async throws -> Waiting {
        var card = try XCTUnwrap(DebugFakeSearch.first("pdd").first)
        card["link_id"] = "L1"
        results([card])
        let app = make()
        await app.loadConfig()
        let trade = AppTrade(
            network: app.network, config: app.config, privacy: app.routing.privacy, routing: app.routing,
            login: app.login, credentialsReadable: { true }, track: { _, _ in }
        )
        trade.overrides.mark("pdd", status: "on")
        let search = AppSearch(
            network: app.network, config: app.config, privacy: app.routing.privacy, routing: app.routing,
            trade: trade, restorationDefaults: defaults, credentialsReadable: { true }
        )
        app.router.open(RouteRequest(
            route: "Search", values: ["q": .string("milk"), "platform": .string("pdd")], from: .inApp
        ))
        let source = try XCTUnwrap(app.router.path.last)
        XCTAssertEqual(source.route, "Search")
        let page = search.searchPage(source)
        let purchase = try XCTUnwrap(page.purchaseController)
        page.start()
        await waitUntil("没有加载拼多多结果") { page.controller.snapshot.phase == .content }
        XCTAssertEqual(page.controller.snapshot.platform, "pdd")
        let item = try XCTUnwrap(page.controller.snapshot.items.first)
        XCTAssertEqual(item["product_key"] as? String, "pdd:milk")
        page.onBuy(item)
        await waitUntil("没有进入拼多多授权") { purchase.state.dialog == .authSheet(platform: "pdd", busy: false) }
        XCTAssertEqual(purchase.pendingAuthCode, 30111)
        // 同一主线程回合退到后台，执行器在触达系统端口前停止。回来仍由真实前台回调发起复查。
        purchase.authorize(try XCTUnwrap(purchase.state.dialogTicket))
        trade.sceneChanged(active: false)
        await waitUntil("授权会话未进入等待回流状态") { purchase.state.dialog == nil }
        XCTAssertTrue(requests("GET", bindingsPath).isEmpty)
        trade.sceneChanged(active: true)
        let query = try await heldQuery()
        XCTAssertEqual(requests("POST", openPath).count, 1)
        XCTAssertEqual(trade.pending.peek()?["link_id"] as? String, "L1")
        return Waiting(app: app, search: search, trade: trade, page: page, purchase: purchase,
                       source: source.id, query: query)
    }

    private func heldQuery() async throws -> Int {
        await waitUntil("没有挂起授权状态复查") {
            self.requests("GET", self.bindingsPath).contains { WalletStubProtocol.heldIds.contains($0.id) }
        }
        let request = try XCTUnwrap(requests("GET", bindingsPath).first)
        XCTAssertNotNil(request.header("Authorization"))
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(request.id))
        return request.id
    }

    private func assertNoReplay(_ source: Waiting) async {
        XCTAssertEqual(source.app.router.path.last?.id, source.source)
        XCTAssertTrue(source.trade.isPageVisible(source.source))
        source.trade.sceneChanged(active: false)
        source.trade.sceneChanged(active: true)
        await quietWindow(0.2)
        XCTAssertNil(source.trade.pending.peek(), "用户已主动离开，旧授权待办必须失效")
        XCTAssertEqual(requests("GET", bindingsPath).count, 1)
        XCTAssertEqual(requests("POST", openPath).count, 1, "不能自动购买上次点击的商品")
        XCTAssertTrue(source.app.login.loggedIn)
    }

    func testActiveReplyWhileAnotherProductIsOpenCannotBuyWhenReturningToSearch() async throws {
        let source = try await waitingForBindings()
        source.page.onOpenProduct("pdd", "pdd:paper", "debug-ref-pdd:paper")
        let router = source.app.router
        XCTAssertEqual(router.path.compactMap(\.route), ["Search", "ProductDetail"])
        XCTAssertEqual(router.path.last?.params["product_key"]?.stringValue, "pdd:paper")
        XCTAssertFalse(source.trade.isPageVisible(source.source))
        source.answerActive()
        await quietWindow(0.2)
        XCTAssertEqual(requests("POST", openPath).count, 1)
        router.removeRoute("ProductDetail")
        await assertNoReplay(source)
    }

    func testAcceptedKeywordDuringBindingCheckCannotBuyOldResult() async throws {
        let source = try await waitingForBindings()
        let controller = source.page.controller
        results(DebugFakeSearch.second("pdd"))
        source.page.input = "paper"
        XCTAssertTrue(controller.submit(source.page.input))
        await waitUntil("新搜索未生效") {
            controller.snapshot.phase == .content && controller.snapshot.keyword == "paper"
        }
        XCTAssertEqual(controller.snapshot.items.first?["product_key"] as? String, "pdd:paper")
        source.answerActive()
        await assertNoReplay(source)
    }

    func testPlatformChangeDuringBindingCheckCannotBuyOldResult() async throws {
        let source = try await waitingForBindings()
        let controller = source.page.controller
        results(DebugFakeSearch.first("jd"))
        XCTAssertTrue(controller.selectTab("jd"))
        await waitUntil("京东结果未显示") {
            controller.snapshot.phase == .content && controller.snapshot.platform == "jd"
        }
        XCTAssertEqual(controller.snapshot.items.first?["product_key"] as? String, "jd:milk")
        source.answerActive()
        await assertNoReplay(source)
    }

    func testBackgroundAloneDefersThenReopensExactlyOnceWithANewKey() async throws {
        let source = try await waitingForBindings()
        source.trade.sceneChanged(active: false)
        source.answerActive()
        await waitUntil("没有收完授权结果") { source.purchase.pendingAuthCode == nil }
        XCTAssertEqual(requests("POST", openPath).count, 1)
        XCTAssertEqual(source.app.router.path.last?.id, source.source)
        source.trade.sceneChanged(active: true)
        await waitUntil("回前台没有继续购买") { self.requests("POST", self.openPath).count > 1 }
        await settle()
        source.trade.sceneChanged(active: false)
        source.trade.sceneChanged(active: true)
        await quietWindow(0.2)
        let sent = requests("POST", openPath)
        XCTAssertEqual(sent.count, 2)
        let first = try XCTUnwrap(sent.first)
        let last = try XCTUnwrap(sent.last)
        XCTAssertNotEqual(try XCTUnwrap(first.header("Idempotency-Key")),
                          try XCTUnwrap(last.header("Idempotency-Key")))
        XCTAssertNotNil(first.header("Authorization"))
        XCTAssertEqual(first.header("Authorization"), last.header("Authorization"))
        XCTAssertEqual(first.body, last.body)
        XCTAssertNil(source.trade.pending.peek())
        XCTAssertEqual(requests("GET", bindingsPath).count, 1)
    }
}

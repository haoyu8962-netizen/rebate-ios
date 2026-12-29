@testable import Couli
import Foundation
import ProductSearch
import Router
import Search
import Trade
import XCTest

/// 规划 03 §4.5。购买超时仍属同一次点击，离开发起页或换掉结果列表后必须释放跨页互斥。
/// 真实路由与执行器，HTTP 只走 WalletStubProtocol。断连与 8 秒无响应进入同一个超时状态，不必真等。
@MainActor
final class PurchaseTimeoutDepartureTests: SearchPurchaseLoginCase {
    private struct Stalled {
        let app: MeAppFixture
        let search: AppSearch
        let page: SearchPageConfig
        let purchase: OpenPurchaseController
        let ticket: Int
        let key: String
    }

    private let otherPath = "/v1/links/L2/open"
    private let searchPath = "/v1/products/search"

    private var tea: TradeObject {
        [
            "product_key": "tb:tea", "platform": "taobao", "availability": "ok", "link_id": "L2",
            "rebate_basis": "normal", "price_fen": 5600, "coupon_fen": 1000, "final_price_fen": 4600,
            "rebate_min_fen": 120, "rebate_max_fen": 120,
        ]
    }

    private func respond(with item: TradeObject?, link: String) throws {
        var card = try XCTUnwrap(item)
        card["link_id"] = link
        script.ok("GET " + searchPath, DebugFakeSearch.json([
            "items": [card], "has_more": false, "next_cursor": NSNull(), "fallback_items": [],
        ] as TradeObject))
    }

    /// 已登录用户在搜索页购买牛奶，传输失败后停在超时条。
    private func stalled() async throws -> Stalled {
        script.ok("GET /v1/config", """
        {"kf":{},"features":{"search_status":{"taobao":"on","jd":"on","pdd":"off"},
          "platform_status":{"taobao":"on","jd":"on","pdd":"not_launched"}}}
        """)
        try respond(with: DebugFakeSearch.first("taobao").first, link: "L1")
        script.on("POST " + path, .disconnect)
        script.fail("POST " + otherPath, 50305)
        let app = make()
        await app.loadConfig()
        let search = mounted(app)
        app.router.open(RouteRequest(
            route: "Search", values: ["q": .string("milk"), "platform": .string("taobao")], from: .inApp
        ))
        let page = search.searchPage(try XCTUnwrap(app.router.path.last))
        page.start()
        await waitUntil("没有加载牛奶卡") { page.controller.snapshot.phase == .content }
        let purchase = try XCTUnwrap(page.purchaseController)
        page.onBuy(try XCTUnwrap(page.controller.snapshot.items.first))
        await waitUntil("断连后没有进入超时") { purchase.state.phase == .timeout }
        XCTAssertEqual(requests("POST", path).count, 1)
        XCTAssertEqual(search.trade?.transactionBusy, true, "留在原页时超时仍属进行中的购买")
        return Stalled(
            app: app, search: search, page: page, purchase: purchase,
            ticket: try XCTUnwrap(purchase.state.loadingTicket),
            key: try XCTUnwrap(requests("POST", path).first?.header("Idempotency-Key"))
        )
    }

    /// 新商品用新键发出一次，随后旧超时条的回调不能再重放旧商品。
    private func assertOnlyNewPurchase(_ source: Stalled) async throws {
        await waitUntil("新商品仍被旧超时阻塞") { self.requests("POST", self.otherPath).count == 1 }
        let key = try XCTUnwrap(requests("POST", otherPath).first?.header("Idempotency-Key"))
        XCTAssertNotEqual(key, source.key)
        source.purchase.retryAfterTimeout(source.ticket)
        await quietWindow(0.2)
        XCTAssertEqual(requests("POST", path).count, 1, "旧重试不得再发送")
        XCTAssertEqual(requests("POST", otherPath).count, 1)
    }

    private func buyAfterReplacing(
        _ source: Stalled, platform: String, change: @MainActor (SearchController) -> Bool
    ) async throws {
        let controller = source.page.controller
        try respond(with: DebugFakeSearch.second(platform).first, link: "L2")
        XCTAssertTrue(change(controller))
        await waitUntil("新结果未生效") {
            controller.snapshot.phase == .content && controller.snapshot.items.first?["link_id"] as? String == "L2"
        }
        XCTAssertEqual(controller.snapshot.platform, platform)
        XCTAssertNotEqual(source.purchase.state.phase, .timeout, "旧商品的超时条不能留在新结果上")
        source.page.onBuy(try XCTUnwrap(controller.snapshot.items.first))
        try await assertOnlyNewPurchase(source)
    }

    func testOpeningAnotherDetailReleasesTimedOutPurchase() async throws {
        let source = try await stalled()
        source.page.onOpenProduct("taobao", "tb:tea", nil)
        XCTAssertEqual(source.app.router.path.compactMap(\.route), ["Search", "ProductDetail"])
        let detail = source.search.productPage(try XCTUnwrap(source.app.router.path.last))
        defer { withExtendedLifetime(detail) {} }
        detail.onBuyIntent(tea)
        try await assertOnlyNewPurchase(source)
    }

    func testNewKeywordReleasesTimedOutPurchase() async throws {
        let source = try await stalled()
        try await buyAfterReplacing(source, platform: "taobao") { $0.submit("paper") }
    }

    func testSwitchingPlatformReleasesTimedOutPurchase() async throws {
        let source = try await stalled()
        try await buyAfterReplacing(source, platform: "jd") { $0.selectTab("jd") }
    }

    /// 防止修过头的保护用例，旧实现也应通过。没有离开时不释放互斥，重试沿用原请求与原键。
    func testStayingOnPageOnlyRetriesOriginalPurchaseWithSameKey() async throws {
        let source = try await stalled()
        source.page.onBuy(tea)
        await quietWindow(0.2)
        XCTAssertTrue(requests("POST", otherPath).isEmpty)
        XCTAssertEqual(source.purchase.state.phase, .timeout)

        script.fail("POST " + path, 50305)
        source.purchase.retryAfterTimeout(source.ticket)
        await waitUntil("重试没有发出") { self.requests("POST", self.path).count > 1 }
        await waitUntil("重试没有结束") { source.purchase.state.phase == .idle }
        let records = requests("POST", path)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.last?.header("Idempotency-Key"), source.key)
        XCTAssertEqual(records.last?.body, records.first?.body)
    }

    func testRetryIsDeadAfterCoveringOrLeavingSearch() async throws {
        let source = try await stalled()
        let router = source.app.router
        router.open(RouteRequest(route: "Help", from: .inApp))
        XCTAssertEqual(router.path.compactMap(\.route), ["Search", "Help"])
        router.removeRoute("Help")
        XCTAssertEqual(router.path.compactMap(\.route), ["Search"])
        source.purchase.retryAfterTimeout(source.ticket)
        await quietWindow(0.2)
        XCTAssertEqual(requests("POST", path).count, 1, "返回后旧重试不得复活")
        XCTAssertNotEqual(source.purchase.state.phase, .timeout)

        // 回来再点是新的一次点击，用新键。再次超时后真正出栈，重试同样无效。
        source.page.onBuy(try XCTUnwrap(source.page.controller.snapshot.items.first))
        await waitUntil("返回后不能重新购买") { self.requests("POST", self.path).count == 2 }
        await waitUntil("第二次断连后没有进入超时") { source.purchase.state.phase == .timeout }
        XCTAssertNotEqual(requests("POST", path).last?.header("Idempotency-Key"), source.key)
        let ticket = try XCTUnwrap(source.purchase.state.loadingTicket)
        router.path.removeLast()
        XCTAssertTrue(source.purchase.isLeft)
        XCTAssertEqual(source.search.trade?.transactionBusy, false)
        source.purchase.retryAfterTimeout(ticket)
        await quietWindow(0.2)
        XCTAssertEqual(requests("POST", path).count, 2, "出栈后旧重试不得发送")
    }
}

@testable import Couli
import Foundation
import Router
import Trade
import XCTest

/// 新的路由器、配置、会话、页面和执行器共享同一份本机持久化。所有 HTTP 请求由 URLProtocol 的固定样例接管。
@MainActor
final class SearchLoginRecoveryTests: MeTestCase {
    private let path = "/v1/links/L1/open"
    private var original: String?
    private let backend = UserDefaultsPendingBackend()

    override func setUpWithError() throws {
        try super.setUpWithError()
        original = backend.read()
        backend.delete()
        script.fail("POST " + path, 10001)
    }

    override func tearDown() {
        if let original {
            backend.write(original)
        } else {
            backend.delete()
        }
        super.tearDown()
    }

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

    private let card: TradeObject = [
        "product_key": "tb:milk", "platform": "taobao", "availability": "ok", "link_id": "L1",
        "rebate_basis": "normal", "price_fen": 5600, "coupon_fen": 1000, "final_price_fen": 4600,
        "rebate_min_fen": 120, "rebate_max_fen": 120, "title": "not-saved-title",
        "item_ref": "not-saved-ref", "share_url": "https://example.test/not-saved-url",
    ]

    private func interrupted(detail: Bool) async throws {
        let app = make(account: nil)
        await app.loadConfig()
        let search = mounted(app)
        app.router.open(RouteRequest(route: "Search", from: .inApp))
        if detail {
            app.router.open(RouteRequest(
                route: "ProductDetail", values: ["platform": .string("taobao"), "product_key": .string("tb:milk")],
                from: .inApp
            ))
        }
        let source = try XCTUnwrap(app.router.path.last)
        let purchase: OpenPurchaseController
        if detail {
            let page = search.productPage(source)
            purchase = try XCTUnwrap(page.purchase)
            page.onBuyIntent(card)
        } else {
            let page = search.searchPage(source)
            purchase = try XCTUnwrap(page.purchaseController)
            page.onBuy(card)
        }
        await waitUntil("未停在登录步骤") { app.router.path.last?.route == PurchaseRoutes.login }
        XCTAssertEqual(requests("POST", path).count, 1)
        XCTAssertFalse(purchase.isLeft)
        XCTAssertTrue(search.restoration.sceneEnteredBackground())
        let pending = try XCTUnwrap(backend.read())
        XCTAssertFalse(pending.contains("not-saved"))
        let saved = try XCTUnwrap(defaults.data(forKey: SearchRouteRestoration.dataKey))
        XCTAssertNotNil(try JSONDecoder().decode(SearchRouteRestoration.Saved.self, from: saved).loginPurchase)
        XCTAssertFalse(try XCTUnwrap(String(bytes: saved, encoding: .utf8)).contains("idempotency_key"))
        script.fail("POST " + path, 50305)
    }

    private func assertSingleReplay() async throws {
        await waitUntil("未按原链接恢复请求") { self.requests("POST", self.path).count > 1 }
        let records = requests("POST", path)
        let first = try XCTUnwrap(records.first)
        let last = try XCTUnwrap(records.last)
        XCTAssertEqual(records.count, 2)
        XCTAssertNil(first.header("Authorization"))
        XCTAssertNotNil(last.header("Authorization"))
        XCTAssertNotNil(first.header("Idempotency-Key"))
        XCTAssertEqual(last.header("Idempotency-Key"), first.header("Idempotency-Key"))
        XCTAssertEqual(last.body, first.body)
        XCTAssertNil(backend.read())
    }

    func testRestoredProductReplaysOnlyAfterForegroundAndFreshConfig() async throws {
        try await interrupted(detail: true)
        let app = make()
        let search = mounted(app)
        search.trade?.sceneChanged(active: false)
        XCTAssertEqual(app.router.path.compactMap(\.route), ["Search", "ProductDetail"])
        let page = search.productPage(try XCTUnwrap(app.router.path.last))
        await app.loadConfig()
        XCTAssertEqual(requests("POST", path).count, 1)
        search.trade?.sceneChanged(active: true)
        page.purchase?.resumeAfterLogin()
        try await assertSingleReplay()
    }

    func testRestoredSearchWaitsForConfigAndDoesNotReissueAtNextLaunch() async throws {
        try await interrupted(detail: false)
        let app = make()
        let search = mounted(app)
        let page = search.searchPage(try XCTUnwrap(app.router.path.last))
        await app.loadConfig()
        try await assertSingleReplay()
        page.purchaseController?.resumeAfterLogin()
        XCTAssertTrue(search.restoration.sceneEnteredBackground())
        let next = make()
        let restored = mounted(next)
        let again = restored.searchPage(try XCTUnwrap(next.router.path.last))
        await next.loadConfig()
        again.purchaseController?.resumeAfterLogin()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(requests("POST", path).count, 2)
    }

    func testRestoredGuestWaitsAndLeavingThePageDropsOnlyTheOriginal() async throws {
        try await interrupted(detail: true)
        let app = make(account: nil)
        let search = mounted(app)
        let page = search.productPage(try XCTUnwrap(app.router.path.last))
        await app.loadConfig()
        page.purchase?.resumeAfterLogin()
        XCTAssertNotNil(backend.read())
        XCTAssertEqual(requests("POST", path).count, 1)
        app.router.path.removeLast()
        await waitUntil("页面未释放") { page.purchase?.isLeft == true }
        XCTAssertNil(backend.read())
        XCTAssertEqual(requests("POST", path).count, 1)
    }

    func testSecondProcessCannotOpenAnotherSessionsPendingWhileWaitingForConfig() async throws {
        try await interrupted(detail: false)
        let first = make(account: "member-a")
        let search = mounted(first)
        search.trade?.sceneChanged(active: false)
        let screen = search.searchPage(try XCTUnwrap(first.router.path.last))
        XCTAssertNotNil(screen.purchaseController)
        XCTAssertTrue(search.restoration.sceneEnteredBackground())
        XCTAssertNotNil(backend.read())
        let second = make(account: "member-b")
        let replacement = mounted(second)
        let page = replacement.searchPage(try XCTUnwrap(second.router.path.last))
        await second.loadConfig()
        page.purchaseController?.resumeAfterLogin()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(requests("POST", path).count, 1)
        XCTAssertNil(backend.read())
    }

    func testReturningFromCancelledLoginStopsRecoveryEvenIfAnotherLoginSucceedsLater() async throws {
        try await interrupted(detail: false)
        let app = make(account: nil)
        let search = mounted(app)
        let page = search.searchPage(try XCTUnwrap(app.router.path.last))
        await app.loadConfig()
        app.router.path.append(RouteDestination(route: PurchaseRoutes.login))
        XCTAssertNotNil(backend.read())
        app.router.removeRoute(PurchaseRoutes.login)
        XCTAssertNil(backend.read())
        try app.loginCompleted(as: "user-after-cancel")
        page.purchaseController?.resumeAfterLogin()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(requests("POST", path).count, 1)
    }

    func testNewLoginAfterRestartResumesOnlyAfterSuccessfulLoginAndReturn() async throws {
        try await interrupted(detail: true)
        let app = make(account: nil)
        let search = mounted(app)
        let page = search.productPage(try XCTUnwrap(app.router.path.last))
        await app.loadConfig()
        app.router.path.append(RouteDestination(route: PurchaseRoutes.login))
        app.router.path.append(RouteDestination(route: "Agreement"))
        search.trade?.sceneChanged(active: false)
        search.trade?.sceneChanged(active: true)
        app.router.removeRoute("Agreement")
        XCTAssertNotNil(backend.read())
        try app.loginCompleted(as: "user-after-restart")
        app.router.removeRoute(PurchaseRoutes.login)
        try await assertSingleReplay()
        XCTAssertFalse(try XCTUnwrap(page.purchase).isLeft)
    }

    func testInterruptedStackDoesNotGiveOuterSearchADeepPagesPurchase() async throws {
        try await interrupted(detail: false)
        let app = make(account: nil)
        let search = mounted(app)
        let last = try XCTUnwrap(app.router.path.last)
        let page = search.searchPage(last)
        let outer = RouteDestination(route: "Search")
        let middle = RouteDestination(route: "Settings")
        app.router.path = [outer, middle, last, RouteDestination(route: PurchaseRoutes.login)]
        XCTAssertNotNil(page.purchaseController)
        XCTAssertTrue(search.restoration.sceneEnteredBackground())
        let data = try XCTUnwrap(defaults.data(forKey: SearchRouteRestoration.dataKey))
        let saved = try JSONDecoder().decode(SearchRouteRestoration.Saved.self, from: data)
        XCTAssertEqual(saved.entries.count, 1)
        XCTAssertNil(saved.loginPurchase)
    }
}

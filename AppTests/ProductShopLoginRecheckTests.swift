@testable import Couli
import CouliNetwork
import Foundation
import Login
import OrderCore
import Orders
import Product
import ProductSearch
import Router
import Trade
import Update
import XCTest

/// [AC-S1-187] BR-PRICE-21、03 §4.4。详情进店使用原生详情的可见性判断，不替换 shopCurrent。
@MainActor
final class ProductShopLoginRecheckTests: SearchPurchaseLoginCase {
    private struct ShopLogin {
        let app: MeAppFixture
        let search: AppSearch
        let orders: AppOrders?
        let checker: StubUpdateChecker
        let destination: RouteDestination
        let page: ProductPageConfig
        let key: String
    }

    private let shopPath = "/v1/products/tb:milk/shop/open"

    private var opens: [WalletStubProtocol.Recorded] {
        WalletStubProtocol.requests.filter { $0.method == "POST" && $0.path.hasSuffix("/open") }
    }

    private func connectOrders(_ app: MeAppFixture, search: AppSearch) -> AppOrders {
        let cache = OrderCacheStore(
            root: MeAppFixture.localDirectory(suiteName).appendingPathComponent("orders"),
            legacyPageStateDefaults: defaults
        )
        let orders = AppOrders(
            network: app.network, config: app.config, routing: app.routing, login: app.login,
            cleaner: OrderCacheCleaner(store: cache), defaults: defaults, credentialsReadable: { true }
        )
        orders.connect(search: search)
        return orders
    }

    private func guestAtShopLogin(withOrders: Bool = true) async throws -> ShopLogin {
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let app = make(account: nil, update: checker)
        await app.loadConfig()
        let search = mounted(app)
        let orders = withOrders ? connectOrders(app, search: search) : nil
        script.fail("POST " + shopPath, 50305)
        app.router.open(RouteRequest(
            route: "ProductDetail", values: ["platform": .string("taobao"), "product_key": .string("tb:milk")],
            from: .inApp
        ))
        let destination = try XCTUnwrap(app.router.path.last)
        XCTAssertEqual(destination.route, "ProductDetail")
        let page = search.productPage(destination)
        page.controller.startSeeded([
            "product_key": "tb:milk", "platform": "taobao", "availability": "ok", "link_id": "L1",
            "item_ref": "ref-milk", "shop_name": "Milk shop", "shop_entry": true,
            "rebate_basis": "normal", "price_fen": 5600, "coupon_fen": 1000, "final_price_fen": 4600,
            "rebate_min_fen": 120, "rebate_max_fen": 120,
        ])
        let product = try XCTUnwrap(page.controller.snapshot.product)
        let entry = try XCTUnwrap(ProductShop(product)?.entry)
        let purchase = try XCTUnwrap(page.purchase)
        let trade = try XCTUnwrap(search.trade)
        XCTAssertTrue(trade.canBeginOnPage(destination.id))
        XCTAssertEqual(purchase.shopCurrent?(entry), true)
        if let orders {
            XCTAssertNotNil(page.pendingTrack)
            XCTAssertNotNil(orders.pendingService(destination.id))
            XCTAssertNotNil(orders.jumpOrigin(destination.id))
        }
        purchase.enterShop(entry)
        XCTAssertEqual(app.router.path.compactMap(\.route), ["ProductDetail", "Login"])
        XCTAssertFalse(trade.canBeginOnPage(destination.id))
        XCTAssertTrue(app.login.purchaseLogin)
        let pending = try XCTUnwrap(app.router.pendingAction(PurchasePendingKeys.action))
        XCTAssertEqual(pending["product_key"] as? String, "tb:milk")
        XCTAssertNil(pending["link_id"])
        XCTAssertTrue(opens.isEmpty)
        return try ShopLogin(
            app: app, search: search, orders: orders, checker: checker, destination: destination,
            page: page, key: XCTUnwrap(pending["idempotency_key"] as? String)
        )
    }

    private func assertWaiting(_ login: ShopLogin) {
        let record = login.app.router.pendingAction(PurchasePendingKeys.action)
        XCTAssertEqual(record?["idempotency_key"] as? String, login.key)
        XCTAssertTrue(opens.isEmpty)
    }

    private func beginRecheck(_ login: ShopLogin) {
        let app = login.app
        XCTAssertEqual(app.routing.guardState.update, .ok)
        let interval = Int64(UpdateGate.defaultRecheckIntervalSec + 1) * 1000
        app.update.gate.apply(result: UpdateFixtures.ok, now: app.update.clock() - interval)
        login.checker.outcome = nil
        login.search.trade?.sceneChanged(active: false)
        app.routing.sceneEnteredBackground()
        app.routing.sceneBecameActive()
        login.search.trade?.sceneChanged(active: true)
        XCTAssertEqual(login.checker.calls, 2)
        XCTAssertEqual(app.routing.guardState.update, .checking)
        XCTAssertEqual(app.router.path.last?.route, RoutePolicy.login)
        assertWaiting(login)
    }

    private func recheckBeforeLogin(_ login: ShopLogin) {
        beginRecheck(login)
        login.checker.deliver(.success(UpdateFixtures.ok))
        XCTAssertEqual(login.app.routing.guardState.update, .ok)
        XCTAssertEqual(login.app.router.path.last?.route, RoutePolicy.login)
        assertWaiting(login)
    }

    private func signInBySMS(_ login: ShopLogin) async {
        let app = login.app
        XCTAssertEqual(app.router.path.last?.route, RoutePolicy.login)
        let result = await app.login.service.login(
            phone: "13800138000", code: "123456", consentAtMillis: 100, invite: "", restricted: false
        )
        XCTAssertEqual(result.stateRaw, LoginOutcome.loggedIn)
        XCTAssertEqual(app.login.account, "member")
        XCTAssertEqual(app.router.path.last?.id, login.destination.id)
    }

    private func assertOneShopOpen(_ login: ShopLogin) async throws {
        let trade = try XCTUnwrap(login.search.trade)
        let purchase = try XCTUnwrap(login.page.purchase)
        XCTAssertTrue(trade.canBeginOnPage(login.destination.id))
        if let orders = login.orders {
            XCTAssertNotNil(orders.pendingService(login.destination.id))
            XCTAssertNotNil(orders.jumpOrigin(login.destination.id))
        }
        await waitUntil("登录并回到详情后没有自动进店") { !self.opens.isEmpty }
        purchase.resumeAfterLogin()
        trade.sceneChanged(active: false)
        trade.sceneChanged(active: true)
        await quietWindow(0.2)
        XCTAssertEqual(opens.map(\.path), [shopPath], "只允许当前商品的进店请求，不得转成商品购买")
        let request = try XCTUnwrap(opens.first)
        XCTAssertEqual(request.header("Idempotency-Key"), login.key)
        XCTAssertNotNil(request.header("Authorization"))
        XCTAssertEqual(request.json["platform"] as? String, "taobao")
        XCTAssertEqual(request.json["item_ref"] as? String, "ref-milk")
        XCTAssertNil(request.json["link_id"])
        XCTAssertTrue(requests("POST", path).isEmpty)
        XCTAssertNil(backend.read())
    }

    func testNormalSMSFromProductDetailEntersShopOnce() async throws {
        let login = try await guestAtShopLogin()
        await signInBySMS(login)
        try await assertOneShopOpen(login)
    }

    func testSMSAfterSuccessfulRecheckEntersShopOnceWithoutOrdersSlot() async throws {
        let login = try await guestAtShopLogin(withOrders: false)
        recheckBeforeLogin(login)
        await signInBySMS(login)
        try await assertOneShopOpen(login)
    }

    func testSMSAfterSuccessfulRecheckEntersShopOnceWithOrdersSlot() async throws {
        let login = try await guestAtShopLogin()
        recheckBeforeLogin(login)
        await signInBySMS(login)
        try await assertOneShopOpen(login)
    }

    func testSessionChangeBeforeLoginRemovalWaitsForDetailThenEntersShopOnce() async throws {
        let login = try await guestAtShopLogin()
        recheckBeforeLogin(login)
        try login.app.loginCompleted(as: "member")
        await settle()
        XCTAssertEqual(login.app.router.path.last?.route, RoutePolicy.login)
        assertWaiting(login)
        login.app.router.removeRoute(RoutePolicy.login)
        try await assertOneShopOpen(login)
    }

    func testSMSDuringRecheckWaitsForSuccessThenEntersShopOnce() async throws {
        let login = try await guestAtShopLogin()
        beginRecheck(login)
        await signInBySMS(login)
        await quietWindow(0.2)
        XCTAssertEqual(login.app.routing.guardState.update, .checking)
        assertWaiting(login)
        login.checker.deliver(.success(UpdateFixtures.ok))
        XCTAssertEqual(login.app.routing.guardState.update, .ok)
        try await assertOneShopOpen(login)
    }

    func testClosingShopLoginAfterSuccessfulRecheckCancelsWithoutOpening() async throws {
        let login = try await guestAtShopLogin()
        recheckBeforeLogin(login)
        login.app.login.pageConfig(restricted: false).onClose()
        XCTAssertEqual(login.app.router.path.last?.id, login.destination.id)
        await settle()
        XCTAssertNil(backend.read())
        try login.app.loginCompleted(as: "later")
        login.page.purchase?.resumeAfterLogin()
        login.search.trade?.sceneChanged(active: false)
        login.search.trade?.sceneChanged(active: true)
        await quietWindow(0.2)
        XCTAssertTrue(opens.isEmpty)
        XCTAssertNil(backend.read())
    }
}
